//! Checks subscriber lifetime across handle release or failed registration.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;
const Counter = @import("../testing/counter.zig").Counter;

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
