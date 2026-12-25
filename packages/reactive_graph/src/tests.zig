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

test "context shadows by type, soft cleanup preserves it, pause consumes wakes without replay" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const child = try owner.child();
    try owner.provideContext(@as(u32, 8));
    try owner.provideContext(@as(i32, 3));
    try t.expectEqual(8, child.useContext(u32).?);
    try child.provideContext(@as(u32, 4));
    try child.provideContext(@as(u32, 5));
    child.cleanup();
    try t.expectEqual(5, child.useContext(u32).?);
    try t.expectEqual(3, child.useContext(i32).?);
    try t.expectEqual(8, owner.useContext(u32).?);
    try t.expect(child.useContext(u64) == null);
    const s = try g.RwSignal(i32).new(owner, 1);
    var c = Counter{ .signal = s.split()[0] };
    _ = try g.RenderEffect.new(child, &c, Counter.render);
    owner.pause();
    try t.expect((try child.child()).paused());
    try s.set(9);
    try rt.executor.runUntilIdle();
    owner.unpause();
    try rt.executor.runUntilIdle();
    try t.expectEqual(1, c.runs);
    try s.set(10);
    try rt.executor.runUntilIdle();
    try t.expectEqual(2, c.runs);
    try t.expectEqual(10, c.value);
}

test "nonreactive stored values and fallible visitor flattening" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const C = struct {
        fn read(_: void, x: *const i32) !i32 {
            if (x.* < 0) return error.Negative;
            return x.*;
        }
        fn increment(_: void, x: *i32) void {
            x.* += 1;
        }
    };
    const v = try g.StoredValue(i32).new(owner, 1);
    try v.updateValue({}, C.increment);
    try t.expectEqual(2, try v.withValue({}, C.read));
    const shared = try g.ArcStoredValue(i32).new(&rt, 3);
    defer shared.deinit();
    const copy = shared.clone();
    defer copy.deinit();
    try copy.setValue(5);
    try t.expectEqual(5, try shared.getValue());
    const s = try g.RwSignal(i32).new(owner, -2);
    try t.expectError(error.Negative, s.with({}, C.read));
    try s.update({}, C.increment);
    try t.expectEqual(-1, try s.getUntracked());
    owner.cleanup();
    try t.expectError(error.Disposed, v.getValue());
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

fn watchAndSelect(a: std.mem.Allocator) !void {
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const C = struct {
        rt: *g.Runtime,
        choice: g.RwSignal(u32),
        format: g.RwSignal(u32),
        saves: usize = 0,
        saved: u32 = 0,

        fn dep(c: *@This()) !u32 {
            try t.expect(g.Owner.current(c.rt) != null);
            return c.choice.get();
        }
        fn save(c: *@This(), value: u32, prev: ?u32) anyerror!void {
            try t.expect(g.Owner.current(c.rt) == null);
            try t.expectEqual(1, prev.?);
            c.saved = value + try c.format.get();
            c.saves += 1;
        }
    };
    var c = C{ .rt = &rt, .choice = try g.RwSignal(u32).new(owner, 1), .format = try g.RwSignal(u32).new(owner, 10) };
    _ = try g.watch(owner, &c, C.dep, C.save, false);
    const selector = try g.Selector(u32).new(owner, &c, C.dep);
    const Row = struct {
        key: u32,
        selector: g.Selector(u32),
        runs: usize = 0,
        selected: bool = false,

        fn draw(r: *@This()) !void {
            r.selected = try r.selector.selected(r.key);
            r.runs += 1;
        }
    };
    var rows: [3]Row = undefined;
    for (&rows, 1..) |*row, key| {
        row.* = .{ .key = @intCast(key), .selector = selector };
        _ = try g.RenderEffect.new(owner, row, Row.draw);
    }
    try rt.executor.runUntilIdle();
    try t.expectEqual(0, c.saves);
    try c.format.set(20);
    try c.choice.set(2);
    try rt.executor.runUntilIdle();
    try t.expectEqual(22, c.saved);
    try t.expectEqual(1, c.saves);
    try c.format.set(30);
    try t.expect(!rt.executor.hasWork());
    try t.expect(!rows[0].selected and rows[1].selected and !rows[2].selected);
    try t.expectEqual(2, rows[0].runs);
    try t.expectEqual(2, rows[1].runs);
    try t.expectEqual(1, rows[2].runs);
    selector.remove(3);
    selector.clear();
    selector.deinit();
}

