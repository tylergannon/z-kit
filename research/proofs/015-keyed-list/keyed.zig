//! A keyed list over 011's runtime, which is used where it stands. After each
//! event the live list is matched against a kept copy by the item's `id`.
//! Subscriptions name an item by that id, never by where it sits.
//!
//! The matching follows Svelte's keyed each block, which looks every item of
//! the new array up by key after the change. The notification rules follow
//! Floem's store: readers of an item whose key stays present do not rerun on
//! add, remove or reorder, and readers of the list's shape rerun on any of them.
const std = @import("std");
const d = @import("domain");
const r = @import("runtime");
const Allocator = std.mem.Allocator;

pub const missing: u16 = std.math.maxInt(u16);
pub const Item = r.Store.TaskProxy;
const Root = @typeInfo(@TypeOf(r.Store.root)).@"fn".return_type.?;
const shape_slot = std.math.maxInt(usize) - 1;

pub const Session = struct {
    store: r.Store,
    /// The list as of the last comparison, in order.
    was: std.ArrayList(d.Task) = .empty,
    scalars: d.Model = .{},
    /// Where each present id sits in the live list.
    where: std.AutoHashMapUnmanaged(u32, usize) = .empty,
    /// Its `points` counts changes of membership or order.
    shape: d.Task = .{ .id = 0 },
    absent: d.Task = .{ .id = 0 },
    reshaped: bool = false,
    /// Keys removed since the tables were last cleaned.
    left: usize = 0,

    pub fn init(a: Allocator) Session {
        return .{ .store = .{ .a = a, .data = .{} } };
    }

    pub fn deinit(c: *Session) void {
        const a = c.store.a;
        std.debug.assert(c.store.living == 0 and c.store.first == null and c.store.signals.count() == 0);
        c.store.signals.deinit(a);
        c.store.data.tasks.deinit(a);
        c.was.deinit(a);
        c.where.deinit(a);
        c.* = undefined;
    }

    pub fn root(c: *Session) Root {
        return .{ .store = &c.store, .slot = std.math.maxInt(usize), .ptr = &c.store.data };
    }

    fn shapeCount(c: *Session) @TypeOf(@as(Item, undefined).child("points")) {
        return (Item{ .store = &c.store, .slot = shape_slot, .ptr = &c.shape }).child("points");
    }

    /// A read of which items exist and in what order.
    pub fn order(c: *Session) []const d.Task {
        _ = c.shapeCount().get();
        return c.store.data.tasks.items;
    }

    /// An item by key. A reader of an absent key is told when it appears.
    pub fn item(c: *Session, id: usize) ?Item {
        const at = c.where.get(@intCast(id)) orelse {
            _ = (Item{ .store = &c.store, .slot = id, .ptr = &c.absent }).get();
            return null;
        };
        const row = &c.store.data.tasks.items[at];
        std.debug.assert(row.id == id);
        return .{ .store = &c.store, .slot = id, .ptr = row };
    }

    fn Result(comptime F: type) type {
        const R = @typeInfo(F).@"fn".return_type.?;
        return switch (@typeInfo(R)) {
            .error_union => |u| (u.error_set || Allocator.Error)!u.payload,
            else => Allocator.Error!R,
        };
    }

    /// The event dispatcher. The comparison runs even when the handler fails.
    pub fn call(c: *Session, comptime f: anytype, args: anytype) Result(@TypeOf(f)) {
        var full: std.meta.ArgsTuple(@TypeOf(f)) = undefined;
        full[0] = &c.store.data;
        inline for (0..args.len) |k| full[k + 1] = args[k];
        const out = @call(.auto, f, full);
        try c.commit();
        return out;
    }

    pub fn commit(c: *Session) Allocator.Error!void {
        const s = &c.store;
        const a = s.a;
        const top = @typeInfo(d.Model).@"struct";
        inline for (top.field_names, top.field_types) |name, F| {
            if (F != @TypeOf(s.data.tasks)) leaves(c.root().child(name), &@field(c.scalars, name));
        }
        const now = s.data.tasks.items;
        try c.was.ensureTotalCapacity(a, now.len);
        const old = c.was.items;
        const short = @min(now.len, old.len);
        var head: usize = 0;
        while (head < short and now[head].id == old[head].id) : (head += 1) c.same(&now[head], &old[head]);
        if (head == now.len and head == old.len) return;

        // Membership or order changed. Everything that can fail comes first.
        var tail: usize = 0;
        while (tail < short - head and now[now.len - 1 - tail].id == old[old.len - 1 - tail].id) tail += 1;
        const fresh = now[head .. now.len - tail];
        const stale = old[head .. old.len - tail];
        try c.where.ensureUnusedCapacity(a, @intCast(fresh.len));
        const seen = try a.alloc(bool, stale.len);
        defer a.free(seen);
        @memset(seen, false);

        for (0..tail) |k| c.same(&now[now.len - 1 - k], &old[old.len - 1 - k]);
        var added: usize = 0;
        for (fresh) |*row| {
            if (c.where.get(row.id)) |at| {
                std.debug.assert(!seen[at - head]);
                seen[at - head] = true;
                c.same(row, &old[at]);
            } else added += 1;
        }
        for (stale, seen) |row, kept| {
            if (kept) continue;
            _ = c.where.remove(row.id);
            c.presence(row.id);
            c.left += 1;
        }
        for (fresh, head..) |row, at| {
            if (added != 0 and !c.where.contains(row.id)) c.presence(row.id);
            c.where.putAssumeCapacity(row.id, at);
        }
        if (now.len != old.len) {
            for (now[now.len - tail ..], now.len - tail..) |row, at| c.where.putAssumeCapacity(row.id, at);
        }
        c.was.items.len = now.len;
        @memcpy(c.was.items, now);
        c.shapeCount().set(c.shape.points +% 1);
        c.reshaped = true;
        if (c.left > now.len / 2 + 64) {
            c.left = 0;
            clean(&c.where);
            clean(&s.signals);
        }
    }

    fn same(c: *Session, row: *d.Task, old: *d.Task) void {
        if (std.meta.eql(row.*, old.*)) return;
        leaves(Item{ .store = &c.store, .slot = row.id, .ptr = row }, old);
    }

    /// Wake every reader of this key, present or absent.
    fn presence(c: *Session, id: u32) void {
        var scratch = d.Task{ .id = id };
        (Item{ .store = &c.store, .slot = id, .ptr = &scratch }).set(.{ .id = id, .points = 1 });
    }

    fn leaves(ref: anytype, old: anytype) void {
        const T = @TypeOf(old.*);
        @setEvalBranchQuota(100_000);
        if (@typeInfo(T) == .@"struct") {
            inline for (@typeInfo(T).@"struct".field_names) |name| leaves(ref.child(name), &@field(old, name));
            return;
        }
        const new = ref.ptr.*;
        if (std.meta.eql(new, old.*)) return;
        // 011's set compares before it notifies, so hand it the old value first.
        ref.ptr.* = old.*;
        ref.set(new);
        old.* = new;
    }
};

