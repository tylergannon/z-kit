//! Reconcile into a temporary value before swapping it into the store. A
//! notification owns no data pointers. Its path is pinned through publication.
const std = @import("std");
const sf = @import("store_field.zig");
const schema = @import("schema.zig");
const keyed = @import("keyed.zig");
const vec = @import("vec.zig");

const Route = struct {
    path: ?*sf.Path,
    nearest: *sf.Path,

    fn child(self: Route, segment: usize) Route {
        if (self.path) |path| {
            if (path.paths.get(segment)) |p| return .{ .path = p, .nearest = p };
        }
        // An unobserved leaf can still have observed ancestors.
        return .{ .path = null, .nearest = self.nearest };
    }
};

const Notifications = struct {
    a: std.mem.Allocator,
    collections: std.ArrayList(Route) = .empty,
    values: std.ArrayList(Route) = .empty,

    fn deinit(self: *Notifications) void {
        self.collections.deinit(self.a);
        self.values.deinit(self.a);
    }

    fn value(self: *Notifications, r: Route) !void {
        try self.values.append(self.a, r);
    }

    fn publish(self: *Notifications, out: *sf.Publication) void {
        for (self.collections.items) |r| {
            if (r.path) |p| {
                out.send(p.children);
                out.send(p.structure);
            }
        }
        for (self.collections.items) |r| {
            var cur = if (r.path) |p| p.parent else @as(?*sf.Path, r.nearest);
            while (cur) |p| : (cur = p.parent) out.send(p.children);
        }
        for (self.values.items) |r| {
            if (r.path) |p| out.value(p) else out.ancestors(r.nearest);
        }
    }
};

pub fn apply(comptime T: type, comptime key: anytype, guard: *sf.WriteGuard(T), incoming: T) anyerror!void {
    const h = guard.handle.?.clone();
    defer h.deinit();
    const c = h.get();
    const a = c.rt.allocator;
    const path = guard.path;
    const dest = guard.value;
    const refresh = guard.refresh;
    guard.refresh = null;
    guard.untrack();
    defer guard.deinit();
    var notifications = Notifications{ .a = a };
    defer notifications.deinit();

    const staged = try a.create(T);
    defer a.destroy(staged);
    staged.* = dest.*;
    try merge(T, key, staged, &incoming, .{ .path = path, .nearest = path }, &notifications);
    dest.* = staged.*;
    guard.deinit();
    const revision = c.revision;

    var out: sf.Publication = .{};
    notifications.publish(&out);
    // Only direct keyed patches explicitly refresh, after publication. A
    // reentrant edit may have invalidated the entire projection in between.
    if (refresh) |f| {
        if (c.revision == revision and !c.writing) f(c, path, dest) catch |err| out.record(err);
    }
    if (out.failure) |err| return err;
}

fn equal(comptime T: type, a: T, b: T) bool {
    switch (@typeInfo(T)) {
        .float => {
            const Bits = @Int(.unsigned, @bitSizeOf(T));
            return @as(Bits, @bitCast(a)) == @as(Bits, @bitCast(b));
        },
        .pointer => |p| if (p.size == .slice and p.child == u8) return std.mem.eql(u8, a, b),
        else => {},
    }
    return std.meta.eql(a, b);
}

// A wholesale copy bypasses recursive reconciliation. Validate its active
// keyed fields without reserving store paths or invoking merge policies.
fn validateWhole(comptime T: type, value: *const T, a: std.mem.Allocator) (std.mem.Allocator.Error || error{DuplicateKey})!void {
    if (comptime vec.isVec(T)) {
        for (value.slice()) |*item| try validateWhole(T.Element, item, a);
        return;
    }
    switch (@typeInfo(T)) {
        .@"struct" => inline for (comptime std.meta.fieldNames(T)) |name| {
            const f = schema.Field(T, @field(std.meta.FieldEnum(T), name));
            if (comptime f.skip) continue;
            const child = &@field(value.*, name);
            if (comptime @TypeOf(f.key) != @TypeOf(null)) {
                const rows = if (comptime vec.isVec(f.Value)) child.slice() else child[0..];
                var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
                defer seen.deinit(a);
                for (rows) |*row| {
                    const entry = try seen.getOrPut(a, keyed.id(row, f.key));
                    if (entry.found_existing) return error.DuplicateKey;
                }
            }
            try validateWhole(f.Value, child, a);
        },
        .optional => |opt| if (value.*) |*v| try validateWhole(opt.child, v, a),
        .@"union" => switch (value.*) {
            inline else => |*v| try validateWhole(@TypeOf(v.*), v, a),
        },
        .array => |arr| for (value) |*item| try validateWhole(arr.child, item, a),
        else => {},
    }
}