test "watch isolates handler reads, selector wakes just two keys, allocation failure unwinds" {
    try t.checkAllAllocationFailures(t.allocator, watchAndSelect, .{});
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

test "every failed second mount preserves original subscriber and frees all partial resources" {
    var offset: usize = 0;
    while (true) : (offset += 1) {
        var allocator = t.FailingAllocator.init(t.allocator, .{});
        var rt = g.Runtime.init(allocator.allocator());
        defer rt.deinit();
        const root = try g.Owner.new(&rt);
        defer root.deinit();
        const signal = try g.RwSignal(i32).new(root, 1);
        var existing = Counter{ .signal = signal.split()[0] };
        var other = existing;
        _ = try g.RenderEffect.new(root, &existing, Counter.render);
        const before = rt.stats;
        allocator.fail_index = allocator.alloc_index + offset;
        const second = g.RenderEffect.new(root, &other, Counter.render);
        allocator.fail_index = std.math.maxInt(usize);
        if (second) |effect| {
            effect.deinit();
            break;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
        try rt.executor.runUntilIdle();
        try t.expectEqualDeep(before, rt.stats);
        try signal.set(7);
        try rt.executor.runUntilIdle();
        try t.expectEqual(7, existing.value);
        try t.expectEqual(0, other.runs);
    }
    try t.expect(offset > 0);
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

test "watch keeps completed dependency reads across first and later handler failures" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const C = struct {
        use_b: g.RwSignal(bool),
        a: g.RwSignal(i32),
        b: g.RwSignal(i32),
        attempts: usize = 0,
        previous: ?i32 = null,
        saved: ?i32 = null,

        fn dependency(c: *@This()) !i32 {
            return if (try c.use_b.get()) c.b.get() else c.a.get();
        }
        fn save(c: *@This(), value: i32, previous: ?i32) !void {
            c.attempts += 1;
            if (c.attempts == 1 or c.attempts == 3) return error.Disk;
            c.previous = previous;
            c.saved = value;
        }
    };
    var c = C{
        .use_b = try g.RwSignal(bool).new(root, false),
        .a = try g.RwSignal(i32).new(root, 1),
        .b = try g.RwSignal(i32).new(root, 10),
    };
    _ = try g.watch(root, &c, C.dependency, C.save, true);
    try t.expectError(error.Disk, rt.executor.drain());
    try t.expect(!rt.executor.hasWork());
    try c.a.set(2);
    try rt.executor.runUntilIdle();
    try t.expectEqual(@as(?i32, 2), c.saved);
    try t.expect(c.previous == null);
    try c.use_b.set(true);
    try t.expectError(error.Disk, rt.executor.drain());
    try c.a.set(3);
    try t.expect(!rt.executor.hasWork());
    try c.b.set(11);
    try rt.executor.runUntilIdle();
    try t.expectEqual(@as(?i32, 11), c.saved);
    try t.expectEqual(@as(?i32, 2), c.previous);
    try t.expectEqual(4, c.attempts);
}

test "paused first turn delays subscription until resume, with no replay for existing watches" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const C = struct {
        signal: g.RwSignal(i32),
        calls: usize = 0,
        value: i32 = 0,

        fn dependency(c: *@This()) !i32 {
            return c.signal.get();
        }
        fn save(c: *@This(), value: i32, _: ?i32) void {
            c.calls += 1;
            c.value = value;
        }
    };
    var c = C{ .signal = try g.RwSignal(i32).new(root, 1) };
    const child = try root.child();
    _ = try g.watch(child, &c, C.dependency, C.save, true);
    root.pause();
    try rt.executor.runUntilIdle();
    try t.expect(!rt.executor.hasWork());
    try t.expectEqual(0, c.calls);
    root.unpause();
    try c.signal.set(2);
    try rt.executor.runUntilIdle();
    try t.expectEqual(1, c.calls);
    try t.expectEqual(2, c.value);
    root.pause();
    try c.signal.set(3);
    try rt.executor.runUntilIdle();
    root.unpause();
    try t.expect(!rt.executor.hasWork());
    try c.signal.set(4);
    try rt.executor.runUntilIdle();
    try t.expectEqual(2, c.calls);
    try t.expectEqual(4, c.value);
    root.pause();
    _ = try g.watch(child, &c, C.dependency, C.save, true);
    try rt.executor.runUntilIdle();
    child.deinit();
    root.unpause();
    try rt.executor.runUntilIdle();
    try t.expectEqual(0, rt.stats.tasks);
    try t.expectEqual(2, c.calls);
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

test "tracking is local to the active computation, including untracked memo pulls" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var other = g.Runtime.init(t.allocator);
    defer other.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const Context = struct {
        rt: *const g.Runtime,
        other: *const g.Runtime,
        memo: g.Memo(bool) = undefined,
        handled: bool = false,

        fn compute(c: *@This()) !bool {
            try t.expect(!c.other.isTracking());
            return c.rt.isTracking();
        }
        fn dependency(c: *@This()) !bool {
            try t.expect(c.rt.isTracking());
            return c.memo.get();
        }
        fn handler(c: *@This(), value: bool, _: ?bool) !void {
            try t.expect(value);
            try t.expect(!c.rt.isTracking());
            c.handled = true;
        }
    };
    var c = Context{ .rt = &rt, .other = &other };
    c.memo = try .new(root, &c, Context.compute);
    try t.expect(!rt.isTracking());
    try t.expect(try c.memo.getUntracked());
    try t.expect(!rt.isTracking());
    _ = try g.watch(root, &c, Context.dependency, Context.handler, true);
    try rt.executor.runUntilIdle();
    try t.expect(c.handled);
    try t.expect(!rt.isTracking());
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

test "wide nested memos deduplicate shared sources and replace reordered equal branches" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const Wide = struct {
        inputs: [1024]g.RwSignal(u32) = undefined,
        reverse: g.RwSignal(bool),
        narrow: bool = false,
        inner: g.Memo(u32) = undefined,
        inner_runs: usize = 0,
        outer_runs: usize = 0,

        fn constant(w: *@This()) !u32 {
            w.inner_runs += 1;
            for (w.inputs) |s| try s.track();
            return 0;
        }

        fn sum(w: *@This()) !u32 {
            w.outer_runs += 1;
            const reverse = try w.reverse.get();
            if (w.narrow) return w.inputs[0].get();
            const first: usize = if (reverse) 256 else 0;
            // The inner memo touches all the sources read so far, as well
            // as those the outer memo is about to read for the first time.
            for (w.inputs[first..][0..512]) |s| try s.track();
            var total = try w.inner.get();
            for (0..768) |i| total += try w.inputs[if (reverse) 1023 - i else i].get();
            return total;
        }
    };
    var w = Wide{ .reverse = try .new(root, false) };
    for (&w.inputs) |*s| s.* = try .new(root, 1);
    w.inner = try .new(root, &w, Wide.constant);
    const outer = try g.Memo(u32).new(root, &w, Wide.sum);
    try t.expectEqual(768, try outer.get());
    try w.inputs[0].set(2);
    try w.reverse.set(true);
    try t.expectEqual(768, try outer.get());
    try t.expectEqual(2, w.inner_runs);
    try t.expectEqual(2, w.outer_runs);
    try t.expectEqual(770, outer.ref.get().?.get().sources.edges.items.len);
    try w.inputs[0].set(3);
    try t.expectEqual(768, try outer.get());
    try t.expectEqual(3, w.inner_runs);
    try t.expectEqual(2, w.outer_runs);
    try w.inputs[1023].set(5);
    try t.expectEqual(772, try outer.get());
    try t.expectEqual(3, w.outer_runs);
    w.narrow = true;
    try w.reverse.notify();
    try t.expectEqual(3, try outer.get());
    try w.inputs[1023].set(6);
    try t.expectEqual(3, try outer.get());
    try t.expectEqual(4, w.outer_runs);
    w.narrow = false;
    try w.reverse.notify();
    try t.expectEqual(773, try outer.get());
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
    try t.expectEqual(0, v.first.ref.get().?.get().source_marks);
    try t.expectEqual(0, v.old.ref.get().?.get().source_marks);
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
    try t.expectEqual(37, shared.ref.get().?.get().subscribers.edges.items.len);
    try t.expectEqual(0, shared.ref.get().?.get().source_marks);
}
