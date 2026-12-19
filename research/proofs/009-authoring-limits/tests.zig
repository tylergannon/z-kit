const std = @import("std");
const t = std.testing;
const list = @import("list");
const plain = @import("plain");
const lowered = @import("lowered");

fn compare(m: *list.Model, bindings: []const list.Binding, sinks: []list.Sink) !void {
    for (bindings, sinks) |binding, *sink| {
        _ = try m.mount(binding, sink);
        try t.expectEqualStrings("no", sink.last);
    }
}

test "visiting all existing rows still misses an append" {
    var m = list.Model.init(t.allocator);
    defer m.deinit();
    m.policy = .values;
    const old: list.Task = .{ .points = 4 };
    const added: list.Task = .{ .points = 5 };
    _ = try m.insert(0, old);
    var s = [_]list.Sink{ .{}, .{} };
    try compare(&m, &.{ lowered.urgent(.untracked_length), lowered.urgent(.conservative) }, &s);
    _ = try m.insert(1, added);
    try m.flush();
    try t.expectEqualStrings("yes", plain.urgent(&.{ old, added }));
    try t.expectEqualStrings("no", s[0].last);
    try t.expectEqualStrings("yes", s[1].last);
    try t.expectEqual(1, m.evals(0));
    try t.expectEqual(2, m.evals(1));
}

test "a helper gets a safe snapshot and returns the right value but is never called again" {
    var m = list.Model.init(t.allocator);
    defer m.deinit();
    m.policy = .values;
    const id = try m.insert(0, .{ .points = 4 });
    var s = [_]list.Sink{ .{}, .{}, .{} };
    try compare(&m, &.{ lowered.urgent(.visible_fields_only), lowered.urgent(.conservative), lowered.expanded(.visible_fields_only) }, &s);
    try m.set(id, "points", 5);
    try m.flush();
    try t.expectEqualStrings("yes", plain.urgent(&.{m.get(id).?}));
    try t.expectEqualStrings("no", s[0].last);
    try t.expectEqualStrings("yes", s[1].last);
    try t.expectEqualStrings("yes", s[2].last);
    try t.expectEqual(1, m.evals(0));
}

test "one badge costs a full scan per unrelated edit under the conservative rule" {
    var m = list.Model.init(t.allocator);
    defer m.deinit();
    m.policy = .values;
    const n = 1024;
    for (0..n) |i| _ = try m.insert(i, .{ .done = true });
    var sink: list.Sink = .{};
    const view = try m.mount(lowered.available(.conservative), &sink);
    try t.expectEqual(3 * n + 1, m.deps(view).len);
    const id = m.idAt(n - 1).?;
    for (1..33) |score| {
        try m.set(id, "points", @intCast(score));
        try m.flush();
    }
    try t.expectEqual(33, m.evals(view));
    try t.expectEqual(1, sink.calls);
    try t.expectEqualStrings("no", sink.last);
    try m.set(m.idAt(0).?, "done", false);
    try m.flush();
    try t.expectEqual(3, m.deps(view).len);
    try t.expectEqualStrings("yes", sink.last);
    try m.set(id, "points", 0);
    try m.flush();
    try t.expectEqual(34, m.evals(view));
}

