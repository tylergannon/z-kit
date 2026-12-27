//! Stable prefix nodes store the two Leptos triggers for each live path.
//! Guard and publication lifetimes are pinned by a single strong reference.
const std = @import("std");
const g = @import("reactive_graph");
const FieldKeys = @import("keyed.zig").FieldKeys;
const Allocator = std.mem.Allocator;

pub const Path = struct {
    parent: ?*Path = null,
    attached: bool = false,
    incarnation: ?u64 = null,
    variant: ?usize = null,
    paths: std.AutoHashMapUnmanaged(usize, *Path) = .empty,
    keys: FieldKeys = .{},
    this: ?g.ArcTrigger = null,
    children: ?g.ArcTrigger = null,
    structure: ?g.ArcTrigger = null,

    pub fn child(self: *Path, a: Allocator, segment: usize) !*Path {
        if (self.paths.get(segment)) |p| return p;
        const p = try a.create(Path);
        errdefer a.destroy(p);
        p.* = .{ .parent = self };
        try self.paths.put(a, segment, p);
        return p;
    }

    fn deinit(self: *Path, a: Allocator) void {
        var it = self.paths.valueIterator();
        while (it.next()) |p| {
            p.*.deinit(a);
            a.destroy(p.*);
        }
        self.paths.deinit(a);
        self.keys.deinit(a);
        if (self.this) |t| t.deinit();
        if (self.children) |t| t.deinit();
        if (self.structure) |t| t.deinit();
    }

    fn watch(trigger: *?g.ArcTrigger, rt: *g.Runtime) !void {
        if (trigger.* == null) trigger.* = try g.ArcTrigger.new(rt);
        try trigger.*.?.track();
    }

    pub fn track(self: *Path, rt: *g.Runtime, membership: bool) !void {
        if (!rt.isTracking()) return;
        try watch(if (membership) &self.structure else &self.children, rt);
        var cur: ?*Path = self;
        while (cur) |p| : (cur = p.parent) try watch(&p.this, rt);
    }
};

// Publish every remaining trigger even when an immediate callback fails.
pub const Publication = struct {
    failure: ?anyerror = null,

    pub fn send(self: *Publication, trigger: ?g.ArcTrigger) void {
        if (trigger) |t| t.notify() catch |err| self.record(err);
    }

    pub fn record(self: *Publication, err: anyerror) void {
        if (self.failure == null) self.failure = err;
    }

    pub fn ancestors(self: *Publication, p: *Path) void {
        if (p.parent) |parent| self.ancestors(parent);
        self.send(p.children);
    }

    pub fn value(self: *Publication, p: *Path) void {
        self.ancestors(p);
        self.send(p.this);
    }
};

pub const Core = struct {
    rt: *g.Runtime,
    root: Path = .{},
    value: *anyopaque,
    destroy: *const fn (Allocator, *anyopaque) void,
    writing: bool = false,
    revision: u64 = 0,
    // Different paths may contain identical local row IDs. Never reuse an
    // editor token, even if its old path has already been retired.
    last_incarnation: u64 = 0,
    readers: usize = 0,

    fn drop(self: *Core) void {
        const a = self.rt.allocator;
        self.root.deinit(a);
        self.destroy(a, self.value);
    }

    pub fn new(rt: *g.Runtime, value: anytype) !Ref {
        const T = @TypeOf(value);
        const ptr = try rt.allocator.create(T);
        errdefer rt.allocator.destroy(ptr);
        ptr.* = value;
        return Ref.newWithDrop(rt.allocator, .{
            .rt = rt,
            .value = ptr,
            .destroy = struct {
                fn destroy(a: Allocator, p: *anyopaque) void {
                    a.destroy(@as(*T, @ptrCast(@alignCast(p))));
                }
            }.destroy,
        }, drop);
    }
};

pub const Ref = g.Arc(Core);

pub fn Location(comptime T: type) type {
    return struct { path: *Path, ptr: ?*T };
}

pub fn ReadGuard(comptime T: type) type {
    return struct {
        handle: ?Ref,
        value: *const T,

        pub fn deinit(self: *@This()) void {
            const h = self.handle orelse return;
            self.handle = null;
            self.value = undefined;
            h.get().readers -= 1;
            h.get().rt.stats.guards -= 1;
            h.deinit();
        }
    };
}

pub fn WriteGuard(comptime T: type) type {
    return struct {
        handle: ?Ref,
        path: *Path,
        value: *T,
        refresh: ?*const fn (*Core, *Path, *T) anyerror!void,
        checkAttachments: *const fn (*Path, *T) void,
        publish: bool = true,

        pub fn untrack(self: *@This()) void {
            self.publish = false;
        }

        pub fn commit(self: *@This()) anyerror!void {
            const h = self.handle orelse return;
            const rt = h.get().rt;
            self.deinit();
            try rt.checkImmediate();
        }

        pub fn deinit(self: *@This()) void {
            const h = self.handle orelse return;
            defer h.deinit();
            const core = h.get();
            const rt = core.rt;
            const path = self.path;
            const refresh = self.refresh;
            const publish = self.publish;
            const ptr = self.value;
            self.handle = null;
            self.value = undefined;
            if (path.attached) self.checkAttachments(path, ptr);
            core.writing = false;
            core.revision += 1;
            const revision = core.revision;
            rt.stats.guards -= 1;

            var pubn: Publication = .{};
            if (publish) pubn.value(path);
            if (refresh) |f| {
                // A reentrant write could have moved this row or changed a union tag.
                if (core.revision == revision and !core.writing) f(core, path, ptr) catch |err| pubn.record(err);
                if (publish) {
                    pubn.send(path.this);
                    pubn.send(path.children);
                }
            }
            if (pubn.failure) |err| rt.recordImmediateFailure(err);
        }
    };
}
