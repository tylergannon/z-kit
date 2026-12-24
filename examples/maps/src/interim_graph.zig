//! TEMPORARY stand-in for `packages/reactive_graph`, written to graph-dev's M1a
//! contract (board #35) so Maps can run before that package merges.
//!
//! It is imported under the name `reactive_graph`; build.zig swaps in the real
//! package with `-Dgraph=<path>` and this file is deleted once that is the default.
//! Single-threaded, no Arc/Weak, no arena: owners free their nodes directly.
//! Nothing here is a design proposal. Do not grow it.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Stats = struct { owners: usize = 0, effects: usize = 0, guards: usize = 0, nodes: usize = 0 };

pub const Runtime = struct {
    allocator: Allocator,
    executor: Executor = .{},
    stats: Stats = .{},
    observer: ?*Node = null,

    pub fn init(allocator: Allocator) Runtime {
        return .{ .allocator = allocator };
    }

    pub fn deinit(rt: *Runtime) void {
        rt.executor.queue.deinit(rt.allocator);
    }
};

pub const Executor = struct {
    queue: std.ArrayList(*Node) = .empty,
    wake_ctx: ?*anyopaque = null,
    wake_fn: ?*const fn (?*anyopaque) void = null,

    pub fn setWake(ex: *Executor, ctx: anytype, comptime wake: fn (@TypeOf(ctx)) void) void {
        const Ctx = @TypeOf(ctx);
        ex.wake_ctx = @ptrCast(ctx);
        ex.wake_fn = struct {
            fn call(raw: ?*anyopaque) void {
                wake(@as(Ctx, @ptrCast(@alignCast(raw.?))));
            }
        }.call;
    }

    pub fn hasWork(ex: *const Executor) bool {
        return ex.queue.items.len != 0;
    }

    pub fn runUntilIdle(ex: *Executor) !void {
        while (ex.queue.items.len != 0) {
            const node = ex.queue.orderedRemove(0);
            node.queued = false;
            try node.runIfStale();
        }
    }
};

const Edge = struct { node: *Node, seen: u64 };

const Node = struct {
    rt: *Runtime,
    kind: enum { signal, memo, effect },
    version: u64 = 0,
    dirty: bool = true,
    queued: bool = false,
    ran: bool = false,
    sources: std.ArrayList(Edge) = .empty,
    subscribers: std.ArrayList(*Node) = .empty,
    run: *const fn (*Node) anyerror!void = undefined,
    destroy: *const fn (*Node) void = undefined,

    fn track(node: *Node) !void {
        const observer = node.rt.observer orelse return;
        for (observer.sources.items) |edge| if (edge.node == node) return;
        try observer.sources.ensureUnusedCapacity(node.rt.allocator, 1);
        try node.subscribers.append(node.rt.allocator, observer);
        observer.sources.appendAssumeCapacity(.{ .node = node, .seen = node.version });
    }

    fn notify(node: *Node) void {
        for (node.subscribers.items) |sub| sub.mark();
    }

    fn mark(node: *Node) void {
        switch (node.kind) {
            .signal => {},
            .memo => if (!node.dirty) {
                node.dirty = true;
                node.notify();
            },
            .effect => node.schedule(),
        }
    }

    fn schedule(node: *Node) void {
        if (node.queued) return;
        const ex = &node.rt.executor;
        ex.queue.append(node.rt.allocator, node) catch @panic("interim graph: out of memory scheduling an effect");
        node.queued = true;
        if (ex.wake_fn) |wake| wake(ex.wake_ctx);
    }

    fn sourcesChanged(node: *Node) !bool {
        if (!node.ran) return true;
        for (node.sources.items) |edge| {
            if (edge.node.kind == .memo) try edge.node.runIfStale();
            if (edge.node.version != edge.seen) return true;
        }
        return false;
    }

    /// Re-runs the node's function when a source really changed.
    fn runIfStale(node: *Node) anyerror!void {
        if (node.kind == .memo) {
            if (!node.dirty) return;
            node.dirty = false;
        }
        if (!try node.sourcesChanged()) return;
        node.unlinkSources();
        const previous = node.rt.observer;
        node.rt.observer = node;
        defer node.rt.observer = previous;
        node.ran = true;
        try node.run(node);
    }

    fn unlinkSources(node: *Node) void {
        for (node.sources.items) |edge| removeOne(&edge.node.subscribers, node);
        node.sources.clearRetainingCapacity();
    }

    fn dispose(node: *Node) void {
        const rt = node.rt;
        node.unlinkSources();
        for (node.subscribers.items) |sub| {
            var i: usize = 0;
            while (i < sub.sources.items.len) {
                if (sub.sources.items[i].node == node) _ = sub.sources.swapRemove(i) else i += 1;
            }
        }
        if (node.queued) removeOne(&rt.executor.queue, node);
        node.sources.deinit(rt.allocator);
        node.subscribers.deinit(rt.allocator);
        if (node.kind == .effect) rt.stats.effects -= 1;
        rt.stats.nodes -= 1;
        node.destroy(node);
    }
};

