//! Checks graph transactions across component lifetimes, failures or reentry.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;
const expectIdle = @import("../testing/subscribers.zig").expectIdle;
const Counter = @import("../testing/counter.zig").Counter;
const Text = @import("../testing/payload.zig").Text;
const Q = @import("../testing/payload.zig").Q;
const shout = @import("../testing/payload.zig").shout;
const Src = @import("../testing/payload.zig").Src;
const square = @import("../testing/payload.zig").square;
const source = @import("../testing/payload.zig").source;
const Derived = g.AsyncDerived(u32);
const Search = g.Action(Q, Text);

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

test "immediate callback may close a queued sibling, reschedule itself, and return errors" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const s = try g.RwSignal(i32).new(root, 0);
    const child = try root.child();
    const C = struct {
        signal: g.RwSignal(i32),
        sibling: g.Owner,
        runs: usize = 0,
        fn run(c: *@This()) anyerror!void {
            c.runs += 1;
            switch (try c.signal.get()) {
                1 => {
                    c.sibling.deinit();
                    try c.signal.set(2);
                },
                3 => return error.Transient,
                else => {},
            }
        }
    };
    var c = C{ .signal = s, .sibling = child };
    var other = Counter{ .signal = s.split()[0] };
    _ = try g.ImmediateEffect.new(root, &c, C.run);
    _ = try g.ImmediateEffect.new(child, &other, Counter.render);
    try s.set(1);
    try t.expectEqual(3, c.runs);
    try t.expectEqual(1, other.runs);
    try t.expectError(error.Transient, s.set(3));
    try s.set(4);
    try t.expectEqual(5, c.runs);
}

test "channel clones coalesce and only the final sender closes" {
    var ex: g.Executor = .{};
    var task = g.Task{ .run = struct {
        fn run(_: *g.Task) anyerror!void {}
    }.run };
    const channel = try g.Channel.init(t.allocator, &ex, &task);
    defer channel.receiver.deinit();
    const second = channel.sender.clone();
    channel.sender.notify();
    channel.sender.deinit();
    second.notify();
    try t.expectEqual(1, ex.pending);
    try ex.drain();
    try t.expect(channel.receiver.poll() == .ready);
    try t.expect(channel.receiver.poll() == .pending);
    second.deinit();
    try t.expect(ex.hasWork());
    try t.expect(channel.receiver.poll() == .closed);
}

test "deferred guard cleanup is safe after commit, early return, and effect failure" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const C = struct {
        signal: g.RwSignal(i32),
        runs: usize = 0,

        fn render(c: *@This()) !void {
            c.runs += 1;
            if (try c.signal.get() == 3) return error.RenderFailure;
        }

        fn edit(c: *@This(), value: i32) !void {
            var w = try c.signal.write();
            defer w.deinit();
            w.value.* = value;
            if (value == 2) return error.EarlyReturn;
            try w.commit();
            try w.commit();
        }
    };
    var c = C{ .signal = try g.RwSignal(i32).new(root, 0) };
    _ = try g.ImmediateEffect.new(root, &c, C.render);
    try c.edit(1);
    try t.expectError(error.EarlyReturn, c.edit(2));
    try t.expectError(error.RenderFailure, c.edit(3));
    try c.edit(4);
    try t.expectEqual(5, c.runs);
    var r = try c.signal.readUntracked();
    defer r.deinit();
    try t.expectEqual(4, r.value.*);
    root.deinit();
    r.deinit();
    try t.expectEqual(0, rt.stats.guards);
    try t.expectEqual(0, rt.stats.nodes);
}

