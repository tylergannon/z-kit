const std = @import("std");
const g = @import("root.zig");
const t = std.testing;

const Counter = struct {
    signal: g.ReadSignal(i32),
    runs: usize = 0,
    value: i32 = 0,
    wakes: usize = 0,

    fn wake(self: *Counter) void {
        self.wakes += 1;
    }

    fn render(self: *Counter) anyerror!void {
        self.value = try self.signal.get();
        self.runs += 1;
    }
};

fn lifecycle(a: std.mem.Allocator) !void {
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const s = try g.RwSignal(i32).new(root, 42);
    const r, const w = s.split();
    var c = Counter{ .signal = r };
    rt.executor.setWake(&c, Counter.wake);
    defer rt.executor.clearWake();
    const child = try root.child();
    _ = try g.RenderEffect.new(child, &c, Counter.render);
    try t.expectEqual(1, c.runs);
    _ = try g.Effect.new(child, &c, Counter.render);
    try t.expectEqual(1, c.runs);
    try w.set(5);
    try w.set(6);
    try t.expectEqual(1, c.wakes);
    try rt.executor.runUntilIdle();
    try t.expectEqual(3, c.runs);
    try t.expectEqual(6, c.value);
    child.deinit();
    try t.expectEqual(2, c.wakes);
    try t.expectEqual(0, rt.stats.effects);
    try t.expectEqual(2, rt.stats.tasks);
    try rt.executor.runUntilIdle();
    try t.expectEqual(0, rt.stats.tasks);
    try w.set(0);
    try t.expect(!rt.executor.hasWork());
    try t.expectEqual(3, c.runs);
}

test "initial timing, coalescing, idle terminal wakes and allocation failures" {
    try t.checkAllAllocationFailures(t.allocator, lifecycle, .{});
}

const Branch = struct {
    use_b: g.RwSignal(bool),
    a: g.RwSignal(i32),
    b: g.RwSignal(i32),
    chosen: g.Memo(i32) = undefined,
    doubled: g.Memo(i32) = undefined,
    tripled: g.Memo(i32) = undefined,
    computations: usize = 0,
    renders: usize = 0,
    sum: i32 = 0,

    fn choose(self: *Branch) anyerror!i32 {
        self.computations += 1;
        return if (try self.use_b.get()) self.b.get() else self.a.get();
    }
    fn double(self: *Branch) anyerror!i32 {
        return 2 * try self.chosen.get();
    }
    fn triple(self: *Branch) anyerror!i32 {
        return 3 * try self.chosen.get();
    }
    fn render(self: *Branch) anyerror!void {
        const x = try self.doubled.get();
        const y = try self.tripled.get();
        try t.expectEqual(3 * x, 2 * y);
        self.sum = x + y;
        self.renders += 1;
    }
};

fn diamond(a: std.mem.Allocator) !void {
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    var b = Branch{
        .use_b = try g.RwSignal(bool).new(root, false),
        .a = try g.RwSignal(i32).new(root, 2),
        .b = try g.RwSignal(i32).new(root, 2),
    };
    b.chosen = try g.Memo(i32).new(root, &b, Branch.choose);
    b.doubled = try g.Memo(i32).new(root, &b, Branch.double);
    b.tripled = try g.Memo(i32).new(root, &b, Branch.triple);
    try t.expectEqual(0, b.computations);
    _ = try g.RenderEffect.new(root, &b, Branch.render);
    try t.expectEqual(10, b.sum);
    try b.use_b.set(true);
    try rt.executor.runUntilIdle();
    try t.expectEqual(2, b.computations);
    try t.expectEqual(1, b.renders);
    try b.a.set(9);
    try t.expect(!rt.executor.hasWork());
    try b.b.set(4);
    try t.expectEqual(12, try b.tripled.getUntracked());
    try rt.executor.runUntilIdle();
    try t.expectEqual(2, b.renders);
    try t.expectEqual(20, b.sum);
    try b.b.set(7);
    try rt.executor.runUntilIdle();
    try t.expectEqual(3, b.renders);
    try t.expectEqual(35, b.sum);
}

test "equal memo replaces dynamic reads, both diamond pull orders agree" {
    try t.checkAllAllocationFailures(t.allocator, diamond, .{});
}

test "borrow exclusion, guards pin disposed data, slot reuse rejects stale copies" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const s = try g.RwSignal(i32).new(owner, 42);
    var write = try s.write();
    try t.expectError(error.Borrowed, s.read());
    try t.expectError(error.Borrowed, s.notify());
    write.value.* = 17;
    write.deinit();
    var read = try s.readUntracked();
    defer read.deinit();
    try t.expectError(error.Borrowed, s.set(3));
    s.deinit();
    const another = try g.RwSignal(i32).new(owner, 8);
    try t.expectEqual(17, read.value.*);
    try t.expectError(error.Disposed, s.get());
    try t.expectEqual(8, try another.getUntracked());
    try t.expectEqual(0, rt.stats.unobserved_reads);
    _ = try another.get();
    try t.expectEqual(1, rt.stats.unobserved_reads);
}

