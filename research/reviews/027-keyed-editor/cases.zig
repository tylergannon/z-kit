// Append these cases to a disposable copy of Q027 tests.zig, together.
// The three regression tests express the desired behavior and fail on Q027.
test "replace then edit before flushing keeps the replacement" {
    var h: Host = undefined;
    try h.init(t.allocator);
    defer h.deinit();
    const field = h.row(20).view.field;
    try editor.replace(h.state, &h.store);
    try h.send(field, "late");
    try h.list.flush();
    try h.expectRow(1, 20, "New apples");
}

test "repeated remove and restore reuses storage without accepting stale events" {
    var h: Host = undefined;
    try h.init(t.allocator);
    defer h.deinit();
    const field = h.row(20).view.field;
    const initial = h.r.nodes.items.len;
    for (0..10000) |_| {
        try editor.select(h.state, &h.store, &.{ 10, 30 });
        try h.list.flush();
        try editor.select(h.state, &h.store, &.{ 10, 20, 30 });
        try h.list.flush();
    }
    try t.expectError(error.UnknownTarget, h.send(field, "late"));
    std.debug.print("initial {d}, final {d}, live signals {d}\n", .{ initial, h.r.nodes.items.len, h.store.live });
    try t.expect(h.r.nodes.items.len <= 2 * initial);
}

test "two lists observe the same state" {
    var h: Host = undefined;
    try h.init(t.allocator);
    defer h.deinit();
    var other = try editor.mount(h.state, &h.store, &h.r, h.r.getParent(h.list.column).?);
    defer other.deinit();
    try other.flush();
    try h.send(h.row(20).view.field, "shared");
    try h.list.flush();
    try other.flush();
    try h.expectRow(1, 20, "shared");
    try t.expectEqualStrings("shared", h.r.getText(other.items.get(20).?.view.text).?);
}