test "parent effect unpublishes child pointer before close and cleanup writes safely" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const Child = struct {
        owner: g.Owner,
        mask: g.RwSignal(std.StaticBitSet(128)),
    };
    const C = struct {
        open: g.RwSignal(bool),
        current: g.RwSignal(?*Child),
        active: g.RwSignal(bool),
        visible: g.Memo(std.StaticBitSet(128)) = undefined,
        draws: usize = 0,

        fn toggle(c: *@This()) anyerror!void {
            if (try c.open.get()) return;
            const ptr = try c.current.getUntracked() orelse return;
            try c.current.set(null);
            ptr.owner.deinit();
        }
        fn cleanup(c: *@This()) void {
            c.active.set(false) catch @panic("unavailable parent");
        }
        fn compute(c: *@This()) anyerror!std.StaticBitSet(128) {
            const ptr = try c.current.get() orelse return .empty;
            return ptr.mask.get();
        }
        fn draw(c: *@This()) anyerror!void {
            _ = try c.visible.get();
            c.draws += 1;
        }
    };
    var child = Child{ .owner = try owner.child(), .mask = undefined };
    var mask: std.StaticBitSet(128) = .empty;
    mask.set(110);
    child.mask = try .new(child.owner, mask);
    var c = C{
        .open = try .new(owner, true),
        .current = try .new(owner, &child),
        .active = try .new(owner, true),
    };
    c.visible = try .new(owner, &c, C.compute);
    try child.owner.onCleanup(&c, C.cleanup);
    _ = try g.RenderEffect.new(owner, &c, C.toggle);
    _ = try g.RenderEffect.new(owner, &c, C.draw);
    try child.mask.set(mask);
    try rt.executor.runUntilIdle();
    try t.expectEqual(1, c.draws);
    const callback_data: *g.RwSignal(bool) = &c.open;
    try callback_data.set(false);
    try rt.executor.runFor(1);
    try t.expect(child.owner.isDisposed());
    try t.expect(!try c.active.getUntracked());
    try t.expect((try c.current.getUntracked()) == null);
    try t.expectEqual(0, (try c.visible.getUntracked()).count());
    try rt.executor.runUntilIdle();
    try t.expectEqual(2, c.draws);
}

test "a failed branch change releases partial subscriptions and retries on the old branch" {
    var allocator = t.FailingAllocator.init(t.allocator, .{});
    var rt = g.Runtime.init(allocator.allocator());
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const View = struct {
        allocator: *t.FailingAllocator,
        common: [8]g.Trigger = undefined,
        use_new: g.RwSignal(bool),
        old: g.RwSignal(u32),
        first: g.RwSignal(u32),
        second: g.RwSignal(u32),
        fail: bool = true,
        value: u32 = 0,

        fn render(v: *@This()) !void {
            for (v.common) |trigger| try trigger.track();
            if (!try v.use_new.get()) {
                v.value = try v.old.get();
                return;
            }
            const first = try v.first.get();
            if (v.fail) v.allocator.fail_index = v.allocator.alloc_index;
            defer v.allocator.fail_index = std.math.maxInt(usize);
            v.value = first + try v.second.get();
        }
    };
    var v = View{
        .allocator = &allocator,
        .use_new = try .new(root, false),
        .old = try .new(root, 1),
        .first = try .new(root, 2),
        .second = try .new(root, 3),
    };
    for (&v.common) |*trigger| trigger.* = try .new(root);
    _ = try g.RenderEffect.new(root, &v, View.render);
    try v.use_new.set(true);
    try t.expectError(error.OutOfMemory, rt.executor.runUntilIdle());
    try t.expectEqual(1, v.value);
    try expectIdle(v.first.ref.get().?.*, 0);
    try expectIdle(v.old.ref.get().?.*, 1);
    try v.first.set(4);
    try t.expect(!rt.executor.hasWork());
    v.fail = false;
    try v.old.notify();
    try rt.executor.runUntilIdle();
    try t.expectEqual(7, v.value);
    try v.old.notify();
    try t.expect(!rt.executor.hasWork());
    try v.first.set(5);
    try rt.executor.runUntilIdle();
    try t.expectEqual(8, v.value);
}

test "deep nesting and a reentrant immediate effect preserve each observer's reads" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const Layer = struct {
        shared: g.RwSignal(u32),
        common: []const g.Trigger,
        pulse: g.Trigger,
        child: ?g.Memo(u32),
        runs: usize = 0,

        fn compute(l: *@This()) !u32 {
            for (l.common) |trigger| try trigger.track();
            try l.shared.track();
            const sum = if (l.child) |m| try m.get() else 0;
            if (l.child == null) try l.pulse.notify();
            return sum + try l.shared.get();
        }

        fn observe(l: *@This()) !void {
            for (l.common) |trigger| try trigger.track();
            try l.pulse.track();
            try l.shared.track();
            l.runs += 1;
        }
    };
    const shared = try g.RwSignal(u32).new(root, 1);
    const pulse = try g.Trigger.new(root);
    var common: [8]g.Trigger = undefined;
    for (&common) |*trigger| trigger.* = try .new(root);
    var layers: [36]Layer = undefined;
    var head: ?g.Memo(u32) = null;
    for (&layers) |*l| {
        l.* = .{ .shared = shared, .common = &common, .pulse = pulse, .child = head };
        head = try g.Memo(u32).new(root, l, Layer.compute);
    }
    _ = try g.ImmediateEffect.new(root, &layers[0], Layer.observe);
    try t.expectEqual(36, try head.?.get());
    try t.expectEqual(2, layers[0].runs);
    try shared.set(2);
    try t.expectEqual(72, try head.?.get());
    try t.expectEqual(4, layers[0].runs);
    try expectIdle(shared.ref.get().?.*, 37);
    try expectIdle(common[0].ref.get().?.*, 37);
}

