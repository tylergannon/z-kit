const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");

fn countListeners(raw: ?*anyopaque, _: u32, ops: [*]const ui.sdk.Op, n: usize) callconv(.c) c_int {
    const active: *isize = @ptrCast(@alignCast(raw.?));
    for (ops[0..n]) |op| {
        if (op.code == .listen) active.* += if (op.value == 1) @as(isize, 1) else -1;
    }
    return 0;
}

test "pointer transitions stay on target and a drop bubbles with the current drag text" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = z.hooks(&rt);
    var listeners: isize = 0;
    try doc.bind(.{ .context = &listeners, .apply = countListeners });
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    var trace = component.Trace{};
    const payload = try g.RwSignal([]const u8).new(owner, "23");
    try component.mount(owner, &doc, root, null, .{ .payload = payload.split()[0], .trace = &trace });
    try doc.commit();
    try t.expectEqual(6, listeners);

    const item = doc.getElementById("item").?;
    const editor = doc.getElementById("editor").?;
    for ([_]ui.Node{ item, editor }) |node| {
        try doc.dispatch(try doc.inputFor(node, .pointerenter));
        try t.expectEqual(node, trace.hovered.?);
        try doc.dispatch(try doc.inputFor(node, .pointerleave));
        try t.expectEqual(null, trace.hovered);
    }
    try t.expectEqual(4, trace.transitions);

    try t.expectEqualStrings("23", (try doc.getAttribute(item, .draggable)).?);
    try payload.set("42");
    try z.settle(&rt);
    try doc.commitPending();
    const text = (try doc.getAttribute(item, .draggable)).?;
    try t.expectEqualStrings("42", text);
    try t.expectEqualStrings("17", (try doc.getAttribute(editor, .draggable)).?);
    try doc.dispatch(try doc.inputFor(editor, .{ .drop = .{ .payload = text } }));
    try t.expectEqual(42, trace.dropped.?);
    try t.expectEqual(2, trace.drops);
    try t.expectEqual(editor, trace.receivers[0].?);
    try t.expectEqual(item, trace.receivers[1].?);

    owner.deinit();
    try doc.commitPending();
    try t.expectEqual(0, listeners);
    try t.expectEqual(0, rt.stats.nodes);
}
