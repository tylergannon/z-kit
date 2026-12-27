//! Checks which reads survive a change of computation.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;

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
    try t.expectEqual(770, outer.ref.get().?.get().sources.count());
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

/// A pull must leave no trace of itself in the runtime or in any node.
fn expectSettled(rt: *const g.Runtime, memos: anytype) !void {
    try t.expect(!rt.isTracking());
    try t.expect(rt.current_owner == null);
    try t.expectEqual(0, rt.tracking_depth);
    try t.expectEqual(0, rt.stats.guards);
    for (memos) |memo| {
        const n = memo.ref.get().?.get();
        try t.expect(!n.checking and !n.running);
        try t.expect(n.pull.parent == null and n.pull.index == 0);
        try t.expect(n.pull.opened == 0 and n.pull.passes == 0 and n.pull.retries == 0);
        try t.expectEqual(0, n.source_marks);
        try t.expectEqual(0, n.next.count());
    }
}

/// Memos in a line, each adding one to the one before it.
const Chain = struct {
    const Cell = struct {
        chain: *Chain,
        index: usize,

        fn compute(cell: Cell) anyerror!u64 {
            const c = cell.chain;
            c.runs += 1;
            const frame = @frameAddress();
            c.low = @min(c.low, frame);
            c.high = @max(c.high, frame);
            c.deepest = @max(c.deepest, c.input.ref.rt.tracking_depth);
            if (cell.index == 0) return if (c.parity) try c.input.get() % 2 else c.input.get();
            const value = try c.memos[cell.index - 1].get();
            if (c.fail_at == cell.index) return error.Transient;
            return value + 1;
        }
    };
    input: g.RwSignal(u64),
    memos: []g.Memo(u64),
    parity: bool = false,
    fail_at: ?usize = null,
    runs: usize = 0,
    low: usize = std.math.maxInt(usize),
    high: usize = 0,
    deepest: usize = 0,

    /// Built from the input outward, so each first run finds a clean input.
    fn establish(c: *Chain, owner: g.Owner) !void {
        for (c.memos, 0..) |*memo, i| {
            memo.* = try .new(owner, Cell{ .chain = c, .index = i }, Cell.compute);
            try t.expectEqual(i, try memo.get());
        }
        c.resetCounters();
    }

    fn last(c: *Chain) g.Memo(u64) {
        return c.memos[c.memos.len - 1];
    }

    fn resetCounters(c: *Chain) void {
        c.runs = 0;
        c.low = std.math.maxInt(usize);
        c.high = 0;
        c.deepest = 0;
    }
};

test "a 100,000 memo chain settles in constant stack without allocating" {
    const len = 100_000;
    // Counts every request, and refuses all of them while fail_index is low.
    var counting = std.testing.FailingAllocator.init(t.allocator, .{});
    var rt = g.Runtime.init(counting.allocator());
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const memos = try t.allocator.alloc(g.Memo(u64), len);
    defer t.allocator.free(memos);
    var c = Chain{ .input = try .new(root, 0), .memos = memos };
    try c.establish(root);

    counting.fail_index = counting.alloc_index;
    // The first edit after the initial run, then repeats.
    for ([_]u64{ 5, 6, 7 }) |value| {
        c.resetCounters();
        try c.input.set(value);
        try t.expectEqual(value + len - 1, try c.last().get());
        try t.expectEqual(len, c.runs);
        // Every computation ran at the same native stack depth.
        try t.expectEqual(c.low, c.high);
    }

    // An unchanged first memo settles the other 99,999 by checking alone.
    c.parity = true;
    try c.input.set(9);
    try t.expectEqual(1 + len - 1, try c.last().get());
    c.resetCounters();
    try c.input.set(11);
    try t.expectEqual(1 + len - 1, try c.last().get());
    try t.expectEqual(1, c.runs);

    // A failure at the bottom unwinds every frame, and the next edit recovers.
    c.parity = false;
    c.fail_at = 1;
    try c.input.set(20);
    try t.expectError(error.Transient, c.last().get());
    try expectSettled(&rt, memos);
    c.fail_at = null;
    c.resetCounters();
    try c.input.set(30);
    try t.expectEqual(30 + len - 1, try c.last().get());
    try t.expectEqual(len, c.runs);
    // The memo that failed runs without a check and pulls its input itself.
    try t.expectEqual(2, c.deepest);
    try t.expect(!counting.has_induced_failure);
    counting.fail_index = std.math.maxInt(usize);
    try expectSettled(&rt, memos);
}

