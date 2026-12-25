//! Checks how writes schedule deferred or immediate work.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;
const Counter = @import("../testing/counter.zig").Counter;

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

test "immediate effects observe released writes and drain once on nested batch exit including errors" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const s = try g.RwSignal(i32).new(owner, 0);
    var c = Counter{ .signal = s.split()[0] };
    var d = c;
    _ = try g.ImmediateEffect.new(owner, &c, Counter.render);
    _ = try g.RenderEffect.new(owner, &d, Counter.render);
    try s.set(1);
    try t.expectEqual(1, c.value);
    try t.expectEqual(0, d.value);
    const Batch = struct {
        rt: *g.Runtime,
        signal: g.RwSignal(i32),
        counter: *Counter,
        fn inner(b: *@This()) anyerror!void {
            try b.signal.set(3);
        }
        fn outer(b: *@This()) anyerror!void {
            try b.signal.set(2);
            try b.rt.batch(b, inner);
            try t.expectEqual(1, b.counter.value);
            try b.signal.set(4);
            return error.AfterWrite;
        }
    };
    var b = Batch{ .rt = &rt, .signal = s, .counter = &c };
    try t.expectError(error.AfterWrite, g.batch(&rt, &b, Batch.outer));
    try t.expectEqual(4, c.value);
    try t.expectEqual(3, c.runs);
    try t.expectEqual(0, d.value);
    try rt.executor.runUntilIdle();
    try t.expectEqual(4, d.value);
    try t.expectEqual(2, d.runs);
    var w = try s.write();
    w.value.* = 5;
    w.untrack();
    w.deinit();
    try t.expectEqual(4, c.value);
    try s.notify();
    try t.expectEqual(5, c.value);
}

test "bounded executor re-arms leftover work after success and error" {
    const C = struct {
        executor: g.Executor = .{},
        first: g.Task = .{ .run = append },
        second: g.Task = .{ .run = noop },
        third: g.Task = .{ .run = noop },
        wakes: usize = 0,
        fail: bool,

        fn append(task: *g.Task) anyerror!void {
            const c: *@This() = @fieldParentPtr("first", task);
            c.executor.enqueue(&c.third);
            if (c.fail) return error.Transient;
        }
        fn noop(_: *g.Task) anyerror!void {}
        fn wake(c: *@This()) void {
            c.wakes += 1;
        }
    };
    for ([_]bool{ false, true }) |fail| {
        var c = C{ .fail = fail };
        c.executor.setWake(&c, C.wake);
        c.executor.enqueue(&c.first);
        c.executor.enqueue(&c.second);
        try t.expectEqual(1, c.wakes);
        if (fail) try t.expectError(error.Transient, c.executor.drain()) else try c.executor.drain();
        try t.expectEqual(2, c.wakes);
        try t.expect(c.executor.hasWork());
        try c.executor.drain();
        try t.expect(!c.executor.hasWork());
        try t.expectEqual(2, c.wakes);
    }
}

test "batch body error takes precedence and consumes simultaneous immediate error" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const C = struct {
        fn render(signal: g.RwSignal(i32)) !void {
            if (try signal.get() != 0) return error.RenderFailure;
        }
        fn body(signal: g.RwSignal(i32)) !void {
            try signal.set(1);
            return error.BodyFailure;
        }
        fn success(signal: g.RwSignal(i32)) !void {
            try signal.set(2);
        }
    };
    const a = try g.RwSignal(i32).new(root, 0);
    const b = try g.RwSignal(i32).new(root, 0);
    _ = try g.ImmediateEffect.new(root, a, C.render);
    try t.expectError(error.BodyFailure, rt.batch(a, C.body));
    try b.set(2);
    try t.expectError(error.RenderFailure, rt.batch(a, C.success));
    try b.set(3);
}

