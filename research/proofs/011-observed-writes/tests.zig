const std = @import("std");
const t = std.testing;
const d = @import("domain");
const r = @import("runtime");
const ui = @import("generated");
const raw = @import("original");

test "child write wakes aggregate but spares sibling, parent replacement reaches children" {
    var s = try r.Store.init(t.allocator, 2);
    defer s.deinit();
    const badge = try s.mount(ui.badge, 0);
    defer s.unmount(badge);
    const alert = try s.mount(ui.alert, 0);
    defer s.unmount(alert);
    const summary = try s.mount(ui.summary, 0);
    defer s.unmount(summary);
    try s.flush();
    s.stats = .{};
    ui.toggle(&s, 0);
    try s.flush();
    try t.expectEqual(1, badge.runs);
    try t.expectEqual(2, alert.runs);
    try t.expectEqual(2, summary.runs);
    try t.expectEqual(1, summary.value.?);
    try t.expectEqual(2, s.stats.edges);
    ui.select(&s, 1);
    ui.complete(&s, 1);
    ui.useFlags(&s, 0);
    try s.flush();
    try t.expectEqual(2, badge.value.?);
    try t.expectEqual(0, alert.value.?);
    try t.expectEqual(2, summary.value.?);
    s.stats = .{};
    ui.toggle(&s, 0);
    try s.flush();
    try t.expectEqual(1, s.stats.calls);
    try t.expectEqual(0, s.stats.patches);
    try t.expectEqual(4, summary.runs);
    try t.expectEqual(3, alert.runs);
}

test "an address expression freezes its index once, while changing selection rewires equal values" {
    var s = try r.Store.init(t.allocator, 2);
    defer s.deinit();
    const v = try s.mount(ui.inspector, 0);
    defer s.unmount(v);
    try s.flush();
    ui.advance(&s, 1);
    try s.flush();
    try t.expect(s.data.tasks[0].flags.done and !s.data.tasks[1].flags.done);
    try t.expectEqual(2, v.runs);
    try t.expectEqual(1, v.changes);
    ui.assign(&s, 0);
    try s.flush();
    try t.expectEqual(2, v.runs);
    ui.assign(&s, 1);
    try s.flush();
    try t.expectEqual(7, v.value.?);
    ui.fold(&s, 0);
    try s.flush();
    try t.expectEqual(0, v.value.?);
    ui.release(&s, 1);
    ui.select(&s, 0);
    try s.flush();
    try t.expectEqual(4, v.runs);
    ui.fold(&s, 0);
    try s.flush();
    try t.expectEqual(7, v.value.?);
}

test "cancel a queued view, batch two edits, grow the list and edit a new slot" {
    var s = try r.Store.init(t.allocator, 1);
    defer s.deinit();
    const alive = try s.mount(ui.alert, 0);
    defer s.unmount(alive);
    const gone = try s.mount(ui.alert, 0);
    errdefer if (s.living == 2) s.unmount(gone);
    try s.flush();
    ui.toggle(&s, 0);
    ui.toggle(&s, 0);
    s.unmount(gone);
    const old = @intFromPtr(s.data.tasks.ptr);
    try s.grow(100);
    try t.expect(old != @intFromPtr(s.data.tasks.ptr));
    try s.flush();
    try t.expectEqual(2, alive.runs);
    try t.expectEqual(1, alive.changes);
    ui.toggle(&s, 0);
    try s.flush();
    try t.expectEqual(1, alive.value.?);
    ui.swap(&s, 99);
    try s.flush();
    try t.expectEqual(0, alive.value.?);
    try t.expect(s.data.tasks[99].flags.urgent);
}