/// Zig's standard hash map marks a removed entry and keeps the mark. Keys that
/// come and go, as item keys do, fill a table with marks until a lookup that
/// finds nothing has to walk most of it. Rebuilding in place clears them.
pub fn clean(map: anytype) void {
    const Key = @FieldType(@TypeOf(map.*).KV, "key");
    map.rehash(std.hash_map.AutoContext(Key){});
}

/// Stands in for a keyed each block: one row of mounted views per item. After
/// a change of shape it mounts rows for new keys, unmounts rows for keys that
/// left, and puts the rest in the new order without running them.
pub fn Each(comptime views: anytype) type {
    return struct {
        const Self = @This();
        pub const Row = struct { id: u32, cells: [views.len]*r.Cell };

        c: *Session,
        rows: std.ArrayList(Row) = .empty,
        spare: std.ArrayList(Row) = .empty,
        by_id: std.AutoHashMapUnmanaged(u32, Row) = .empty,
        mounted: usize = 0,
        unmounted: usize = 0,
        placed: usize = 0,
        left: usize = 0,

        pub fn deinit(e: *Self) void {
            const a = e.c.store.a;
            for (e.rows.items) |row| e.drop(row);
            e.rows.deinit(a);
            e.spare.deinit(a);
            e.by_id.deinit(a);
        }

        fn drop(e: *Self, row: Row) void {
            for (row.cells) |cell| e.c.store.unmount(cell);
            e.unmounted += 1;
            e.left += 1;
        }

        pub fn reconcile(e: *Self) !void {
            if (!e.c.reshaped) return;
            e.c.reshaped = false;
            const a = e.c.store.a;
            const now = e.c.store.data.tasks.items;
            const old = e.rows.items;
            const short = @min(now.len, old.len);
            var head: usize = 0;
            while (head < short and now[head].id == old[head].id) head += 1;
            var tail: usize = 0;
            while (tail < short - head and now[now.len - 1 - tail].id == old[old.len - 1 - tail].id) tail += 1;

            e.spare.clearRetainingCapacity();
            try e.spare.ensureTotalCapacity(a, now.len);
            e.spare.appendSliceAssumeCapacity(old[0..head]);
            for (now[head .. now.len - tail]) |task| {
                if (e.by_id.get(task.id)) |row| {
                    e.spare.appendAssumeCapacity(row);
                    e.placed += 1;
                    continue;
                }
                var row: Row = .{ .id = task.id, .cells = undefined };
                inline for (views, 0..) |view, k| row.cells[k] = try e.c.store.mount(view, task.id);
                try e.by_id.put(a, task.id, row);
                e.spare.appendAssumeCapacity(row);
                e.mounted += 1;
            }
            for (old[head .. old.len - tail]) |row| {
                if (e.c.where.contains(row.id)) continue;
                _ = e.by_id.remove(row.id);
                e.drop(row);
            }
            e.spare.appendSliceAssumeCapacity(old[old.len - tail ..]);
            std.mem.swap(std.ArrayList(Row), &e.rows, &e.spare);
            if (e.left > now.len / 2 + 64) {
                e.left = 0;
                clean(&e.by_id);
            }
        }
    };
}