test "an immediate failure cannot reach a sibling callback's unrelated setter" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const C = struct {
        a: g.RwSignal(i32),
        b: g.RwSignal(i32),
        completed: bool = false,

        fn first(c: *@This()) !void {
            if (try c.a.get() == 1) return error.First;
        }
        fn second(c: *@This()) anyerror!void {
            if (try c.a.get() == 1) {
                try c.b.set(2);
                c.completed = true;
            }
        }
    };
    var c = C{ .a = try g.RwSignal(i32).new(owner, 0), .b = try g.RwSignal(i32).new(owner, 0) };
    _ = try g.ImmediateEffect.new(owner, &c, C.first);
    _ = try g.ImmediateEffect.new(owner, &c, C.second);
    try t.expectError(error.First, c.a.set(1));
    try t.expect(c.completed);
    try c.b.set(3);
}

test "host task budget preserves FIFO, yields on self-wake, and rearms remaining work" {
    const Worker = struct {
        executor: *g.Executor,
        task: g.Task = .{ .run = run },
        runs: usize = 0,
        wakes: usize = 0,
        requeue: bool = false,

        fn run(task: *g.Task) anyerror!void {
            const self: *@This() = @fieldParentPtr("task", task);
            self.runs += 1;
            if (self.requeue) self.executor.enqueue(task);
        }
        fn wake(self: *@This()) void {
            self.wakes += 1;
        }
    };
    var ex: g.Executor = .{};
    var a = Worker{ .executor = &ex, .requeue = true };
    var b = Worker{ .executor = &ex };
    var c = Worker{ .executor = &ex };
    ex.setWake(&a, Worker.wake);
    ex.enqueue(&a.task);
    ex.enqueue(&b.task);
    ex.enqueue(&c.task);
    try ex.runFor(2);
    try t.expectEqual(1, a.runs);
    try t.expectEqual(1, b.runs);
    try t.expectEqual(0, c.runs);
    try t.expectEqual(2, a.wakes);
    try ex.runFor(1);
    try t.expectEqual(1, c.runs);
    try t.expectEqual(1, a.runs);
    try ex.runFor(64);
    try t.expectEqual(2, a.runs);
    try t.expectEqual(4, a.wakes);
    a.requeue = false;
    try ex.runFor(1);
    try t.expect(!ex.hasWork());
    try t.expectEqual(4, a.wakes);
}

test "external publication errors preserve the first failure until checked or batched" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const publish = struct {
        fn run(runtime: *g.Runtime) void {
            runtime.recordImmediateFailure(error.First);
            runtime.recordImmediateFailure(error.Second);
        }
    }.run;
    publish(&rt);
    try t.expectError(error.First, rt.checkImmediate());
    try rt.checkImmediate();
    rt.recordImmediateFailure(error.Next);
    try t.expectError(error.Next, rt.checkImmediate());
    try t.expectError(error.First, rt.batch(&rt, publish));
    try rt.checkImmediate();
}

test "immediate effects run depth first after every sibling memo is marked" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const View = struct {
        input: g.RwSignal(i32),
        left: g.Memo(i32) = undefined,
        right: g.Memo(i32) = undefined,
        indirect_runs: usize = 0,
        direct_runs: usize = 0,

        fn read(v: *@This()) !i32 {
            return v.input.get();
        }
        fn indirect(v: *@This()) !void {
            const left = try v.left.get();
            // Only the left path enqueues this effect. Reading the right path
            // would return a stale value if the walk flushed at the first leaf.
            try t.expectEqual(left, try v.right.getUntracked());
            try t.expectEqual(v.direct_runs, v.indirect_runs);
            v.indirect_runs += 1;
        }
        fn direct(v: *@This()) !void {
            try v.input.track();
            v.direct_runs += 1;
            try t.expectEqual(v.indirect_runs, v.direct_runs);
        }
    };
    var v = View{ .input = try .new(root, 0) };
    v.left = try .new(root, &v, View.read);
    v.right = try .new(root, &v, View.read);
    _ = try g.ImmediateEffect.new(root, &v, View.indirect);
    _ = try g.ImmediateEffect.new(root, &v, View.direct);
    try v.input.set(1);
    try v.input.set(2);
    try t.expectEqual(3, v.indirect_runs);
    try t.expectEqual(3, v.direct_runs);
}