test "diamond readers see one consistent edit and run once each" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const Diamond = struct {
        source: g.RwSignal(i32),
        left: g.Memo(i32) = undefined,
        right: g.Memo(i32) = undefined,
        right_far: g.Memo(i32) = undefined,
        runs: [4]usize = @splat(0),

        fn double(d: *@This()) !i32 {
            d.runs[0] += 1;
            return 2 * try d.source.get();
        }
        fn negate(d: *@This()) !i32 {
            d.runs[1] += 1;
            return -try d.source.get();
        }
        fn far(d: *@This()) !i32 {
            d.runs[2] += 1;
            return d.right.get();
        }
        fn join(d: *@This()) !i32 {
            d.runs[3] += 1;
            const source = try d.source.get();
            const left = try d.left.get();
            const right = try d.right_far.get();
            try t.expectEqual(2 * source, left);
            try t.expectEqual(-source, right);
            return left + right;
        }
    };
    var d = Diamond{ .source = try .new(root, 1) };
    d.left = try .new(root, &d, Diamond.double);
    d.right = try .new(root, &d, Diamond.negate);
    d.right_far = try .new(root, &d, Diamond.far);
    const join = try g.Memo(i32).new(root, &d, Diamond.join);
    try t.expectEqual(1, try join.get());
    for (2..5) |i| {
        try d.source.set(@intCast(i));
        try t.expectEqual(@as(i32, @intCast(i)), try join.get());
        try t.expectEqual(@as([4]usize, @splat(i)), d.runs);
    }
    try expectSettled(&rt, [_]g.Memo(i32){ d.left, d.right, d.right_far, join });
}

test "switching a branch neither computes nor keeps the abandoned one" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const If = struct {
        divisor: g.RwSignal(i32),
        safe: g.Memo(bool) = undefined,
        quotient: g.Memo(i32) = undefined,
        quotient_runs: usize = 0,
        runs: usize = 0,

        fn isSafe(c: *@This()) !bool {
            return try c.divisor.get() != 0;
        }
        fn divide(c: *@This()) !i32 {
            c.quotient_runs += 1;
            return std.math.divExact(i32, 12, try c.divisor.get());
        }
        fn choose(c: *@This()) !i32 {
            c.runs += 1;
            return if (try c.safe.get()) c.quotient.get() else -1;
        }
    };
    var c = If{ .divisor = try .new(root, 3) };
    c.safe = try .new(root, &c, If.isSafe);
    c.quotient = try .new(root, &c, If.divide);
    const choice = try g.Memo(i32).new(root, &c, If.choose);
    try t.expectEqual(4, try choice.get());
    // The condition settles first and ends the check, so the division that
    // the old run depended on is never attempted with a zero divisor.
    try c.divisor.set(0);
    try t.expectEqual(-1, try choice.get());
    try t.expectEqual(1, c.quotient_runs);
    const node = choice.ref.get().?.get();
    try t.expectEqual(1, node.sources.count());
    try t.expectEqual(0, c.quotient.ref.get().?.get().subscribers.count());
    try c.divisor.set(4);
    try t.expectEqual(3, try choice.get());
    try t.expectEqual(2, node.sources.count());
    // An equal condition falls through to the changed branch.
    try c.divisor.set(6);
    try t.expectEqual(2, try choice.get());
    try t.expectEqual(4, c.runs);
    try expectSettled(&rt, [_]g.Memo(i32){ c.quotient, choice });
}

test "self and indirect cycles fail cleanly on first and established pulls" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const Cycle = struct {
        // Which memo the first one reads: none, itself, or the far end.
        mode: g.RwSignal(enum { open, self, loop }),
        memos: [3]g.Memo(i32) = undefined,

        fn first(c: *@This()) anyerror!i32 {
            return switch (try c.mode.get()) {
                .open => 1,
                .self => c.memos[0].get(),
                .loop => c.memos[2].get(),
            };
        }
        fn second(c: *@This()) anyerror!i32 {
            return 1 + try c.memos[0].get();
        }
        fn third(c: *@This()) anyerror!i32 {
            return 1 + try c.memos[1].get();
        }
    };
    var c = Cycle{ .mode = try .new(root, .loop) };
    c.memos = .{
        try .new(root, &c, Cycle.first),
        try .new(root, &c, Cycle.second),
        try .new(root, &c, Cycle.third),
    };
    // Never established: every level is a running computation.
    for (c.memos) |memo| try t.expectError(error.ReactiveCycle, memo.get());
    try expectSettled(&rt, c.memos);
    for (0..2) |_| {
        try c.mode.set(.open);
        try t.expectEqual(3, try c.memos[2].get());
        // Established: the first memo computes above two suspended frames
        // and closes the loop onto the outermost one.
        try c.mode.set(.loop);
        try t.expectError(error.ReactiveCycle, c.memos[2].get());
        try expectSettled(&rt, c.memos);
        try c.mode.set(.open);
        try t.expectEqual(3, try c.memos[2].get());
        try c.mode.set(.self);
        try t.expectError(error.ReactiveCycle, c.memos[2].get());
        try t.expectError(error.ReactiveCycle, c.memos[0].get());
        try expectSettled(&rt, c.memos);
    }
}

test "a failed pull keeps every prior dependency and drops the staged ones" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const C = struct {
        a: g.RwSignal(i32),
        b: g.RwSignal(i32),
        extra: g.RwSignal(i32),
        memos: [3]g.Memo(i32) = undefined,

        fn bottom(c: *@This()) anyerror!i32 {
            const a = try c.a.get();
            if (a < 0) {
                try c.extra.track();
                return error.Negative;
            }
            return a + try c.b.get();
        }
        fn middle(c: *@This()) anyerror!i32 {
            return c.memos[0].get();
        }
        fn top(c: *@This()) anyerror!i32 {
            return c.memos[1].get();
        }
    };
    var c = C{ .a = try .new(root, 1), .b = try .new(root, 10), .extra = try .new(root, 0) };
    c.memos = .{
        try .new(root, &c, C.bottom),
        try .new(root, &c, C.middle),
        try .new(root, &c, C.top),
    };
    const top = c.memos[2];
    try t.expectEqual(11, try top.get());
    try c.a.set(-1);
    // The failure is not cached. Each pull retries until an input changes.
    for (0..2) |_| {
        try t.expectError(error.Negative, top.get());
        try expectSettled(&rt, c.memos);
        for (c.memos, [_]usize{ 2, 1, 1 }) |memo, count| {
            try t.expectEqual(count, memo.ref.get().?.get().sources.count());
        }
        try t.expectEqual(0, c.extra.ref.get().?.get().subscribers.count());
    }
    // The failed run never reached b, but its earlier subscription survives.
    const bottom = c.memos[0].ref.get().?.get();
    const push_id = bottom.last_push;
    try c.b.set(20);
    try t.expect(bottom.last_push != push_id);
    try c.a.set(2);
    try t.expectEqual(22, try top.get());
}