fn ownedSignals(a: std.mem.Allocator) !void {
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    var first = try Text.init(a, "first");
    const s = g.RwSignal(Text).newWithDrop(root, first, Text.deinit) catch |err| {
        first.deinit();
        return err;
    };
    try s.set(try Text.init(a, "second"));
    var w = try s.write();
    defer w.deinit();
    w.replace(try Text.init(a, "third"));
    try w.commit();
    var shared = try Text.init(a, "shared");
    const arc = g.ArcRwSignal(Text).newWithDrop(&rt, shared, Text.deinit) catch |err| {
        shared.deinit();
        return err;
    };
    defer arc.deinit();
    try arc.set(try Text.init(a, "updated"));
    var r = try s.readUntracked();
    defer r.deinit();
    root.deinit();
    try t.expectEqualStrings("third", r.value.s);
}

test "owned signals transfer on success, replace exactly once and pin through teardown" {
    try t.checkAllAllocationFailures(t.allocator, ownedSignals, .{});
}

fn allFailures(a: std.mem.Allocator) !void {
    // Pool refusal lets us exercise every allocation on the calling
    // thread, including job storage, without sharing FailingAllocator.
    var pool = std.Io.Threaded.init(t.allocator, .{ .concurrent_limit = .nothing });
    defer pool.deinit();
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    var worker = g.Worker{
        .rt = &rt,
        .io = pool.io(),
        .gpa = a,
        .limit = 2,
        .host = &rt,
        .wake = struct {
            fn wake(_: *anyopaque) void {}
        }.wake,
    };
    defer worker.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();

    var input = Q{ .text = try Text.init(a, "tile") };
    const token = worker.submitScoped(root, Q, Text, input, {}, shout, struct {
        fn done(_: void, result: anyerror!Text) !void {
            try t.expectError(error.ConcurrencyUnavailable, result);
        }
    }.done) catch |err| {
        input.deinit();
        return err;
    };
    try rt.executor.runUntilIdle();
    token.cancel();

    const action = try Search.new(root, &worker, shout);
    _ = try action.dispatch(.{ .text = try Text.init(a, "hello") });
    const ticket = try action.begin(.{ .text = try Text.init(a, "manual") });
    try ticket.resolve(try Text.init(a, "result"));
    try action.clear();
    _ = try action.dispatchLatest(.{ .text = try Text.init(a, "replace") });
    const multi = try g.MultiAction(Q, Text).new(root, &worker, shout);
    _ = try multi.dispatch(.{ .text = try Text.init(a, "job") });
    const stream = try g.Stream(Text).new(root);
    try stream.send(try Text.init(a, "sample"));

    const C = struct {
        root: g.Owner,
        worker: *g.Worker,
        sig: g.RwSignal(u32),
        fn begin(c: @This()) !void {
            const d = try Derived.new(c.root, c.worker, Src{ .sig = c.sig, .gate = null }, source, square);
            _ = try g.RenderEffect.new(c.root, d, show);
        }
        fn show(d: Derived) !void {
            var r = try d.read();
            defer r.deinit();
        }
        fn done(_: @This()) void {}
    };
    _ = try g.Suspense.provide(root);
    const c = C{ .root = root, .worker = &worker, .sig = try .new(root, 1) };
    try g.transition(root, c, C.begin, C.done);
    try rt.executor.runUntilIdle();
    try c.sig.set(2);
    try rt.executor.runUntilIdle();
}

test "all async constructors, dispatch, owned clones, subscriptions, stream and transition unwind on OOM" {
    try t.checkAllAllocationFailures(t.allocator, allFailures, .{});
}

