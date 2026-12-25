//! Checks subscriber lifetime across handle release or failed registration.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;
const expectIdle = @import("../testing/subscribers.zig").expectIdle;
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
        try expectIdle(signal.ref.get().?.*, 1);
        try signal.set(7);
        try rt.executor.runUntilIdle();
        try t.expectEqual(7, existing.value);
        try t.expectEqual(0, other.runs);
    }
    try t.expect(offset > 0);
}

test "subscriber cursor retains live handles in order across removal and expired edges" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var set: g.SubscriberSet = .{};
    defer set.deinit(t.allocator);
    const first = try g.ArcTrigger.new(&rt);
    defer first.deinit();
    const last = try g.ArcTrigger.new(&rt);
    defer last.deinit();
    {
        const expired = try g.ArcTrigger.new(&rt);
        defer expired.deinit();
        const removed = try g.ArcTrigger.new(&rt);
        defer removed.deinit();
        for ([_]g.ArcTrigger{ first, expired, removed, last }) |trigger| {
            try set.reserve(t.allocator);
            set.append(trigger.ref);
        }
        set.remove(removed.ref.get());
        try t.expectEqual(3, set.count());
    }
    try t.expectEqual(2, rt.stats.nodes);
    var cursor = set.cursor();
    for ([_]g.ArcTrigger{ first, last }) |trigger| {
        const handle = cursor.next() orelse return error.MissingSubscriber;
        defer handle.deinit();
        try t.expect(handle.get() == trigger.ref.get());
    }
    try t.expect(cursor.next() == null);
    try t.expectEqual(2, set.count());
}