test "memos disposed during a pull survive until their frames close" {
    for ([_]bool{ false, true }) |change| {
        var rt = g.Runtime.init(t.allocator);
        defer rt.deinit();
        const root = try g.Owner.new(&rt);
        defer root.deinit();
        const C = struct {
            input: g.RwSignal(i32),
            victims: g.Owner,
            change: bool,
            memos: [4]g.Memo(i32) = undefined,

            fn first(c: *@This()) anyerror!i32 {
                const value = try c.input.get();
                if (value == 0) return 0;
                // Both memos waiting on this one lose their last owner here.
                c.victims.deinit();
                return if (c.change) value else 0;
            }
            fn second(c: *@This()) anyerror!i32 {
                return c.memos[0].get();
            }
            fn third(c: *@This()) anyerror!i32 {
                return c.memos[1].get();
            }
            fn fourth(c: *@This()) anyerror!i32 {
                return c.memos[2].get();
            }
        };
        var c = C{ .input = try .new(root, 0), .victims = try root.child(), .change = change };
        c.memos = .{
            try .new(root, &c, C.first),
            try .new(c.victims, &c, C.second),
            try .new(c.victims, &c, C.third),
            try .new(root, &c, C.fourth),
        };
        const top = c.memos[3];
        try t.expectEqual(0, try top.get());
        const nodes = rt.stats.nodes;
        try c.input.set(1);
        // A closed memo cannot run again. One whose inputs turn out equal
        // never needs to, so its reader keeps a value that is still right.
        if (change) {
            try t.expectError(error.Disposed, top.get());
        } else {
            try t.expectEqual(0, try top.get());
        }
        try t.expectEqual(nodes - 2, rt.stats.nodes);
        try t.expect(c.memos[1].isDisposed() and c.memos[2].isDisposed());
        try expectSettled(&rt, [_]g.Memo(i32){ c.memos[0], top });
    }
}

test "a computation may pull another chain and write while frames are suspended" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    var outer_memos: [64]g.Memo(u64) = undefined;
    var inner_memos: [64]g.Memo(u64) = undefined;
    var inner = Chain{ .input = try .new(root, 0), .memos = &inner_memos };
    try inner.establish(root);
    const Bridge = struct {
        rt: *g.Runtime,
        trigger: g.RwSignal(u64),
        inner: *Chain,

        // Ends the outer chain. Its write starts a push through the inner
        // chain while all the outer frames are suspended, then its read
        // starts a second pull.
        fn compute(b: *@This()) anyerror!u64 {
            const value = try b.trigger.get();
            const observer = b.rt.observer.?.block;
            const scope = b.rt.current_owner.?;
            try b.inner.input.set(value);
            const result = try b.inner.last().get();
            try t.expectEqual(1, b.rt.tracking_depth);
            try t.expectEqual(observer, b.rt.observer.?.block);
            try t.expectEqual(scope, b.rt.current_owner.?);
            return result;
        }
        fn next(previous: *g.Memo(u64)) anyerror!u64 {
            return previous.get();
        }
    };
    var bridge = Bridge{ .rt = &rt, .trigger = try .new(root, 0), .inner = &inner };
    outer_memos[0] = try .new(root, &bridge, Bridge.compute);
    try t.expectEqual(63, try outer_memos[0].get());
    for (outer_memos[1..], outer_memos[0..63]) |*memo, *previous| {
        memo.* = try .new(root, previous, Bridge.next);
        try t.expectEqual(63, try memo.get());
    }
    inner.resetCounters();
    for (1..4) |value| {
        try bridge.trigger.set(value);
        try t.expectEqual(value + 63, try outer_memos[63].get());
        try t.expectEqual(value * 64, inner.runs);
    }
    // A failure in the nested pull closes both sets of frames.
    inner.fail_at = 30;
    try bridge.trigger.set(9);
    try t.expectError(error.Transient, outer_memos[63].get());
    try expectSettled(&rt, outer_memos);
    try expectSettled(&rt, inner_memos);
    inner.fail_at = null;
    try bridge.trigger.set(10);
    try t.expectEqual(73, try outer_memos[63].get());
}