test "executor cancellation detaches the only task, head, middle and tail without disturbing FIFO" {
    const Trace = struct {
        order: [5]usize = undefined,
        len: usize = 0,
        wakes: usize = 0,

        fn wake(trace: *@This()) void {
            trace.wakes += 1;
        }
    };
    const Entry = struct {
        task: g.Task = .{ .run = run },
        id: usize,
        trace: *Trace,

        fn run(task: *g.Task) !void {
            const entry: *@This() = @fieldParentPtr("task", task);
            const trace = entry.trace;
            try t.expect(trace.len < trace.order.len);
            trace.order[trace.len] = entry.id;
            trace.len += 1;
        }
    };
    var trace: Trace = .{};
    var executor: g.Executor = .{};
    executor.setWake(&trace, Trace.wake);
    var entries: [5]Entry = undefined;
    for (&entries, 0..) |*entry, id| entry.* = .{ .id = id, .trace = &trace };

    const only = &entries[0].task;
    executor.cancel(only);
    executor.enqueue(only);
    executor.enqueue(only);
    try t.expectEqual(1, executor.pending);
    executor.cancel(only);
    executor.cancel(only);
    try t.expectEqual(0, executor.pending);
    try t.expect(!executor.hasWork());
    try t.expectEqual(1, trace.wakes);

    for (&entries) |*entry| executor.enqueue(&entry.task);
    try t.expectEqual(entries.len, executor.pending);
    const removed = [_]usize{ 2, 0, 4 };
    for (removed) |id| {
        const task = &entries[id].task;
        executor.cancel(task);
        executor.cancel(task);
        try t.expect(!task.queued and task.prev == null and task.next == null);
    }
    try t.expectEqual(2, executor.pending);
    for (removed) |id| executor.enqueue(&entries[id].task);
    executor.enqueue(&entries[3].task);

    try executor.runUntilIdle();
    try t.expectEqualSlices(usize, &.{ 1, 3, 2, 0, 4 }, trace.order[0..trace.len]);
    try t.expectEqual(0, executor.pending);
    try t.expect(!executor.hasWork());
    try t.expectEqual(2, trace.wakes);
}

test "executor cancellation and enqueue inside runFor or drain preserve the budget and rearm the wake" {
    const Turn = struct {
        executor: g.Executor = .{},
        driver: g.Task = .{ .run = drive },
        victim: g.Task = .{ .run = unexpected },
        added: g.Task = .{ .run = record },
        driver_runs: usize = 0,
        added_runs: usize = 0,
        wakes: usize = 0,

        fn drive(task: *g.Task) !void {
            const turn: *@This() = @fieldParentPtr("driver", task);
            try t.expect(!task.queued and task.prev == null and task.next == null);
            turn.driver_runs += 1;
            if (turn.driver_runs == 2) return;

            turn.executor.cancel(task);
            turn.executor.cancel(&turn.victim);
            try t.expect(!turn.executor.hasWork());
            turn.executor.enqueue(&turn.added);
            turn.executor.enqueue(task);
            try t.expectEqual(1, turn.wakes);
        }

        fn unexpected(_: *g.Task) !void {
            return error.CancelledTaskRan;
        }

        fn record(task: *g.Task) !void {
            const turn: *@This() = @fieldParentPtr("added", task);
            turn.added_runs += 1;
        }

        fn wake(turn: *@This()) void {
            turn.wakes += 1;
        }
    };
    for ([_]bool{ false, true }) |drain| {
        var turn: Turn = .{};
        const executor = &turn.executor;
        executor.setWake(&turn, Turn.wake);
        executor.enqueue(&turn.driver);
        executor.enqueue(&turn.victim);

        if (drain) try executor.drain() else try executor.runFor(1);
        try t.expectEqual(1, turn.driver_runs);
        try t.expectEqual(@as(usize, if (drain) 1 else 0), turn.added_runs);
        try t.expectEqual(@as(usize, if (drain) 1 else 2), executor.pending);
        try t.expectEqual(2, turn.wakes);

        try executor.drain();
        try t.expectEqual(2, turn.driver_runs);
        try t.expectEqual(1, turn.added_runs);
        try t.expectEqual(0, executor.pending);
        try t.expect(!executor.hasWork());
        try t.expectEqual(2, turn.wakes);
    }
}

test "executor enqueues 100,000 tasks and cancels out of order while preserving FIFO for survivors" {
    const Entry = struct {
        task: g.Task = .{ .run = run },
        id: usize,
        next_id: *usize,

        fn run(task: *g.Task) !void {
            const entry: *@This() = @fieldParentPtr("task", task);
            try t.expectEqual(entry.next_id.*, entry.id);
            entry.next_id.* += 2;
        }
    };
    var executor: g.Executor = .{};
    var next_id: usize = 0;
    const entries = try t.allocator.alloc(Entry, 100_000);
    defer t.allocator.free(entries);
    for (entries, 0..) |*entry, id| {
        entry.* = .{ .id = id, .next_id = &next_id };
        executor.enqueue(&entry.task);
    }
    try t.expectEqual(entries.len, executor.pending);

    // Remove the odd IDs from tail to head, leaving every even ID queued.
    for (0..entries.len / 2) |offset| {
        const id = entries.len - 1 - 2 * offset;
        executor.cancel(&entries[id].task);
    }
    try t.expectEqual(entries.len / 2, executor.pending);

    try executor.drain();
    try t.expectEqual(entries.len, next_id);
    try t.expectEqual(0, executor.pending);
    try t.expect(!executor.hasWork());
}
