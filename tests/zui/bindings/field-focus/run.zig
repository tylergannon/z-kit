//! Exercises target-only focus transitions through the generated component's lifetime.
const std = @import("std");
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");

fn ancestor(_: ?*anyopaque, _: *ui.Document, _: ui.Event) !void {
    return error.FocusEventBubbled;
}

fn unexpectedDelivery(_: ?*anyopaque, _: *ui.Document) !void {
    return error.ListenerStillRegistered;
}

test "focus and blur reach only the target until its owner closes" {
    var rt = g.Runtime.init(std.testing.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(std.testing.allocator);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    _ = try doc.addEventListener(root, .focus, ancestor, null, null);
    _ = try doc.addEventListener(root, .blur, ancestor, null, null);

    var focused: ?ui.Node = null;
    var changes: usize = 0;
    try component.mount(owner, &doc, root, null, .{ .focused = &focused, .changes = &changes });
    try doc.commit();
    const ids = [_][]const u8{ "search", "save", "remember" };
    for (ids, 0..) |id, i| {
        const node = doc.getElementById(id).?;
        try doc.dispatch(try doc.inputFor(node, .focus));
        try std.testing.expectEqual(node, focused.?);
        try std.testing.expectEqual(2 * i + 1, changes);
        try doc.dispatch(try doc.inputFor(node, .blur));
        try std.testing.expectEqual(null, focused);
        try std.testing.expectEqual(2 * i + 2, changes);
    }

    owner.deinit();
    // A stale listener that skips its handler would still trigger settle.
    doc.hooks.settle = unexpectedDelivery;
    for (ids) |id| {
        const node = doc.getElementById(id).?;
        try doc.dispatch(try doc.inputFor(node, .focus));
        try doc.dispatch(try doc.inputFor(node, .blur));
    }
    try std.testing.expectEqual(2 * ids.len, changes);
    try std.testing.expectEqual(0, rt.stats.owners);
}