test "pulls nested past the mark limit keep wide shared sources distinct" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const depth = 40;
    const Nest = struct {
        const Self = @This();
        const Level = struct {
            nest: *Self,
            index: usize,

            fn compute(level: Level) anyerror!u64 {
                const n = level.nest;
                n.deepest = @max(n.deepest, n.rt.tracking_depth);
                // Every level reads the same inputs, half on each side of
                // the nested pull, and reads them all twice.
                var total: u64 = 0;
                for (n.inputs[0..8]) |s| total += try s.get();
                if (level.index > 0) total += try n.memos[level.index - 1].get();
                for (n.inputs) |s| total += try s.get();
                return total;
            }
        };
        rt: *g.Runtime,
        inputs: [16]g.RwSignal(u64) = undefined,
        memos: [depth]g.Memo(u64) = undefined,
        deepest: usize = 0,
    };
    var n = Nest{ .rt = &rt };
    for (&n.inputs) |*s| s.* = try .new(root, 1);
    for (&n.memos, 0..) |*memo, i| memo.* = try .new(root, Nest.Level{ .nest = &n, .index = i }, Nest.Level.compute);
    // Nothing is established, so this pull nests one computation per level.
    try t.expectEqual(24 * depth, try n.memos[depth - 1].get());
    try t.expectEqual(depth, n.deepest);
    n.deepest = 0;
    // Input 15 follows the nested memo in each source list, so the nested
    // memo settles first and no computation runs inside another.
    try n.inputs[15].set(2);
    try t.expectEqual(25 * depth, try n.memos[depth - 1].get());
    try t.expectEqual(1, n.deepest);
    try n.inputs[0].set(2);
    // Input 0 precedes the nested memo, so it ends each check before that
    // memo settles. Each run then pulls the next from inside itself.
    try t.expectEqual(27 * depth, try n.memos[depth - 1].get());
    try t.expectEqual(depth, n.deepest);
    for (n.memos, 0..) |memo, i| {
        try t.expectEqual(@as(usize, if (i == 0) 16 else 17), memo.ref.get().?.get().sources.count());
    }
    for (n.inputs) |s| {
        const node = s.ref.get().?.get();
        try t.expectEqual(0, node.source_marks);
        try t.expectEqual(depth, node.subscribers.count());
    }
    try expectSettled(&rt, n.memos);
}

test "a write to an input the check already passed reaches memos and effects" {
    const Kind = enum { memo, render, immediate };
    for ([_]Kind{ .memo, .render, .immediate }) |kind| for ([_]bool{ false, true }) |derived| {
        var rt = g.Runtime.init(t.allocator);
        defer rt.deinit();
        const root = try g.Owner.new(&rt);
        defer root.deinit();
        const C = struct {
            early: g.RwSignal(i32),
            trigger: g.RwSignal(i32),
            derived: bool,
            double: g.Memo(i32) = undefined,
            writer: g.Memo(i32) = undefined,
            reader: g.Memo(i32) = undefined,
            shown: i32 = -1,
            runs: usize = 0,

            fn twice(c: *@This()) anyerror!i32 {
                return 2 * try c.early.get();
            }
            // Its own value never changes, so only the write is visible.
            fn write(c: *@This()) anyerror!i32 {
                const value = try c.trigger.get();
                if (value > 0) try c.early.set(value);
                return 0;
            }
            fn read(c: *@This()) anyerror!i32 {
                c.runs += 1;
                const early = if (c.derived) try c.double.get() else try c.early.get();
                return early + try c.writer.get();
            }
            fn show(c: *@This()) anyerror!void {
                c.shown = try c.read();
            }
        };
        var c = C{ .early = try .new(root, 0), .trigger = try .new(root, 0), .derived = derived };
        c.double = try .new(root, &c, C.twice);
        c.writer = try .new(root, &c, C.write);
        c.reader = try .new(root, &c, C.read);
        // The reader is also checked through a memo waiting above it.
        const top = try g.Memo(i32).new(root, &c.reader, struct {
            fn next(reader: *g.Memo(i32)) anyerror!i32 {
                return reader.get();
            }
        }.next);
        switch (kind) {
            .memo => _ = try top.get(),
            .render => _ = try g.RenderEffect.new(root, &c, C.show),
            .immediate => _ = try g.ImmediateEffect.new(root, &c, C.show),
        }
        for (1..4) |i| {
            const value: i32 = @intCast(i);
            const expected = if (derived) 2 * value else value;
            try c.trigger.set(value);
            try rt.executor.runUntilIdle();
            // The first pull after the edit is already right.
            try t.expectEqual(expected, if (kind == .memo) try top.get() else c.shown);
            try t.expectEqual(i + 1, c.runs);
        }
        if (kind == .memo) try expectSettled(&rt, [_]g.Memo(i32){ c.writer, c.reader, top });
    };
}

