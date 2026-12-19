const std = @import("std");
const t = std.testing;
const r = @import("runtime");
const ui = @import("generated");
const original = @import("original");
const d = @import("domain");

test "membership and row payload have different observers" {
    var s = try r.Store.init(t.allocator, 2);
    defer s.deinit();
    ui.insert(&s, 0);
    ui.insert(&s, 1);
    const naive = try s.mount(ui.rowOnly, 0);
    defer s.unmount(naive);
    const inspector = try s.mount(ui.inspector, 0);
    defer s.unmount(inspector);
    const row = try s.mount(ui.member, 0);
    defer s.unmount(row);
    try s.flush();
    try t.expectEqual(1, inspector.value.?);

    ui.remove(&s, 0);
    try s.flush();
    try t.expectEqual(0, row.value.?);
    try t.expectEqual(1, naive.value.?);
    try t.expectEqual(1, naive.runs);
    try t.expectEqual(0, inspector.value.?);
    ui.rename(&s, 0);
    try s.flush();
    try t.expectEqual(2, naive.value.?);
    try t.expectEqual(2, inspector.runs);
    ui.insert(&s, 0);
    try s.flush();
    try t.expectEqual(2, inspector.value.?);
    try t.expectEqual(3, inspector.runs);
}

test "one membership dependency per selected ID, even when absent" {
    var s = try r.Store.init(t.allocator, 10000);
    defer s.deinit();
    const panel = try s.mount(ui.inspector, 0);
    defer s.unmount(panel);
    try s.flush();
    ui.select(&s, 9999);
    try s.flush();
    try t.expectEqual(2, panel.runs);
    try t.expectEqual(1, panel.changes);
    s.stats = .{};
    for (0..9999) |id| ui.insert(&s, id);
    try s.flush();
    try t.expectEqual(0, s.stats.edges);
    try t.expectEqual(0, s.stats.calls);
    ui.insert(&s, 9999);
    try s.flush();
    try t.expectEqual(1, s.stats.edges);
    try t.expectEqual(1, s.stats.calls);
    try t.expectEqual(1, panel.value.?);
}

test "selection round-trip and remove-restore look identical at publication" {
    var left = try r.Store.init(t.allocator, 2);
    defer left.deinit();
    var right = try r.Store.init(t.allocator, 2);
    defer right.deinit();
    ui.insert(&left, 0);
    ui.insert(&right, 0);
    const a = try left.mount(ui.inspector, 0);
    defer left.unmount(a);
    const b = try right.mount(ui.inspector, 0);
    defer right.unmount(b);
    try left.flush();
    try right.flush();
    ui.remove(&left, 0);
    ui.insert(&left, 0);
    ui.select(&right, 1);
    ui.select(&right, 0);
    try left.flush();
    try right.flush();
    try t.expectEqual(2, a.runs);
    try t.expectEqual(1, a.changes);
    try t.expectEqual(1, a.value.?);
    try t.expectEqual(a.value, b.value);
    try t.expectEqual(a.runs, b.runs);
    try t.expectEqual(a.changes, b.changes);
    try t.expectEqual(left.data.selected, right.data.selected);
    try t.expectEqualSlices(d.Task, left.data.tasks, right.data.tasks);
}

test "selection, absence, restoration and coalescing agree with fresh evaluation" {
    const n = 48;
    var raw: [n]d.Task = @splat(.{});
    var m = d.Model{ .tasks = &raw };
    var s = try r.Store.init(t.allocator, n);
    defer s.deinit();
    const panel = try s.mount(ui.inspector, 0);
    defer s.unmount(panel);
    try s.flush();
    var prng = std.Random.DefaultPrng.init(0x4c6570746f73);
    const rand = prng.random();
    const actions = .{ "remove", "insert", "rename", "select", "edit", "editPrevious", "compareSnapshot" };
    for (0..4096) |_| {
        for (0..1 + @as(usize, rand.int(u2))) |_| {
            const id = rand.uintLessThan(usize, n);
            const index = rand.uintLessThan(usize, actions.len);
            inline for (actions, 0..) |action, i| {
                if (i == index) {
                    @field(original, action)(&m, id);
                    @field(ui, action)(&s, id);
                }
            }
        }
        try s.flush();
        try t.expectEqualSlices(d.Task, &raw, s.data.tasks);
        try t.expectEqual(m.selected, s.data.selected);
        const expected = if (raw[m.selected].present) raw[m.selected].title else 0;
        try t.expectEqual(expected, panel.value.?);
    }
}

test "the same helper accepts an ordinary pointer or a compiled proxy, values stay snapshots" {
    var s = try r.Store.init(t.allocator, 2);
    defer s.deinit();
    var raw: [2]d.Task = @splat(.{});
    var m = d.Model{ .tasks = &raw };
    const panel = try s.mount(ui.inspector, 0);
    defer s.unmount(panel);
    const other = try s.mount(ui.member, 1);
    defer s.unmount(other);
    try s.flush();
    ui.edit(&s, 0);
    original.edit(&m, 0);
    try s.flush();
    try t.expectEqual(2, panel.value.?);
    try t.expectEqual(1, other.runs);
    try t.expectEqualSlices(d.Task, &raw, s.data.tasks);
    ui.compareSnapshot(&s, 0);
    original.compareSnapshot(&m, 0);
    try s.flush();
    // Before was 2, the live task is 3. Scoring a live alias would yield 4.
    try t.expectEqual(3, panel.value.?);
    try t.expectEqualSlices(d.Task, &raw, s.data.tasks);
    ui.editPrevious(&s, 1);
    original.editPrevious(&m, 1);
    try s.flush();
    try t.expectEqual(4, s.data.tasks[0].title);
    try t.expectEqual(1, s.data.tasks[1].title);
    try t.expectEqual(0, panel.value.?);
    try t.expectEqual(1, other.runs);
    try t.expectEqualSlices(d.Task, &raw, s.data.tasks);
}

test "read-only value helper specializes only an immediate row, skipping sibling changes" {
    var s = try r.Store.init(t.allocator, 1);
    defer s.deinit();
    const cell = try s.mount(ui.throughHelper, 0);
    defer s.unmount(cell);
    try s.flush();
    ui.insert(&s, 0);
    try s.flush();
    try t.expectEqual(1, cell.runs);
    ui.rename(&s, 0);
    try s.flush();
    try t.expectEqual(2, cell.runs);
    try t.expectEqual(original.throughHelper(&s.data, 0), cell.value.?);
}