test "explicit strong/weak lifetime, shared signal halves and triggers" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const h = try g.Arc(i32).new(rt.allocator, 42);
    const weak = h.downgrade();
    defer weak.deinit();
    const h2 = weak.upgrade().?;
    h.deinit();
    try t.expectEqual(42, h2.get().*);
    h2.deinit();
    try t.expect(weak.upgrade() == null);
    const signal = try g.ArcRwSignal(i32).new(&rt, 0);
    const r, const w = signal.split();
    signal.deinit();
    defer r.deinit();
    defer w.deinit();
    const Context = struct {
        signal: g.ArcReadSignal(i32),
        trigger: g.ArcTrigger,
        fn compute(ctx: *@This()) anyerror!i32 {
            try ctx.trigger.track();
            return ctx.signal.get();
        }
    };
    var ctx = Context{ .signal = r, .trigger = try g.ArcTrigger.new(&rt) };
    defer ctx.trigger.deinit();
    const memo = try g.ArcMemo(i32).new(&rt, &ctx, Context.compute);
    defer memo.deinit();
    try t.expectEqual(0, try memo.getUntracked());
    try w.set(3);
    try ctx.trigger.notify();
    try t.expectEqual(3, try memo.getUntracked());
}

test "child cleanup before parent callback before nodes, reentrant allocation" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    const child = try owner.child();
    const C = struct {
        owner: g.Owner,
        value: g.ArenaItem(i32),
        step: usize = 0,
        fn first(self: *@This()) void {
            std.debug.assert(self.step == 0);
            self.step += 1;
        }
        fn second(self: *@This()) void {
            std.debug.assert(self.step == 1 and self.value.get().?.* == 7);
            self.owner.deinit();
            const other = g.Owner.new(self.owner.rt) catch @panic("allocation failed");
            defer other.deinit();
            for (0..100) |i| _ = g.ArenaItem(usize).new(other, i) catch @panic("allocation failed");
            self.step += 1;
        }
    };
    var c = C{ .owner = owner, .value = try g.ArenaItem(i32).new(owner, 7) };
    try owner.onCleanup(&c, C.second);
    try child.onCleanup(&c, C.first);
    owner.cleanup();
    try t.expectEqual(2, c.step);
    try t.expect(c.value.get() == null);
    try t.expect(owner.isDisposed());
}

test "closing while queued never dispatches the invalidated callback" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const s = try g.RwSignal(i32).new(root, 5);
    var c = Counter{ .signal = s.split()[0] };
    for (0..200) |_| {
        const child = try root.child();
        _ = try g.RenderEffect.new(child, &c, Counter.render);
        try s.set(6);
        child.deinit();
        try rt.executor.runUntilIdle();
        try t.expectEqual(0, rt.stats.effects);
        try t.expectEqual(1, rt.stats.nodes);
    }
    try t.expectEqual(200, c.runs);
}

test "a new write wakes failed and borrowed memo chains without busy retries" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const C = struct {
        source: g.RwSignal(i32),
        inner: g.Memo(i32) = undefined,
        outer: g.Memo(i32) = undefined,
        shown: i32 = 0,

        fn compute(c: *@This()) anyerror!i32 {
            const v = try c.source.get();
            if (v == 2) return error.Transient;
            return v;
        }
        fn derive(c: *@This()) anyerror!i32 {
            return c.inner.get();
        }
        fn show(c: *@This()) anyerror!void {
            c.shown = try c.outer.get();
        }
    };
    var c = C{ .source = try g.RwSignal(i32).new(owner, 1) };
    c.inner = try g.Memo(i32).new(owner, &c, C.compute);
    c.outer = try g.Memo(i32).new(owner, &c, C.derive);
    _ = try g.RenderEffect.new(owner, &c, C.show);
    try c.source.set(2);
    try t.expectError(error.Transient, rt.executor.drain());
    try t.expect(!rt.executor.hasWork());
    try c.source.set(3);
    try rt.executor.runUntilIdle();
    try t.expectEqual(3, c.shown);
    var guard = try c.inner.readUntracked();
    try c.source.set(4);
    try t.expectError(error.Borrowed, rt.executor.drain());
    guard.deinit();
    try t.expect(!rt.executor.hasWork());
    try c.source.set(5);
    try rt.executor.runUntilIdle();
    try t.expectEqual(5, c.shown);
}