// The writer is new to the branch. It runs inside the reader's computation,
// after the early read, but before the caller tracks the reader's return.
fn checkRunningReader(gate_first: bool, equal: bool) !void {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const C = struct {
        gate: g.RwSignal(bool),
        early: g.RwSignal(i32),
        gate_first: bool,
        equal: bool,
        derived: g.Memo(i32) = undefined,
        writer: g.Memo(i32) = undefined,
        reader: g.Memo(i32) = undefined,
        top: g.Memo(i32) = undefined,
        reader_runs: usize = 0,
        writer_runs: usize = 0,
        effect_runs: usize = 0,
        shown: i32 = -1,

        fn derive(c: *@This()) !i32 {
            return @mod(try c.early.get(), 7);
        }
        fn write(c: *@This()) !i32 {
            c.writer_runs += 1;
            try c.early.set(7);
            return 0;
        }
        fn read(c: *@This()) !i32 {
            c.reader_runs += 1;
            const enabled = try c.gate.get();
            const value = if (c.equal) try c.derived.get() else try c.early.get();
            return if (enabled) value + try c.writer.get() else value;
        }
        fn pull(c: *@This()) !i32 {
            if (c.gate_first) _ = try c.gate.get();
            return c.reader.get();
        }
        fn show(c: *@This()) !void {
            c.effect_runs += 1;
            c.shown = try c.top.get();
        }
    };
    var c = C{
        .gate = try .new(root, false),
        .early = try .new(root, 0),
        .gate_first = gate_first,
        .equal = equal,
    };
    c.derived = try .new(root, &c, C.derive);
    c.writer = try .new(root, &c, C.write);
    c.reader = try .new(root, &c, C.read);
    c.top = try .new(root, &c, C.pull);
    _ = try g.RenderEffect.new(root, &c, C.show);
    try t.expectEqual(0, c.shown);
    try t.expectEqual(0, c.writer_runs);
    try c.gate.set(true);
    try rt.executor.runUntilIdle();
    const after_idle = try c.top.get();
    const direct = try c.reader.get();
    const after_direct = try c.top.get();
    const expected: i32 = if (equal) 0 else 7;
    try t.expectEqual(expected, direct);
    try t.expectEqual(expected, after_direct);
    try t.expectEqual(expected, after_idle);
    try t.expectEqual(expected, c.shown);
    try t.expectEqual(1, c.writer_runs);
    try t.expectEqual(@as(usize, if (equal) 2 else 3), c.reader_runs);
    try t.expectEqual(@as(usize, if (equal) 1 else 2), c.effect_runs);
    try expectSettled(&rt, [_]g.Memo(i32){ c.derived, c.writer, c.reader, c.top });
}

test "a running reader invalidated by a new branch settles before its caller finishes checking" {
    try checkRunningReader(false, false);
}

test "a running reader settles when its caller reads the gate first" {
    try checkRunningReader(true, false);
}

test "a running reader keeps the equality cutoff through a newly pulled writer" {
    try checkRunningReader(false, true);
    try checkRunningReader(true, true);
}

test "a branch that drops a cascade gets fresh retries for its newly selected writers" {
    const C = struct {
        const Link = struct {
            from: g.RwSignal(usize),
            to: g.RwSignal(usize),

            fn forward(link: Link) !usize {
                if (try link.from.get() != 0) try link.to.set(1);
                return 0;
            }
        };
        const Writer = struct {
            signal: g.RwSignal(usize),
            value: usize,

            fn write(w: Writer) !usize {
                try w.signal.set(w.value);
                return 0;
            }
        };
        signals: [4]g.RwSignal(usize) = undefined,
        links: [3]g.Memo(usize) = undefined,
        early: g.RwSignal(usize),
        writers: [5]g.Memo(usize) = undefined,
        reader: g.Memo(usize) = undefined,
        count: usize,

        fn read(c: *@This()) !usize {
            if (try c.signals[0].get() == 0) {
                // The last link writes backwards through the earlier links,
                // taking several check passes before the branch switches.
                for (c.links) |link| _ = try link.get();
                return 0;
            }
            const value = try c.early.get();
            if (value < c.count) _ = try c.writers[value].get();
            return value;
        }
        fn pull(c: *@This()) !usize {
            return c.reader.get();
        }
    };
    for ([_]usize{ 1, 5 }) |count| {
        var rt = g.Runtime.init(t.allocator);
        defer rt.deinit();
        const root = try g.Owner.new(&rt);
        defer root.deinit();
        var c = C{ .early = try .new(root, 0), .count = count };
        for (&c.signals) |*s| s.* = try .new(root, 0);
        for (&c.links, 0..) |*link, i|
            link.* = try .new(root, C.Link{ .from = c.signals[i + 1], .to = c.signals[i] }, C.Link.forward);
        for (c.writers[0..count], 0..) |*writer, i|
            writer.* = try .new(root, C.Writer{ .signal = c.early, .value = i + 1 }, C.Writer.write);
        c.reader = try .new(root, &c, C.read);
        const top = try g.Memo(usize).new(root, &c, C.pull);
        try t.expectEqual(0, try top.get());
        try c.signals[3].set(1);
        try t.expectEqual(count, try top.get());
        try rt.executor.runUntilIdle();
        try t.expectEqual(count, try top.get());
        try t.expectEqual(count, try c.reader.get());
        try t.expectEqual(count, try top.get());
        try expectSettled(&rt, [_]g.Memo(usize){ c.reader, top });
    }
}

test "catching a nested writer failure keeps retries independent of unrelated nodes" {
    const C = struct {
        early: g.RwSignal(i32),
        writer: g.Memo(i32) = undefined,
        runs: usize = 0,

        fn write(c: *@This()) !i32 {
            try c.early.set(7);
            return error.Transient;
        }
        fn read(c: *@This()) !i32 {
            c.runs += 1;
            const value = try c.early.get();
            return value + (c.writer.get() catch |err| switch (err) {
                error.Transient => 0,
                else => return err,
            });
        }
    };
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    var c = C{ .early = try .new(root, 0) };
    c.writer = try .new(root, &c, C.write);
    const reader = try g.Memo(i32).new(root, &c, C.read);
    for ([_]usize{ 0, 1000 }) |extra| {
        for (0..extra) |_| _ = try g.RwSignal(i32).new(root, 0);
        c.runs = 0;
        try t.expectEqual(7, try reader.get());
        try t.expectEqual(2, c.runs);
        try expectSettled(&rt, [_]g.Memo(i32){ c.writer, reader });
    }
}

