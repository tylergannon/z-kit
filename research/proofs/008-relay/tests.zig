const std = @import("std");
const t = std.testing;
const App = @import("app").App;
const frame = @import("frame");
const list = @import("list");
const actions = @import("actions.zig");
const values = @import("values");

fn step(app: *App, retained: *frame.Frame, action: ?u8) !frame.Frame {
    try retained.apply(try app.commit(action));
    return retained.*;
}

fn bit(n: usize) u32 {
    return @as(u32, 1) << @intCast(n);
}
const cursor = bit(frame.cursor_cell);
const pin = bit(frame.pin_cell);

test "two equal rows swap, replace their dependencies, and issue no status patch" {
    const app = try App.create(t.allocator, .values);
    defer app.destroy();
    var app_frame: frame.Frame = .{};
    const before = try step(app, &app_frame, null);
    try t.expectEqual(bit(frame.cells) - 1, before.evaluated);
    const moved = try step(app, &app_frame, 'u');
    try t.expectEqual(@as(u32, 15) | cursor, moved.evaluated);
    try t.expectEqual(0, moved.patched);
    try t.expectEqual(1, moved.cursor().?.ticket);
    try t.expectEqual(2, moved.pin().?.ticket);
    const flip = try step(app, &app_frame, 'f');
    try t.expectEqual(bit(0) | pin, flip.evaluated);
    try t.expectEqual(flip.evaluated, flip.patched);
    try t.expectEqualStrings("Open", flip.cursor_label);
    try t.expectEqualStrings("Done", flip.pin_label);
    const score = try step(app, &app_frame, '+');
    try t.expectEqual(bit(3), score.evaluated);
    try t.expectEqual(score.evaluated, score.patched);
    try t.expectEqualStrings("1", score.cursor().?.points);
    const relocate = try step(app, &app_frame, 'a');
    try t.expectEqual(bit(8) | bit(9), relocate.evaluated);
    try t.expectEqual(3, app.model.relocations);
    // Old published frames still contain all of their original values.
    try t.expectEqual(2, before.cursor().?.ticket);
    try t.expectEqualStrings("Open", before.pin_label);
    try t.expectEqualStrings("0", moved.cursor().?.points);
}

test "guarded callbacks reject both forms of reuse, repinning and reset" {
    const app = try App.create(t.allocator, .values);
    defer app.destroy();
    var app_frame: frame.Frame = .{};
    _ = try step(app, &app_frame, null);
    const held = app.capture().?;
    _ = try step(app, &app_frame, 'b');
    _ = try step(app, &app_frame, 'x');
    const added = try step(app, &app_frame, 'a');
    const replacement = app.model.idAt(3).?;
    try t.expectEqual(held.id.slot, replacement.slot);
    try t.expect(held.id.gen != replacement.gen);
    try t.expectEqualStrings("missing", added.pin_label);
    const stale = try step(app, &app_frame, 'v');
    try t.expectEqualStrings("Stale toggle rejected", stale.message);
    try t.expectEqual(0, stale.evaluated);
    try t.expect(!stale.rows[3].done);

    _ = try step(app, &app_frame, 'r');
    try t.expect(!try app.deliver(held));
    const live = app.capture().?;
    _ = try step(app, &app_frame, '1');
    _ = try step(app, &app_frame, 'p');
    _ = try step(app, &app_frame, '2');
    _ = try step(app, &app_frame, 'p');
    try t.expect(!try app.deliver(live));
    _ = try step(app, &app_frame, 'b');
    const ok = try step(app, &app_frame, 'v');
    try t.expectEqualStrings("Done", ok.pin_label);
    try t.expectEqual(bit(2) | cursor | pin, ok.patched);
}

