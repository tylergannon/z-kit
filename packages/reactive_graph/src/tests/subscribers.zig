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

test "subscriber cursor compacts interleaved expiry across 1024 registrations" {
    var allocator = t.FailingAllocator.init(t.allocator, .{});
    const a = allocator.allocator();
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    var set: g.SubscriberSet = .{};
    defer set.deinit(a);
    var triggers: [1024]?g.ArcTrigger = @splat(null);
    defer for (triggers) |trigger| if (trigger) |live| live.deinit();
    try registerTriggers(&rt, &set, &triggers);

    for (0..triggers.len / 2) |index| expire(&triggers[index * 2]);
    try t.expectEqual(triggers.len, set.count());
    try t.expectEqual(triggers.len / 2, rt.stats.nodes);
    const deallocations = allocator.deallocations;
    const allocations = allocator.alloc_index;
    const resizes = allocator.resize_index;

    for (0..2) |_| {
        var cursor = set.cursor();
        for (triggers) |trigger| if (trigger) |live| try expectNext(&cursor, live);
        try t.expect(cursor.next() == null);
        try t.expectEqual(triggers.len / 2, set.count());
    }
    try t.expectEqual(deallocations + triggers.len / 2, allocator.deallocations);
    try t.expectEqual(allocations, allocator.alloc_index);
    try t.expectEqual(resizes, allocator.resize_index);
}

test "subscriber cursors can stop early and restart across a partially pruned set" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var set: g.SubscriberSet = .{};
    defer set.deinit(t.allocator);
    var triggers: [8]?g.ArcTrigger = @splat(null);
    defer for (triggers) |trigger| if (trigger) |live| live.deinit();
    try registerTriggers(&rt, &set, &triggers);
    for ([_]usize{ 1, 4, 5, 7 }) |index| expire(&triggers[index]);

    {
        var cursor = set.cursor();
        try expectNext(&cursor, triggers[0].?);
        try expectNext(&cursor, triggers[2].?);
        try t.expectEqual(7, set.count());
    }

    // The next walk encounters a newly expired entry before the old gap.
    expire(&triggers[0]);
    {
        var cursor = set.cursor();
        try expectNext(&cursor, triggers[2].?);
        try t.expectEqual(6, set.count());
    }
    set.remove(triggers[3].?.ref.get());
    try t.expectEqual(5, set.count());

    var cursor = set.cursor();
    try expectNext(&cursor, triggers[2].?);
    try expectNext(&cursor, triggers[6].?);
    try t.expectEqual(3, set.count());
    try t.expect(cursor.next() == null);
    try t.expectEqual(2, set.count());

    var last_walk = set.cursor();
    try expectNext(&last_walk, triggers[2].?);
    expire(&triggers[6]);
    try t.expect(last_walk.next() == null);
    try t.expectEqual(1, set.count());
}

test "subscriber reserve OOM preserves edges and an abandoned cursor frees a slot" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const first = try g.ArcTrigger.new(&rt);
    defer first.deinit();
    const second = try g.ArcTrigger.new(&rt);
    defer second.deinit();
    const live = [_]g.ArcTrigger{ first, second };
    var expired: ?g.ArcTrigger = try g.ArcTrigger.new(&rt);
    defer if (expired) |trigger| trigger.deinit();
    var allocator = t.FailingAllocator.init(t.allocator, .{ .fail_index = 1, .resize_fail_index = 0 });
    const a = allocator.allocator();
    var set: g.SubscriberSet = .{};
    defer set.deinit(a);

    try set.reserve(a);
    set.append(expired.?.ref);
    var live_count: usize = 0;
    while (set.reserve(a)) |_| : (live_count += 1) {
        set.append(live[live_count % live.len].ref);
    } else |err| try t.expectEqual(error.OutOfMemory, err);
    try t.expect(live_count > 0);
    try t.expectEqual(live_count + 1, set.count());

    expire(&expired);
    {
        var cursor = set.cursor();
        try expectNext(&cursor, first);
    }
    try t.expectEqual(live_count, set.count());
    try set.reserve(a);
    set.append(live[live_count % live.len].ref);
    try t.expectError(error.OutOfMemory, set.reserve(a));
    try t.expectEqual(live_count + 1, set.count());

    var cursor = set.cursor();
    for (0..live_count + 1) |index| try expectNext(&cursor, live[index % live.len]);
    try t.expect(cursor.next() == null);
    set.remove(first.ref.get());
    try t.expectEqual(live_count, set.count());
}

fn registerTriggers(rt: *g.Runtime, set: *g.SubscriberSet, triggers: []?g.ArcTrigger) !void {
    for (triggers) |*slot| {
        const trigger = try g.ArcTrigger.new(rt);
        slot.* = trigger;
        try set.reserve(rt.allocator);
        set.append(trigger.ref);
    }
}

fn expire(slot: *?g.ArcTrigger) void {
    slot.*.?.deinit();
    slot.* = null;
}

fn expectNext(cursor: *g.SubscriberSet.Cursor, trigger: g.ArcTrigger) !void {
    const handle = cursor.next() orelse return error.MissingSubscriber;
    defer handle.deinit();
    try t.expectEqual(trigger.ref.get(), handle.get());
}
