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