test "a nested writer that keeps both itself and its running reader due cannot trap a pull" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const C = struct {
        early: g.RwSignal(i32),
        writer: g.Memo(i32) = undefined,
        writes: usize = 0,
        feedback: bool = true,

        fn write(c: *@This()) !i32 {
            const value = try c.early.get();
            if (c.feedback) {
                c.writes += 1;
                // Both inputs are pushed, allowing at most two retries.
                try t.expect(c.writes <= 3);
                try c.early.set(value + 1);
            }
            return 0;
        }
        fn read(c: *@This()) !i32 {
            const value = try c.early.get();
            return value + try c.writer.get();
        }
    };
    var c = C{ .early = try .new(root, 0) };
    c.writer = try .new(root, &c, C.write);
    const reader = try g.Memo(i32).new(root, &c, C.read);
    _ = try reader.get();
    try t.expectEqual(3, c.writes);
    try expectSettled(&rt, [_]g.Memo(i32){ c.writer, reader });
    c.feedback = false;
    try t.expectEqual(3, try reader.get());
    try expectSettled(&rt, [_]g.Memo(i32){ c.writer, reader });
}

test "writes during a check that leave settled inputs alone cause no extra runs" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const C = struct {
        early: g.RwSignal(i32),
        trigger: g.RwSignal(i32),
        own: g.RwSignal(i32),
        writer: g.Memo(i32) = undefined,
        reader: g.Memo(i32) = undefined,
        writer_runs: usize = 0,
        reader_runs: usize = 0,

        // Reads what it writes, so every run leaves it due for another.
        fn write(c: *@This()) anyerror!i32 {
            c.writer_runs += 1;
            _ = try c.trigger.get();
            try c.own.set(1 + try c.own.get());
            return 0;
        }
        fn read(c: *@This()) anyerror!i32 {
            c.reader_runs += 1;
            return try c.early.get() + try c.writer.get();
        }
    };
    var c = C{ .early = try .new(root, 5), .trigger = try .new(root, 0), .own = try .new(root, 0) };
    c.writer = try .new(root, &c, C.write);
    c.reader = try .new(root, &c, C.read);
    try t.expectEqual(5, try c.reader.get());
    for (1..4) |i| {
        try c.trigger.set(@intCast(i));
        try t.expectEqual(5, try c.reader.get());
        try t.expectEqual(5, try c.reader.get());
        try t.expectEqual(i + 1, c.writer_runs);
        try t.expectEqual(1, c.reader_runs);
    }
    try expectSettled(&rt, [_]g.Memo(i32){ c.writer, c.reader });
}

test "an input written after its check still cuts off when it settles equal" {
    const len = 10_000;
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const memos = try t.allocator.alloc(g.Memo(u64), len);
    defer t.allocator.free(memos);
    // The writer reaches the reader's first input through a deep chain
    // whose lowest memo keeps only the parity of what was written.
    var chain = Chain{ .input = try .new(root, 0), .memos = memos, .parity = true };
    try chain.establish(root);
    const C = struct {
        rt: *g.Runtime,
        chain: *Chain,
        trigger: g.RwSignal(u64),
        writer: g.Memo(u64) = undefined,
        reader: g.Memo(u64) = undefined,
        runs: [2]usize = @splat(0),
        cleanups: usize = 0,

        fn write(c: *@This()) anyerror!u64 {
            const value = try c.trigger.get();
            if (value > 0) try c.chain.input.set(value);
            return 0;
        }
        fn read(c: *@This()) anyerror!u64 {
            c.runs[0] += 1;
            return try c.chain.last().get() + try c.writer.get();
        }
        fn show(c: *@This()) anyerror!void {
            c.runs[1] += 1;
            try g.Owner.current(c.rt).?.onCleanup(c, cleaned);
            _ = try c.chain.last().get();
            _ = try c.writer.get();
        }
        fn cleaned(c: *@This()) void {
            c.cleanups += 1;
        }
    };
    var c = C{ .rt = &rt, .chain = &chain, .trigger = try .new(root, 0) };
    c.writer = try .new(root, &c, C.write);
    c.reader = try .new(root, &c, C.read);
    try t.expectEqual(len - 1, try c.reader.get());
    const effect = try g.RenderEffect.new(root, &c, C.show);
    // Whichever pulls first runs the writer, so give each a turn.
    for ([_]u64{ 2, 4, 6, 8 }, 0..) |value, i| {
        chain.resetCounters();
        try c.trigger.set(value);
        if (i % 2 == 0) try rt.executor.runUntilIdle();
        try t.expectEqual(len - 1, try c.reader.get());
        try rt.executor.runUntilIdle();
        try t.expectEqual([2]usize{ 1, 1 }, c.runs);
        try t.expectEqual(0, c.cleanups);
        try t.expectEqual(1, chain.runs);
    }
    // A real change goes through once, settling the chain without nesting.
    chain.resetCounters();
    try c.trigger.set(3);
    try rt.executor.runUntilIdle();
    try t.expectEqual(len, try c.reader.get());
    try t.expectEqual([2]usize{ 2, 2 }, c.runs);
    try t.expectEqual(1, c.cleanups);
    try t.expectEqual(len, chain.runs);
    try t.expectEqual(1, chain.deepest);
    try expectSettled(&rt, memos);
    effect.deinit();
}