// Compile the identical module twice. Raw Zig is the control for both the
// mutation and what a complete re-evaluation of every binding should show.
test "4096 batches of direct, aliased and aggregate writes agree with ordinary Zig" {
    const n = 12;
    var tasks: [n]d.Task = @splat(.{});
    var model = d.Model{ .tasks = &tasks };
    var s = try r.Store.init(t.allocator, n);
    defer s.deinit();
    const view_names = .{ "badge", "alert", "summary", "points", "inspector" };
    const actions = .{ "toggle", "complete", "assign", "release", "select", "fold", "advance", "useFlags", "swap", "replace" };
    var cells: std.ArrayList(*r.Cell) = .empty;
    defer {
        for (cells.items) |c| s.unmount(c);
        cells.deinit(t.allocator);
    }
    try cells.ensureTotalCapacity(t.allocator, n * view_names.len);
    inline for (view_names) |name| {
        for (0..n) |i| cells.appendAssumeCapacity(try s.mount(@field(ui, name), i));
    }
    try s.flush();
    var prng = std.Random.DefaultPrng.init(0x1deafbad);
    const random = prng.random();
    for (0..4096) |_| {
        for (0..1 + @as(usize, random.int(u2))) |_| {
            const i = random.uintLessThan(usize, n);
            const index = random.uintLessThan(usize, actions.len);
            inline for (actions, 0..) |name, j| {
                if (index == j) {
                    @field(raw, name)(&model, i);
                    @field(ui, name)(&s, i);
                }
            }
            try t.expectEqual(model.selected, s.data.selected);
            try t.expectEqual(model.open, s.data.open);
            for (tasks, s.data.tasks) |left, right| try t.expect(std.meta.eql(left, right));
        }
        try s.flush();
        inline for (view_names, 0..) |name, j| {
            for (0..n) |i| try t.expectEqual(@field(raw, name)(&model, i), cells.items[j * n + i].value.?);
        }
    }
}

fn failAt(index: usize) !bool {
    var f = t.FailingAllocator.init(t.allocator, .{});
    var s = try r.Store.init(f.allocator(), 2);
    defer s.deinit();
    ui.fold(&s, 0);
    const c = try s.mount(ui.inspector, 0);
    defer s.unmount(c);
    try s.flush();
    ui.fold(&s, 0);
    f.fail_index = f.alloc_index + index;
    s.flush() catch |err| {
        try t.expectEqual(error.OutOfMemory, err);
        try t.expect(c.queued);
        try t.expectEqual(0, c.value.?);
        f.fail_index = std.math.maxInt(usize);
        ui.select(&s, 1);
        try s.flush();
    };
    try t.expectEqual(42, c.value.?);
    ui.assign(&s, s.data.selected);
    try s.flush();
    try t.expectEqual(7, c.value.?);
    return f.has_induced_failure;
}
test "an allocation failure during a branch switch leaves the cell queued for retry" {
    var i: usize = 0;
    while (try failAt(i)) i += 1;
    try t.expect(i >= 2);
}

test "counterexample: a raw writer outside the component bypasses the graph" {
    var s = try r.Store.init(t.allocator, 1);
    defer s.deinit();
    const v = try s.mount(ui.badge, 0);
    defer s.unmount(v);
    try s.flush();
    // This capability is deliberately unavailable to the component grammar.
    // The trusted host can still violate the ownership assumption.
    raw.complete(&s.data, 0);
    try s.flush();
    try t.expectEqual(2, raw.badge(&s.data, 0));
    try t.expectEqual(0, v.value.?);
    ui.complete(&s, 0); // setting done=true again is itself a no-op
    try s.flush();
    try t.expectEqual(0, v.value.?);
}

test "cross-slot swaps queue once per observer and do not leak across stores" {
    var a = try r.Store.init(t.allocator, 2);
    defer a.deinit();
    var b = try r.Store.init(t.allocator, 2);
    defer b.deinit();
    const left = try a.mount(ui.alert, 0);
    defer a.unmount(left);
    const right = try a.mount(ui.alert, 1);
    defer a.unmount(right);
    const other = try b.mount(ui.alert, 1);
    defer b.unmount(other);
    try a.flush();
    try b.flush();
    ui.toggle(&a, 1);
    ui.swap(&a, 1);
    try a.flush();
    try b.flush();
    try t.expectEqual(1, left.value.?);
    try t.expectEqual(0, right.value.?);
    try t.expectEqual(2, right.runs);
    try t.expectEqual(1, other.runs);
}