fn removeOne(list: *std.ArrayList(*Node), node: *Node) void {
    for (list.items, 0..) |item, i| if (item == node) {
        _ = list.orderedRemove(i);
        return;
    };
}

const Cleanup = struct { ctx: *anyopaque, call: *const fn (*anyopaque) void };

const OwnerInner = struct {
    rt: *Runtime,
    parent: ?*OwnerInner,
    children: std.ArrayList(*OwnerInner) = .empty,
    cleanups: std.ArrayList(Cleanup) = .empty,
    nodes: std.ArrayList(*Node) = .empty,

    fn dispose(inner: *OwnerInner) void {
        const gpa = inner.rt.allocator;
        while (inner.children.pop()) |child| {
            child.parent = null;
            child.dispose();
        }
        while (inner.cleanups.pop()) |cleanup| cleanup.call(cleanup.ctx);
        while (inner.nodes.pop()) |node| node.dispose();
        inner.children.deinit(gpa);
        inner.cleanups.deinit(gpa);
        inner.nodes.deinit(gpa);
        inner.rt.stats.owners -= 1;
        gpa.destroy(inner);
    }
};

pub const Owner = struct {
    inner: *OwnerInner,

    pub fn new(rt: *Runtime) !Owner {
        const inner = try rt.allocator.create(OwnerInner);
        inner.* = .{ .rt = rt, .parent = null };
        rt.stats.owners += 1;
        return .{ .inner = inner };
    }

    pub fn child(owner: Owner) !Owner {
        const rt = owner.inner.rt;
        try owner.inner.children.ensureUnusedCapacity(rt.allocator, 1);
        const made = try Owner.new(rt);
        made.inner.parent = owner.inner;
        owner.inner.children.appendAssumeCapacity(made.inner);
        return made;
    }

    pub fn deinit(owner: Owner) void {
        if (owner.inner.parent) |parent| {
            for (parent.children.items, 0..) |item, i| if (item == owner.inner) {
                _ = parent.children.orderedRemove(i);
                break;
            };
        }
        owner.inner.dispose();
    }

    pub fn onCleanup(owner: Owner, ctx: anytype, comptime cleanup: fn (@TypeOf(ctx)) void) !void {
        const Ctx = @TypeOf(ctx);
        try owner.inner.cleanups.append(owner.inner.rt.allocator, .{
            .ctx = @ptrCast(ctx),
            .call = struct {
                fn call(raw: *anyopaque) void {
                    cleanup(@as(Ctx, @ptrCast(@alignCast(raw))));
                }
            }.call,
        });
    }

    fn adopt(owner: Owner, node: *Node) !void {
        try owner.inner.nodes.append(owner.inner.rt.allocator, node);
        owner.inner.rt.stats.nodes += 1;
    }
};

pub fn RwSignal(comptime T: type) type {
    return struct {
        cell: *Cell,

        const Self = @This();
        const Cell = struct { node: Node, value: T };

        pub const WriteGuard = struct {
            value: *T,
            cell: *Cell,

            pub fn deinit(guard: *WriteGuard) void {
                guard.cell.node.rt.stats.guards -= 1;
                guard.cell.node.version += 1;
                guard.cell.node.notify();
            }
        };

        pub const ReadGuard = struct {
            value: *const T,
            cell: *Cell,

            pub fn deinit(guard: *ReadGuard) void {
                guard.cell.node.rt.stats.guards -= 1;
            }
        };

        pub fn new(owner: Owner, value: T) !Self {
            const rt = owner.inner.rt;
            const cell = try rt.allocator.create(Cell);
            errdefer rt.allocator.destroy(cell);
            cell.* = .{ .node = .{ .rt = rt, .kind = .signal, .destroy = destroy }, .value = value };
            try owner.adopt(&cell.node);
            return .{ .cell = cell };
        }

        fn destroy(node: *Node) void {
            const cell: *Cell = @fieldParentPtr("node", node);
            node.rt.allocator.destroy(cell);
        }

        pub fn get(self: Self) !T {
            try self.cell.node.track();
            return self.cell.value;
        }

        pub fn getUntracked(self: Self) !T {
            return self.cell.value;
        }

        pub fn set(self: Self, value: T) !void {
            self.cell.value = value;
            self.cell.node.version += 1;
            self.cell.node.notify();
        }

        pub fn read(self: Self) !ReadGuard {
            try self.cell.node.track();
            self.cell.node.rt.stats.guards += 1;
            return .{ .value = &self.cell.value, .cell = self.cell };
        }

        pub fn write(self: Self) !WriteGuard {
            self.cell.node.rt.stats.guards += 1;
            return .{ .value = &self.cell.value, .cell = self.cell };
        }
    };
}