test "closing revokes queued work and removes the binding even under churn" {
    const app = try App.create(t.allocator, .values);
    defer app.destroy();
    var app_frame: frame.Frame = .{};
    const initial = try step(app, &app_frame, null);
    const cap = app.model.views.capacity;
    const queued = app.capture().?;
    const off = try step(app, &app_frame, 'i');
    try t.expectEqual(initial.attached - 1, off.attached);
    try t.expectEqual(0, off.pin_reads);
    const ignored = try step(app, &app_frame, 'f');
    try t.expectEqual(0, ignored.evaluated);
    const edit = try step(app, &app_frame, 't');
    try t.expectEqual(bit(2) | cursor, edit.evaluated);
    const on = try step(app, &app_frame, 'i');
    try t.expectEqual(pin, on.evaluated);
    try t.expectEqual(2, on.pin_reads);
    try t.expectEqualStrings("Done", on.pin_label);
    try t.expect(!try app.deliver(queued));
    for (0..10_000) |_| _ = try step(app, &app_frame, 'i');
    try t.expectEqual(cap, app.model.views.capacity);
    try t.expectEqual(frame.cells, app.model.views.items.len);
}

test "checked generated edits match both domain functions exhaustively" {
    for (0..256) |n| for ([_]bool{ true, false }) |done| {
        const task: list.Task = .{ .done = done, .points = @intCast(n) };
        inline for (.{ "increment", "toggle" }) |name| {
            var expected = task;
            @field(actions, name)(&expected);
            try t.expectEqual(expected, try @field(values, name)(task));
        }
    };
}

test "incremental and full evaluation agree on every field and every action" {
    const selective = try App.create(t.allocator, .values);
    defer selective.destroy();
    var selective_frame: frame.Frame = .{};
    const full = try App.create(t.allocator, .always);
    defer full.destroy();
    var full_frame: frame.Frame = .{};
    _ = try step(selective, &selective_frame, null);
    _ = try step(full, &full_frame, null);
    var random = std.Random.DefaultPrng.init(0x828);
    const keys = "12345678ijkudpt+faxrbvxt";
    for (0..10_000) |i| {
        const action = keys[random.random().uintLessThan(usize, keys.len)];
        const a = try step(selective, &selective_frame, action);
        var b = try step(full, &full_frame, action);
        try t.expectEqual(i + 2, a.number);
        try t.expectEqual(bit(b.attached) - 1, b.evaluated);
        // These two diagnostic fields alone are policy-specific.
        b.evaluated = a.evaluated;
        b.pin_reads = a.pin_reads;
        try t.expectEqualDeep(a, b);
    }
}

fn withFailures(gpa: std.mem.Allocator) !void {
    const app = try App.create(gpa, .values);
    defer app.destroy();
    var app_frame: frame.Frame = .{};
    _ = try step(app, &app_frame, null);
    for ("u+fibtiabxavipr") |key| _ = try step(app, &app_frame, key);
}

test "all session allocations can fail without leaking a sink or view" {
    try t.checkAllAllocationFailures(t.allocator, withFailures, .{});
}

test "only patches cross the boundary and a consumer detects lost updates" {
    const app = try App.create(t.allocator, .values);
    defer app.destroy();
    var current: frame.Frame = .{};
    const first = try app.commit(null);
    const swap = try app.commit('u');
    try t.expectError(error.OutOfSequence, current.apply(swap));
    try current.apply(first);
    try t.expectError(error.OutOfSequence, current.apply(first));
    try t.expect(swap.order != null and swap.pin_ticket == null and swap.pos == null);
    for (swap.text) |change| try t.expect(change == null);
    try current.apply(swap);
    try t.expectEqual(1, current.cursor().?.ticket);
    const score = try app.commit('+');
    try t.expect(score.order == null and score.pin_visible == null);
    for (score.text, 0..) |change, i| try t.expect((change != null) == (i == 3));
    try current.apply(score);
    try t.expectEqualStrings("1", current.cursor().?.points);
}

test "point text comes from the row and deleting the first of eight invalidates all positions" {
    const app = try App.create(t.allocator, .values);
    defer app.destroy();
    var current: frame.Frame = .{};
    _ = try step(app, &current, null);
    const scored = try step(app, &current, '+');
    try t.expectEqual(bit(3), scored.evaluated);
    try t.expectEqualStrings("1", scored.pin().?.points);
    for ("aaaa1") |key| _ = try step(app, &current, key);
    const deleted = try step(app, &current, 'x');
    try t.expectEqual(pin - 1, deleted.evaluated);
    try t.expectEqualStrings("1", deleted.pin().?.points);
}
