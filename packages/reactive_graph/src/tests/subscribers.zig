//! Checks subscriber lifetime across handle release or failed registration.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;
const expectIdle = @import("../testing/subscribers.zig").expectIdle;
const Counter = @import("../testing/counter.zig").Counter;
const Pool = @import("../arc.zig").Pool;
const Node = @import("../graph.zig").Node;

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
    try compactInterleavedExpiry(&allocator);
    try t.expectEqual(allocator.allocations, allocator.deallocations);
    try t.expectEqual(allocator.allocated_bytes, allocator.freed_bytes);
}

fn compactInterleavedExpiry(allocator: *t.FailingAllocator) !void {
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
    // Each expired node keeps its slot until the cursor drops its edge.
    const before = rt.nodes.usage();
    try t.expectEqual(triggers.len, before.slots);
    const deallocations = allocator.deallocations;
    const allocations = allocator.alloc_index;
    const resizes = allocator.resize_index;

    for (0..2) |_| {
        var cursor = set.cursor();
        for (triggers) |trigger| if (trigger) |live| try expectNext(&cursor, live);
        try t.expect(cursor.next() == null);
        try t.expectEqual(triggers.len / 2, set.count());
    }
    // Exactly the expired slots retire. Live neighbours keep every slab.
    const after = rt.nodes.usage();
    try t.expectEqual(triggers.len / 2, after.slots);
    try t.expectEqual(before.slabs, after.slabs);
    try t.expectEqual(deallocations, allocator.deallocations);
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
    var allocator = t.FailingAllocator.init(t.allocator, .{ .fail_index = 4, .resize_fail_index = 0 });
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

test "50,000 subscribers leave in reverse without a search and keep registration order" {
    const len = 50_000;
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var set: g.SubscriberSet = .{};
    defer set.deinit(t.allocator);
    const triggers = try t.allocator.alloc(?g.ArcTrigger, len);
    defer t.allocator.free(triggers);
    @memset(triggers, null);
    defer for (triggers) |trigger| if (trigger) |live| live.deinit();
    try registerTriggers(&rt, &set, triggers);

    try removeReversed(&set, triggers, 30_000);
    try expectOrder(&set, &.{triggers[0..30_000]});
    // The walk closed the gap. Reopen it at the tail, then register after it.
    try removeReversed(&set, triggers[0..30_000], 20_000);
    try t.expectEqual(20_000, set.gap_start);
    try t.expectEqual(10_000, set.gap_len);
    for (triggers[40_000..]) |trigger| {
        try set.reserve(t.allocator);
        set.append(trigger.?.ref);
    }
    // First the newer edges behind the gap leave, then the older ones.
    try removeReversed(&set, triggers[40_000..], 5_000);
    try t.expectEqual(25_000, set.count());

    // An expired head moves the gap to the front and a cursor stops there.
    expire(&triggers[0]);
    {
        var cursor = set.cursor();
        try expectNext(&cursor, triggers[1].?);
        try t.expectEqual(24_999, set.count());
    }
    try removeReversed(&set, triggers[40_000..45_000], 1);
    try expectOrder(&set, &.{ triggers[1..20_000], triggers[40_000..40_001] });
    try removeReversed(&set, triggers[40_000..40_001], 0);
    try removeReversed(&set, triggers[1..20_000], 10_000);

    // Leaving in registration order needs no search once the gap is in front.
    set.remove(triggers[1].?.ref.get());
    for (triggers[2..10_001]) |trigger| {
        const node = trigger.?.ref.get();
        try t.expectEqual(0, set.guess(node));
        set.remove(node);
    }
    try t.expectEqual(0, set.count());
    set.remove(triggers[1].?.ref.get());
    var cursor = set.cursor();
    try t.expect(cursor.next() == null);
    try t.expectEqual(0, set.gap_len);
}

/// Removes registrations from the end until `keep` of this run remain.
fn removeReversed(set: *g.SubscriberSet, triggers: []const ?g.ArcTrigger, keep: usize) !void {
    var index = triggers.len;
    while (index > keep) {
        index -= 1;
        const node = triggers[index].?.ref.get();
        const before = set.count();
        // The run being removed is always last, so the guess must find it.
        try t.expectEqual(before - 1, set.guess(node));
        set.remove(node);
        try t.expectEqual(before - 1, set.count());
        try t.expectEqual(before - 1, set.gap_start);
        try t.expectEqual(set.edges.items.len, set.gap_start + set.gap_len);
    }
}

fn expectOrder(set: *g.SubscriberSet, live_runs: []const []const ?g.ArcTrigger) !void {
    var cursor = set.cursor();
    for (live_runs) |run| for (run) |trigger| try expectNext(&cursor, trigger.?);
    try t.expect(cursor.next() == null);
}

test "node slabs keep addresses stable, reuse slots and return high-water memory" {
    var counting = t.FailingAllocator.init(t.allocator, .{});
    var rt = g.Runtime.init(counting.allocator());
    defer rt.deinit();
    const per_slab = Pool.slab_capacity;
    var triggers: [5 * per_slab]?g.ArcTrigger = @splat(null);
    defer for (triggers) |trigger| if (trigger) |live| live.deinit();
    var random = std.Random.DefaultPrng.init(7);

    for (0..4) |_| {
        for (&triggers) |*slot| slot.* = try g.ArcTrigger.new(&rt);
        try t.expectEqualDeep(Pool.Usage{ .slots = triggers.len, .slabs = 5 }, rt.nodes.usage());
        var nodes: [triggers.len]*const anyopaque = undefined;
        for (&nodes, triggers) |*node, trigger| node.* = trigger.?.ref.get();

        // Replacing scattered nodes reuses exactly the slots they left.
        random.random().shuffle(?g.ArcTrigger, &triggers);
        const half = triggers[0 .. triggers.len / 2];
        for (half) |*slot| expire(slot);
        try t.expectEqual(triggers.len - half.len, rt.nodes.usage().slots);
        for (half) |*slot| slot.* = try g.ArcTrigger.new(&rt);
        try t.expectEqualDeep(Pool.Usage{ .slots = triggers.len, .slabs = 5 }, rt.nodes.usage());
        var reused: [triggers.len]*const anyopaque = undefined;
        for (&reused, triggers) |*node, trigger| node.* = trigger.?.ref.get();
        std.mem.sort(*const anyopaque, &nodes, {}, byAddress);
        std.mem.sort(*const anyopaque, &reused, {}, byAddress);
        try t.expectEqualSlices(*const anyopaque, &nodes, &reused);

        // One empty slab stays. The other four return to the allocator.
        random.random().shuffle(?g.ArcTrigger, &triggers);
        for (&triggers) |*slot| expire(slot);
        try t.expectEqualDeep(Pool.Usage{ .slabs = 1 }, rt.nodes.usage());
        try t.expectEqual(counting.deallocations + 1, counting.allocations);
        try t.expect(counting.allocated_bytes - counting.freed_bytes <= Pool.slab_bytes);
    }

    // Crossing an empty boundary repeatedly touches the allocator for the
    // payload alone.
    const freed = counting.freed_bytes;
    for (0..100) |_| (try g.ArcTrigger.new(&rt)).deinit();
    try t.expect(counting.freed_bytes - freed < Pool.slab_bytes);
    try t.expectEqualDeep(Pool.Usage{ .slabs = 1 }, rt.nodes.usage());
}

fn byAddress(_: void, a: *const anyopaque, b: *const anyopaque) bool {
    return @intFromPtr(a) < @intFromPtr(b);
}

test "a slot is recycled only after its last weak handle" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const first = try g.ArcTrigger.new(&rt);
    const address = first.ref.get();
    const weak = first.ref.downgrade();
    const other = weak.clone();
    first.deinit();
    try t.expectEqual(0, rt.stats.nodes);
    try t.expectEqual(1, rt.nodes.usage().slots);
    {
        const second = try g.ArcTrigger.new(&rt);
        defer second.deinit();
        try t.expect(second.ref.get() != address);
        try t.expect(weak.upgrade() == null);
        weak.deinit();
        try t.expectEqual(2, rt.nodes.usage().slots);
        other.deinit();
        try t.expectEqual(1, rt.nodes.usage().slots);
        const third = try g.ArcTrigger.new(&rt);
        defer third.deinit();
        try t.expectEqual(address, third.ref.get());
    }
}