pub fn Memo(comptime T: type) type {
    return struct {
        cell: *Cell,

        const Self = @This();
        const Cell = struct {
            node: Node,
            value: T = undefined,
            ctx: *anyopaque,
            compute: *const fn (*anyopaque) anyerror!T,
        };

        pub fn new(owner: Owner, ctx: anytype, comptime compute: fn (@TypeOf(ctx)) anyerror!T) !Self {
            const Ctx = @TypeOf(ctx);
            const rt = owner.inner.rt;
            const cell = try rt.allocator.create(Cell);
            errdefer rt.allocator.destroy(cell);
            cell.* = .{
                .node = .{ .rt = rt, .kind = .memo, .run = run, .destroy = destroy },
                .ctx = @ptrCast(ctx),
                .compute = struct {
                    fn call(raw: *anyopaque) anyerror!T {
                        return compute(@as(Ctx, @ptrCast(@alignCast(raw))));
                    }
                }.call,
            };
            try owner.adopt(&cell.node);
            return .{ .cell = cell };
        }

        fn run(node: *Node) anyerror!void {
            const cell: *Cell = @fieldParentPtr("node", node);
            const next = try cell.compute(cell.ctx);
            if (node.version != 0 and std.meta.eql(next, cell.value)) return;
            cell.value = next;
            node.version += 1;
        }

        fn destroy(node: *Node) void {
            const cell: *Cell = @fieldParentPtr("node", node);
            node.rt.allocator.destroy(cell);
        }

        pub fn get(self: Self) !T {
            try self.cell.node.runIfStale();
            try self.cell.node.track();
            return self.cell.value;
        }

        pub fn getUntracked(self: Self) !T {
            try self.cell.node.runIfStale();
            return self.cell.value;
        }
    };
}

fn EffectKind(comptime immediate: bool) type {
    return struct {
        cell: *Cell,

        const Self = @This();
        const Cell = struct { node: Node, ctx: *anyopaque, body: *const fn (*anyopaque) anyerror!void };

        pub fn new(owner: Owner, ctx: anytype, comptime body: fn (@TypeOf(ctx)) anyerror!void) !Self {
            const Ctx = @TypeOf(ctx);
            const rt = owner.inner.rt;
            const cell = try rt.allocator.create(Cell);
            errdefer rt.allocator.destroy(cell);
            cell.* = .{
                .node = .{ .rt = rt, .kind = .effect, .run = run, .destroy = destroy },
                .ctx = @ptrCast(ctx),
                .body = struct {
                    fn call(raw: *anyopaque) anyerror!void {
                        return body(@as(Ctx, @ptrCast(@alignCast(raw))));
                    }
                }.call,
            };
            try owner.adopt(&cell.node);
            rt.stats.effects += 1;
            if (immediate) try cell.node.runIfStale() else cell.node.schedule();
            return .{ .cell = cell };
        }

        fn run(node: *Node) anyerror!void {
            const cell: *Cell = @fieldParentPtr("node", node);
            try cell.body(cell.ctx);
        }

        fn destroy(node: *Node) void {
            const cell: *Cell = @fieldParentPtr("node", node);
            node.rt.allocator.destroy(cell);
        }
    };
}

/// Runs once synchronously, then again on the executor whenever a source changes.
pub const RenderEffect = EffectKind(true);
/// Like `RenderEffect`, but the first run is deferred to the executor too.
pub const Effect = EffectKind(false);

test "effects rerun through the executor and memos cut equal results" {
    const gpa = std.testing.allocator;
    var rt = Runtime.init(gpa);
    defer rt.deinit();
    const owner = try Owner.new(&rt);
    const Ctx = struct {
        n: RwSignal(i32),
        parity: Memo(bool) = undefined,
        runs: u32 = 0,
        fn even(ctx: *@This()) anyerror!bool {
            return @mod(try ctx.n.get(), 2) == 0;
        }
        fn watch(ctx: *@This()) anyerror!void {
            _ = try ctx.parity.get();
            ctx.runs += 1;
        }
    };
    var ctx: Ctx = .{ .n = try RwSignal(i32).new(owner, 0) };
    ctx.parity = try Memo(bool).new(owner, &ctx, Ctx.even);
    _ = try RenderEffect.new(owner, &ctx, Ctx.watch);
    try std.testing.expectEqual(1, ctx.runs);
    try ctx.n.set(2);
    try std.testing.expectEqual(1, ctx.runs);
    try rt.executor.runUntilIdle();
    try std.testing.expectEqual(1, ctx.runs);
    try ctx.n.set(3);
    try rt.executor.runUntilIdle();
    try std.testing.expectEqual(2, ctx.runs);
    owner.deinit();
    try std.testing.expectEqual(Stats{}, rt.stats);
}