test "unchanged Zig predicates agree with the conservative compiler through mixed structural edits" {
    var m = list.Model.init(t.allocator);
    defer m.deinit();
    m.policy = .values;
    var s = [_]list.Sink{ .{}, .{}, .{} };
    try compare(&m, &.{ lowered.urgent(.conservative), lowered.expanded(.conservative), lowered.available(.conservative) }, &s);
    var rng = std.Random.DefaultPrng.init(908);
    const rand = rng.random();
    var rows: [64]list.Task = undefined;
    for (0..4096) |_| {
        const n = m.len();
        if (n == 0 or (n < rows.len and rand.uintLessThan(u8, 4) == 0)) {
            _ = try m.insert(rand.uintLessThan(usize, n + 1), .{ .done = rand.boolean() });
        } else {
            const i = rand.uintLessThan(usize, n);
            const id = m.idAt(i).?;
            switch (rand.int(u2)) {
                0 => try m.move(i, rand.uintLessThan(usize, n)),
                1 => try m.remove(id),
                2 => try m.set(id, "done", !m.get(id).?.done),
                3 => try m.set(id, "points", rand.uintLessThan(u8, 10)),
            }
        }
        try m.flush();
        const tasks = rows[0..m.len()];
        for (tasks, 0..) |*row, i| row.* = m.get(m.idAt(i).?).?;
        try t.expectEqualStrings(plain.urgent(tasks), s[0].last);
        try t.expectEqualStrings(plain.expanded(tasks), s[1].last);
        try t.expectEqualStrings(plain.available(tasks), s[2].last);
    }
}

test {
    _ = @import("guard.zig");
    _ = @import("text.zig");
    _ = @import("editor.zig");
    _ = @import("identity.zig");
}

test "same source paths resolve to different booleans when moved inside a namespace" {
    const form = @import("form");
    var expected: form.State = .{};
    form.toggle(&expected);
    try t.expectEqualStrings("done", form.Badge.text(&expected));
    try t.expectEqualStrings(form.badge(&expected), form.Badge.text(&expected));
    const ui = @import("badge");
    var direct: ui.State = .{};
    var nested: ui.State = .{};
    const a = direct.mount();
    const b = nested.mount();
    defer direct.dispose(a);
    defer nested.dispose(b);
    try t.expectEqualStrings("open", direct.flush(a, ui.badge).?);
    try t.expectEqualStrings("open", nested.flush(b, ui.Badge.text).?);
    ui.toggle(&direct);
    ui.toggle(&nested);
    try t.expectEqualStrings("done", direct.flush(a, ui.badge).?);
    try t.expectEqualStrings("done", ui.badge(&nested));
    try t.expect(nested.flush(b, ui.Badge.text) == null);
    // Even a forced read sees the wrong flag. Only changing the form fixes it.
    try t.expectEqualStrings("open", ui.Badge.text(&nested));
    ui.finishForm(&nested);
    try t.expectEqualStrings("done", ui.Badge.text(&nested));
    try t.expect(nested.flush(b, ui.Badge.text) == null);
    try t.expectEqual(1, nested.evaluations);
}

test "an event retained by an outer window is accepted by another board" {
    const app = @import("app");
    const first = try app.App.create(t.allocator, .values);
    defer first.destroy();
    const second = try app.App.create(t.allocator, .values);
    defer second.destroy();
    var a: app.Frame = .{};
    var b: app.Frame = .{};
    try a.apply(try first.commit(null));
    try b.apply(try second.commit(null));
    const queued = first.capture().?;
    try a.apply(try first.commit('i'));
    try t.expect(!try first.deliver(queued));
    // A router that sends a completion to the current board can change
    // an unrelated item. Relay's own single-window queue never routes this way.
    try t.expect(try second.deliver(queued));
    try b.apply(try second.commit(null));
    try t.expectEqualStrings("Done", b.pin_label);
    try t.expect(!a.cursor().?.done);
}

test "a selected position is not the identity of an in-progress edit" {
    const app = @import("app");
    const board = try app.App.create(t.allocator, .values);
    defer board.destroy();
    var frame: app.Frame = .{};
    try frame.apply(try board.commit(null));
    const target = frame.cursor().?.ticket;
    const id = board.model.idAt(frame.pos).?;
    const key: u8 = @intCast(128 + frame.pos);
    try frame.apply(try board.commit('u'));
    // The checkbox action is entirely correct for a fresh click. Reusing
    // it as a delayed edit commits to the new occupant.
    try frame.apply(try board.commit(key));
    try t.expect(frame.cursor().?.ticket != target);
    try t.expect(frame.cursor().?.done);
    try t.expect(!board.model.get(id).?.done);
    try t.expectEqual(target, frame.pin().?.ticket);
}