test "exported weak handles outlive the runtime and free detached slabs" {
    var counting = t.FailingAllocator.init(t.allocator, .{});
    const per_slab = Pool.slab_capacity;
    // Fill one slab and start a second, so both list kinds are detached.
    var weak: [per_slab + 2]g.Weak(Node) = undefined;
    {
        var rt = g.Runtime.init(counting.allocator());
        defer rt.deinit();
        for (&weak) |*handle| {
            const trigger = try g.ArcTrigger.new(&rt);
            defer trigger.deinit();
            handle.* = trigger.ref.downgrade();
        }
        try t.expectEqual(0, rt.stats.nodes);
        try t.expectEqualDeep(Pool.Usage{ .slots = weak.len, .slabs = 2 }, rt.nodes.usage());
    }
    try t.expectEqual(counting.deallocations + 2, counting.allocations);
    for (weak[0 .. per_slab - 1]) |handle| {
        try t.expect(handle.upgrade() == null);
        handle.deinit();
    }
    try t.expectEqual(counting.deallocations + 2, counting.allocations);
    const last = weak[per_slab - 1].clone();
    weak[per_slab - 1].deinit();
    try t.expect(last.upgrade() == null);
    try t.expectEqual(counting.deallocations + 2, counting.allocations);
    last.deinit();
    try t.expectEqual(counting.deallocations + 1, counting.allocations);
    for (weak[per_slab..]) |handle| handle.deinit();
    try t.expectEqual(counting.allocations, counting.deallocations);
    try t.expectEqual(counting.allocated_bytes, counting.freed_bytes);
}