test "inputs that keep writing to each other cannot trap a check" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const Peer = struct {
        own: g.RwSignal(u64),
        other: g.RwSignal(u64),
        memo: g.Memo(u64) = undefined,
        runs: usize = 0,

        // Constant, and always leaves the other peer due for another run.
        fn compute(p: *@This()) anyerror!u64 {
            p.runs += 1;
            try p.other.set(1 + try p.own.get());
            return 0;
        }
        fn read(peers: *[2]@This()) anyerror!u64 {
            return try peers[0].memo.get() + try peers[1].memo.get();
        }
    };
    const a = try g.RwSignal(u64).new(root, 0);
    const b = try g.RwSignal(u64).new(root, 0);
    var peers = [2]Peer{ .{ .own = a, .other = b }, .{ .own = b, .other = a } };
    for (&peers) |*p| p.memo = try .new(root, p, Peer.compute);
    const reader = try g.Memo(u64).new(root, &peers, Peer.read);
    try t.expectEqual(0, try reader.get());
    for (0..3) |_| {
        for (&peers) |*p| p.runs = 0;
        try a.set(0);
        try t.expectEqual(0, try reader.get());
        // Two pushed inputs allow three passes. Then the reader runs.
        for (peers) |p| try t.expectEqual(4, p.runs);
        try expectSettled(&rt, [_]g.Memo(u64){ peers[0].memo, peers[1].memo, reader });
    }
}

test "a finite cascade of writes between inputs settles before any reader runs" {
    // Each cell writes to the one before it, against the order of the reads,
    // so every pass of the reader's check settles just one more input.
    const Cascade = struct {
        const Self = @This();
        const Cell = struct {
            cascade: *Self,
            index: usize,

            fn compute(cell: Cell) anyerror!u64 {
                const c = cell.cascade;
                c.cell_runs[cell.index] += 1;
                const value = try c.signals[cell.index].get();
                if (cell.index == 0) return value % 2;
                if (value > 0) try c.signals[cell.index - 1].set(value);
                return 0;
            }
        };
        rt: *g.Runtime,
        len: usize,
        signals: [16]g.RwSignal(u64) = undefined,
        memos: [16]g.Memo(u64) = undefined,
        cell_runs: [16]usize = @splat(0),
        memo_runs: usize = 0,
        effect_runs: usize = 0,
        cleanups: usize = 0,
        shown: u64 = 0,

        fn sum(c: *Self) anyerror!u64 {
            var total: u64 = 0;
            for (c.memos[0..c.len]) |memo| total += try memo.get();
            return total;
        }
        fn derive(c: *Self) anyerror!u64 {
            c.memo_runs += 1;
            return c.sum();
        }
        fn show(c: *Self) anyerror!void {
            c.effect_runs += 1;
            try g.Owner.current(c.rt).?.onCleanup(c, cleaned);
            c.shown = try c.sum();
        }
        fn cleaned(c: *Self) void {
            c.cleanups += 1;
        }
    };
    for ([_]usize{ 2, 3, 4, 16 }) |len| for ([_]bool{ false, true }) |effect_first| {
        var rt = g.Runtime.init(t.allocator);
        defer rt.deinit();
        const root = try g.Owner.new(&rt);
        defer root.deinit();
        var c = Cascade{ .rt = &rt, .len = len };
        for (c.signals[0..len], c.memos[0..len], 0..) |*signal, *memo, i| {
            signal.* = try .new(root, 0);
            memo.* = try .new(root, Cascade.Cell{ .cascade = &c, .index = i }, Cascade.Cell.compute);
        }
        const reader = try g.Memo(u64).new(root, &c, Cascade.derive);
        try t.expectEqual(0, try reader.get());
        _ = try g.RenderEffect.new(root, &c, Cascade.show);
        // Two equal outcomes, then a real change.
        for ([_]u64{ 2, 4, 5 }) |value| {
            c.cell_runs = @splat(0);
            try c.signals[len - 1].set(value);
            if (effect_first) try rt.executor.runUntilIdle();
            try t.expectEqual(value % 2, try reader.get());
            try rt.executor.runUntilIdle();
            const changes: usize = @intCast(value % 2);
            try t.expectEqual(value % 2, c.shown);
            try t.expectEqual(1 + changes, c.memo_runs);
            try t.expectEqual(1 + changes, c.effect_runs);
            try t.expectEqual(changes, c.cleanups);
            for (c.cell_runs[0..len]) |runs| try t.expectEqual(1, runs);
        }
        try expectSettled(&rt, c.memos[0..len]);
        try expectSettled(&rt, [_]g.Memo(u64){reader});
    };
}

