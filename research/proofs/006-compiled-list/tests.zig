const std = @import("std");
const ui = @import("ui");
const list = @import("bridge").list;
const t = std.testing;

test "generated reads and value helpers agree after relocation, reorder and reuse" {
    var model = list.Model.init(t.allocator);
    defer model.deinit();
    model.policy = .values;
    const a = try model.insert(0, .{});
    const b = try model.insert(1, .{});
    model.selectId(a);
    var first: list.Sink = .{};
    var focused: list.Sink = .{};
    const pos = try model.mount(ui.first, &first);
    const id = try model.mount(ui.focused, &focused);
    try t.expectEqualStrings("open", first.last);
    try t.expectEqualStrings("open", focused.last);

    _ = try model.insert(2, .{}); // move storage
    try model.move(0, 1);
    try model.flush();
    try t.expectEqual(2, model.evals(pos));
    try t.expectEqual(1, model.evals(id));
    try t.expectEqual(1, first.calls);
    try t.expectError(error.Rejected, ui.rejectFirst(&model));
    try t.expectEqual(list.Task{}, model.get(b).?);
    try ui.finishFocused(&model);
    try model.flush();
    try t.expectEqualStrings("done", focused.last);
    try t.expectEqualStrings("open", first.last);
    try ui.finishFirst(&model);
    try model.flush();
    try t.expectEqualStrings("done", first.last);
    try ui.finishFirst(&model); // changes only points
    try model.flush();
    try t.expectEqual(3, model.evals(pos));
    try t.expectEqual(2, model.get(b).?.points);

    try model.remove(a);
    const replacement = try model.insert(1, .{});
    try t.expectEqual(a.slot, replacement.slot);
    try t.expectError(error.Missing, ui.finishFocused(&model));
    try model.flush();
    try t.expectEqualStrings("missing", focused.last);
    try t.expectEqual(list.Task{}, model.get(replacement).?);
    model.selectPos(99);
    try t.expectError(error.Missing, ui.finishFirst(&model));
    try model.flush();
    try t.expectEqualStrings("missing", first.last);
}

test "a new binding and handler can reuse ordinary local names" {
    var model = list.Model.init(t.allocator);
    defer model.deinit();
    model.selectId(try model.insert(0, .{}));
    var sink: list.Sink = .{};
    _ = try model.mount(ui.flag, &sink);
    try t.expectEqualStrings("no", sink.last);
    try ui.key(&model);
    try model.flush();
    try t.expectEqualStrings("yes", sink.last);
}
