//! Checks the lifetime of keyed subscriptions as selection changes.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;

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

const KeySelector = g.Selector(u32);
const Choice = g.RwSignal(u32);

fn readChoice(choice: Choice) !u32 {
    return choice.get();
}

test "selector bounds trigger nodes while scrolling across 50,000 keys" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const choice = try Choice.new(owner, 0);
    const start = try Choice.new(owner, 0);
    const selector = try KeySelector.new(owner, choice, readChoice);
    const baseline = rt.stats.nodes;
    const key_count = 50_000;
    const rows_per_view = 50;

    for (0..key_count) |key| try t.expectEqual(key == 0, try selector.selected(@intCast(key)));
    try t.expectEqual(baseline, rt.stats.nodes);

    const Row = struct {
        start: Choice,
        selector: KeySelector,
        offset: u32,
        selected: bool = false,

        fn draw(row: *@This()) !void {
            row.selected = try row.selector.selected(try row.start.get() + row.offset);
        }
    };
    const viewport = try owner.child();
    var rows: [rows_per_view]Row = undefined;
    for (&rows, 0..) |*row, i| {
        row.* = .{ .start = start, .selector = selector, .offset = @intCast(i) };
        _ = try g.RenderEffect.new(viewport, row, Row.draw);
    }
    try t.expect(rows[0].selected);
    for (1..key_count / rows_per_view) |page| {
        const first: u32 = @intCast(page * rows_per_view);
        try choice.set(first);
        try start.set(first);
        try rt.executor.runUntilIdle();
        try t.expect(rows[0].selected);
        try t.expect(rt.stats.nodes <= baseline + 4 * rows_per_view);
    }

    viewport.deinit();
    selector.prune();
    try rt.executor.runUntilIdle();
    try t.expectEqual(baseline, rt.stats.nodes);
    try t.expect(try selector.selected(key_count - rows_per_view));
}

test "selector publishes only old and next among 50,000 registered keys" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const choice = try Choice.new(owner, 0);
    const selector = try KeySelector.new(owner, choice, readChoice);
    const baseline = rt.stats.nodes;
    const key_count = 50_000;
    const Row = struct {
        selector: KeySelector,
        key: u32,
        runs: usize = 0,
        selected: bool = false,

        fn draw(row: *@This()) !void {
            row.selected = try row.selector.selected(row.key);
            row.runs += 1;
        }

        fn drawOthers(s: KeySelector) !void {
            for (2..key_count) |key| try t.expect(!try s.selected(@intCast(key)));
        }
    };
    var old = Row{ .selector = selector, .key = 0 };
    var next = Row{ .selector = selector, .key = 1 };
    const viewport = try owner.child();
    _ = try g.RenderEffect.new(viewport, &old, Row.draw);
    _ = try g.RenderEffect.new(viewport, &next, Row.draw);
    _ = try g.RenderEffect.new(viewport, selector, Row.drawOthers);
    try t.expectEqual(baseline + key_count + 3, rt.stats.nodes);

    try choice.set(1);
    const before = rt.push_id;
    try t.expectEqual(1, rt.executor.pending);
    try rt.executor.runFor(1);
    try t.expectEqual(before + 2, rt.push_id);
    try t.expectEqual(2, rt.executor.pending);
    try rt.executor.runUntilIdle();
    try t.expectEqual(2, old.runs);
    try t.expectEqual(2, next.runs);
    try t.expect(!old.selected and next.selected);

    viewport.deinit();
    // The untracked probe retires just its key. The update retires both its
    // old and next registrations without publishing any wakes through them.
    try t.expect(!try selector.selected(2));
    try t.expectEqual(baseline + key_count - 1, rt.stats.nodes);
    try choice.set(0);
    const before_idle_update = rt.push_id;
    try rt.executor.runUntilIdle();
    try t.expectEqual(before_idle_update, rt.push_id);
    try t.expectEqual(baseline + key_count - 3, rt.stats.nodes);
    selector.prune();
    try t.expectEqual(baseline, rt.stats.nodes);
}

test "selector preserves staged reads, batched wakes and errors across pruning" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const choice = try Choice.new(owner, 0);
    const Source = struct {
        fn read(signal: Choice) !u32 {
            const value = try signal.get();
            if (value == 2) return error.ChoiceUnavailable;
            return value;
        }
    };
    try choice.set(2);
    try t.expectError(error.ChoiceUnavailable, KeySelector.new(owner, choice, Source.read));
    try rt.executor.runUntilIdle();
    try t.expectEqual(1, rt.stats.nodes);
    try choice.set(0);
    const selector = try KeySelector.new(owner, choice, Source.read);

    const Row = struct {
        selector: KeySelector,
        runs: usize = 0,
        fail: bool = false,
        selected: bool = false,

        fn draw(row: *@This()) !void {
            const old = try row.selector.selected(0);
            const next = try row.selector.selected(1);
            row.selector.prune();
            try t.expect(old != next);
            row.runs += 1;
            row.selected = next;
            if (row.fail) return error.DrawFailed;
        }
    };
    var first = Row{ .selector = selector };
    var second = first;
    _ = try g.ImmediateEffect.new(owner, &first, Row.draw);
    _ = try g.ImmediateEffect.new(owner, &second, Row.draw);
    try t.expectEqual(1, first.runs);
    try t.expect(!first.selected);

    try choice.set(2);
    try t.expectError(error.ChoiceUnavailable, rt.executor.runUntilIdle());
    try t.expect(try selector.selected(0));
    try t.expectEqual(1, first.runs);

    first.fail = true;
    try choice.set(1);
    try t.expectError(error.DrawFailed, rt.executor.runUntilIdle());
    try t.expectEqual(2, first.runs);
    try t.expectEqual(2, second.runs);
    try t.expect(first.selected and second.selected);

    first.fail = false;
    try choice.set(0);
    try rt.executor.runUntilIdle();
    try t.expectEqual(3, first.runs);
    try t.expectEqual(3, second.runs);
    try t.expect(!first.selected and !second.selected);

    const before_remove = rt.stats.nodes;
    selector.remove(0);
    try t.expectEqual(before_remove - 1, rt.stats.nodes);
    selector.clear();
    try t.expectEqual(before_remove - 2, rt.stats.nodes);
    try choice.set(1);
    try rt.executor.runUntilIdle();
    try t.expect(try selector.selected(1));
    try t.expectEqual(3, first.runs);
    try t.expectEqual(3, second.runs);
    selector.deinit();
    try t.expectError(error.Disposed, selector.selected(1));
    selector.prune();
}