test "a check sees an input that changed without a new push" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const C = struct {
        signals: [3]g.RwSignal(i32) = undefined,
        memos: [3]g.Memo(i32) = undefined,

        // Its own write leaves it due, holding a value from before the write.
        fn first(c: *@This()) anyerror!i32 {
            const value = try c.signals[0].get();
            if (value == 1) try c.signals[0].set(2);
            return if (value == 2) 2 else 0;
        }
        // Brings the first memo up to date without writing anything.
        fn second(c: *@This()) anyerror!i32 {
            if (try c.signals[1].get() > 0) _ = try c.memos[0].getUntracked();
            return 0;
        }
        fn third(c: *@This()) anyerror!i32 {
            if (try c.signals[2].get() > 0) try c.signals[1].set(1);
            return 0;
        }
        fn sum(c: *@This()) anyerror!i32 {
            var total: i32 = 0;
            for (c.memos) |memo| total += try memo.get();
            return total;
        }
    };
    var c = C{};
    for (&c.signals) |*signal| signal.* = try .new(root, 0);
    c.memos = .{
        try .new(root, &c, C.first),
        try .new(root, &c, C.second),
        try .new(root, &c, C.third),
    };
    const reader = try g.Memo(i32).new(root, &c, C.sum);
    try t.expectEqual(0, try reader.get());
    try c.signals[0].set(1);
    try c.signals[2].set(1);
    try t.expectEqual(2, try reader.get());
    try expectSettled(&rt, c.memos);
    try expectSettled(&rt, [_]g.Memo(i32){reader});
}

test "an input that expires during a cascade still counts toward its passes" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const C = struct {
        signals: [3]g.RwSignal(i32) = undefined,
        memos: [3]g.Memo(i32) = undefined,
        runs: usize = 0,

        fn first(c: *@This()) anyerror!i32 {
            return @rem(try c.signals[0].get(), 2);
        }
        fn second(c: *@This()) anyerror!i32 {
            const value = try c.signals[1].get();
            if (value > 0) {
                try c.signals[0].set(value);
                // Only the reader's frame keeps this memo alive now.
                c.memos[1].deinit();
            }
            return 0;
        }
        fn third(c: *@This()) anyerror!i32 {
            const value = try c.signals[2].get();
            if (value > 0) try c.signals[1].set(value);
            return 0;
        }
        fn sum(c: *@This()) anyerror!i32 {
            c.runs += 1;
            var total: i32 = 0;
            for (c.memos) |memo| total += try memo.get();
            return total;
        }
    };
    var c = C{};
    for (&c.signals) |*signal| signal.* = try .new(root, 0);
    c.memos = .{
        try .new(root, &c, C.first),
        try .new(root, &c, C.second),
        try .new(root, &c, C.third),
    };
    const reader = try g.Memo(i32).new(root, &c, C.sum);
    try t.expectEqual(0, try reader.get());
    const nodes = rt.stats.nodes;
    try c.signals[2].set(2);
    // Every remaining input is equal. A run would report the closed memo.
    try t.expectEqual(0, try reader.get());
    try t.expectEqual(1, c.runs);
    try t.expect(c.memos[1].isDisposed());
    try t.expectEqual(nodes - 1, rt.stats.nodes);
    try expectSettled(&rt, [_]g.Memo(i32){ c.memos[0], c.memos[2], reader });
    // The surviving inputs still reach the reader.
    try c.signals[0].set(3);
    try t.expectError(error.Disposed, reader.get());
    try t.expectEqual(2, c.runs);
}

test "edge lists start at two, double, and stay allocation free on repeat edits" {
    const Sum = struct {
        inputs: []const g.RwSignal(u64),
        fn compute(c: *@This()) !u64 {
            var sum: u64 = 0;
            for (c.inputs) |input| sum += try input.get();
            return sum;
        }
    };
    for ([_][2]usize{ .{ 1, 2 }, .{ 2, 2 }, .{ 3, 4 }, .{ 5, 8 }, .{ 9, 16 }, .{ 40, 64 } }) |case| {
        const width, const capacity = case;
        var failing = t.FailingAllocator.init(t.allocator, .{});
        var rt = g.Runtime.init(failing.allocator());
        defer rt.deinit();
        const root = try g.Owner.new(&rt);
        defer root.deinit();
        var inputs: [40]g.RwSignal(u64) = undefined;
        for (inputs[0..width]) |*input| input.* = try .new(root, 1);
        var c = Sum{ .inputs = inputs[0..width] };
        var memos: [40]g.Memo(u64) = undefined;
        for (memos[0..width]) |*memo| {
            memo.* = try .new(root, &c, Sum.compute);
            try t.expectEqual(width, try memo.get());
            const node = memo.ref.get().?.get();
            try t.expectEqual(capacity, node.sources.reads.capacity);
            // The staged list is already as large before any second run.
            try t.expectEqual(capacity, node.next.reads.capacity);
        }
        const subscribers = &inputs[0].ref.get().?.get().subscribers;
        try t.expectEqual(width, subscribers.count());
        try t.expectEqual(capacity, subscribers.edges.capacity);

        failing.fail_index = failing.alloc_index;
        failing.resize_fail_index = failing.resize_index;
        for (2..6) |value| {
            try inputs[width - 1].set(value);
            for (memos[0..width]) |memo| try t.expectEqual(width - 1 + value, try memo.get());
        }
        try t.expect(!failing.has_induced_failure);
    }
}