test "observers made from an allocator stay outside the pool and free themselves" {
    const Probe = struct {
        fn destroy(_: *Node) void {}
        fn drop(n: *Node) void {
            const drops: *usize = @ptrCast(@alignCast(n.payload));
            drops.* += 1;
        }
    };
    var counting = t.FailingAllocator.init(t.allocator, .{});
    const a = counting.allocator();
    var drops: usize = 0;
    var weak: [2]g.Weak(Node) = undefined;
    {
        var rt = g.Runtime.init(t.allocator);
        defer rt.deinit();
        const value: Node = .{ .rt = &rt, .payload = &drops, .destroy = Probe.destroy };
        const plain = try g.Observer.new(a, value);
        const dropped = try g.Observer.newWithDrop(a, value, Probe.drop);
        try t.expectEqualDeep(Pool.Usage{}, rt.nodes.usage());
        try t.expectEqual(2, counting.allocations);
        for (&weak, [_]g.Observer{ plain, dropped }) |*handle, observer| {
            handle.* = observer.downgrade();
            const again = handle.upgrade().?;
            observer.deinit();
            try t.expectEqual(0, drops);
            again.deinit();
        }
        try t.expectEqual(1, drops);
    }
    // As with pooled nodes, the last weak handle may outlive the runtime.
    for (weak, 0..) |handle, freed| {
        try t.expect(handle.upgrade() == null);
        try t.expectEqual(freed, counting.deallocations);
        handle.deinit();
    }
    try t.expectEqual(1, drops);
    try t.expectEqual(counting.allocated_bytes, counting.freed_bytes);

    counting.fail_index = counting.alloc_index;
    try t.expectError(error.OutOfMemory, g.Observer.new(a, undefined));
}

test "a failed node allocation leaves the pool and the allocator balanced" {
    // With no slab at all, then with every slot of the only slab taken.
    for ([_]usize{ 0, Pool.slab_capacity }) |established| {
        var failing = t.FailingAllocator.init(t.allocator, .{});
        {
            var rt = g.Runtime.init(failing.allocator());
            defer rt.deinit();
            var signals: [Pool.slab_capacity]?g.ArcRwSignal(u64) = @splat(null);
            defer for (signals) |signal| if (signal) |live| live.deinit();
            for (signals[0..established]) |*slot| slot.* = try g.ArcRwSignal(u64).new(&rt, 0);

            const usage = rt.nodes.usage();
            const held = failing.allocated_bytes - failing.freed_bytes;
            var offset: usize = 0;
            while (true) : (offset += 1) {
                failing.fail_index = failing.alloc_index + offset;
                const result = g.ArcRwSignal(u64).new(&rt, 0);
                failing.fail_index = std.math.maxInt(usize);
                if (result) |signal| {
                    try t.expectEqual(usage.slabs + 1, rt.nodes.usage().slabs);
                    signal.deinit();
                    break;
                } else |err| try t.expectEqual(error.OutOfMemory, err);
                try t.expectEqual(established, rt.stats.nodes);
                try t.expectEqualDeep(usage, rt.nodes.usage());
                try t.expectEqual(held, failing.allocated_bytes - failing.freed_bytes);
            }
            // The slab is refused as well as at least one payload.
            try t.expect(offset >= 2);
        }
        try t.expectEqual(failing.allocated_bytes, failing.freed_bytes);
    }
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
