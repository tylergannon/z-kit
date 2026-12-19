const std = @import("std");
const t = std.testing;
const list = @import("list");
const ui = @import("ui");
const original = @import("edits.zig");
const generated = @import("edits");

fn transfer(from: *list.Task, to: *list.Task) void {
    original.debit(from);
    original.credit(to);
}

test "two independent generated replacements are not a semantics-preserving transfer" {
    var neither_order: usize = 0;
    var different_change: usize = 0;
    for (0..256) |i| {
        const start = list.Task{ .points = @intCast(i) };
        var shared = start;
        transfer(&shared, &shared);
        const debit = try generated.debit(start);
        const credit = try generated.credit(start);
        // With both parameters pointing to one task, these are the only
        // two possible final values of independent last-writer-wins commits.
        if (shared.points != debit.points and shared.points != credit.points) neither_order += 1;
        if ((shared.points != start.points) != (credit.points != start.points)) different_change += 1;
        // A location-aware transform can thread the first write into the second.
        try t.expectEqual(shared, try generated.credit(debit));
        for (0..256) |j| {
            var a = start;
            const other = list.Task{ .points = @intCast(j) };
            var b = other;
            transfer(&a, &b);
            try t.expectEqual(a, debit);
            try t.expectEqual(b, try generated.credit(other));
        }
    }
    try t.expectEqual(254, neither_order);
    try t.expectEqual(254, different_change);
}

test "equal task values cannot decide whether two paths alias" {
    var m = list.Model.init(t.allocator);
    defer m.deinit();
    const item = list.Task{ .points = 5 };
    const a = try m.insert(0, item);
    const b = try m.insert(1, item);
    m.selectPos(0);
    m.selectId(a);
    for ([_]list.Id{ a, b }) |dest| {
        m.selectId(dest);
        const from = m.idAt(m.sel_pos).?;
        const to = m.sel_id.?;
        try t.expectEqual(m.get(from).?, m.get(to).?);
        var expected = [2]list.Task{ item, item };
        const same = std.meta.eql(from, to);
        transfer(&expected[0], &expected[if (same) 0 else 1]);
        try t.expectEqual(if (same) @as(u8, 5) else 4, expected[0].points);
        try t.expectEqual(if (same) @as(u8, 5) else 6, expected[1].points);
    }
}

test "undo and duplicate have the same data but need distinct pin semantics" {
    var m = list.Model.init(t.allocator);
    defer m.deinit();
    const old = try m.insert(0, .{ .points = 7 });
    m.selectId(old);
    var status: list.Sink = .{};
    _ = try m.mount(ui.pin, &status);
    try t.expectEqualStrings("Open", status.last);
    const saved = m.get(old).?;
    try m.remove(old);
    const restored = try m.insert(0, saved);
    try m.flush();
    try t.expectEqual(old.slot, restored.slot);
    try t.expect(old.gen != restored.gen);
    try t.expectEqual(saved, m.get(restored).?);
    try t.expectEqualStrings("missing", status.last);
    try t.expectError(error.Missing, ui.togglePin(&m));
    // This is the desired answer for a duplicate. Undo that restores
    // logical selection needs an identity mapping outside the saved value.
    m.selectId(restored);
    try ui.togglePin(&m);
    try m.flush();
    try t.expectEqualStrings("Done", status.last);
    try t.expect(m.get(old) == null);
}