fn merge(comptime T: type, comptime key: anytype, old: *T, new: *const T, r: Route, n: *Notifications) anyerror!void {
    if (comptime @TypeOf(key) != @TypeOf(null)) return reconcile(T, key, old, new, r, n);
    if (comptime vec.isVec(T)) {
        const overlap = @min(old.len, new.len);
        for (old.items()[0..overlap], new.slice()[0..overlap], 0..) |*a, *b, i| {
            try merge(T.Element, null, a, b, r.child(i), n);
        }
        if (old.len != new.len) {
            for (new.slice()[overlap..]) |*item| try validateWhole(T.Element, item, n.a);
            old.len = new.len;
            @memcpy(old.items()[overlap..], new.slice()[overlap..]);
            try n.value(r);
        }
        return;
    }
    switch (@typeInfo(T)) {
        .@"struct" => {
            inline for (comptime std.meta.fieldNames(T)) |name| {
                const f = schema.Field(T, @field(std.meta.FieldEnum(T), name));
                if (comptime f.skip) continue;
                const a = &@field(old.*, name);
                const b = &@field(new.*, name);
                const child = r.child(f.ordinal);
                if (comptime @TypeOf(f.custom) != @TypeOf(null)) {
                    if (!equal(f.Value, a.*, b.*)) {
                        f.custom(a, b.*);
                        try validateWhole(f.Value, a, n.a);
                        try n.value(child);
                    }
                } else try merge(f.Value, f.key, a, b, child, n);
            }
            return;
        },
        .optional => |opt| {
            if (old.* != null and new.* != null) return merge(opt.child, null, &old.*.?, &new.*.?, r.child(0), n);
            if (old.* == null and new.* == null) return;
        },
        .@"union" => {
            if (std.meta.activeTag(old.*) == std.meta.activeTag(new.*)) {
                switch (old.*) {
                    inline else => |*payload, tag| return merge(@TypeOf(payload.*), null, payload, &@field(new.*, @tagName(tag)), r, n),
                }
            }
        },
        .array => |array| {
            for (old, new, 0..) |*a, *b, i| try merge(array.child, null, a, b, r.child(i), n);
            return;
        },
        .void => return,
        else => if (equal(T, old.*, new.*)) return,
    }
    try validateWhole(T, new, n.a);
    old.* = new.*;
    try n.value(r);
}

fn reconcile(comptime T: type, comptime key: anytype, old: *T, new: *const T, r: Route, n: *Notifications) !void {
    const a = n.a;
    const previous = vec.items(old);
    const next = if (comptime vec.isVec(T)) new.slice() else new[0..];
    var indices: std.AutoHashMapUnmanaged(u64, ?usize) = .empty;
    defer indices.deinit(a);
    for (previous, 0..) |*row, i| {
        const entry = try indices.getOrPut(a, keyed.id(row, key));
        if (entry.found_existing) return error.DuplicateKey;
        entry.value_ptr.* = i;
    }

    const result = try a.create(T);
    defer a.destroy(result);
    result.* = new.*;
    var changed = previous.len != next.len;
    for (vec.items(result), next, 0..) |*row, *incoming, i| {
        const id = keyed.id(row, key);
        const entry = try indices.getOrPut(a, id);
        const slot = if (r.path) |p| p.keys.slots.get(id) else null;
        if (!entry.found_existing) {
            try validateWhole(vec.Element(T), incoming, a);
            changed = true;
            if (slot) |s| try n.value(r.child(s.segment));
        } else {
            const j = entry.value_ptr.* orelse return error.DuplicateKey;
            if (i != j) changed = true;
            if (slot) |s| {
                row.* = previous[j];
                try merge(vec.Element(T), null, row, incoming, r.child(s.segment), n);
            } else {
                // Pinned Vec semantics: cold rows take the incoming value
                // whole. Do not seed an incomplete key map during a patch.
                try validateWhole(vec.Element(T), incoming, a);
                changed = true;
            }
        }
        entry.value_ptr.* = null;
    }
    old.* = result.*;
    if (changed) try n.collections.append(a, r);
}
