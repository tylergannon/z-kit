//! Checks delegated keydown preserves the field target, key and modifiers.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");

test "delegated keydown preserves the field target, key and modifiers" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = z.hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    var key: ?ui.events.KeyEvent = null;
    var target: ?ui.Node = null;
    try component.mount(owner, &doc, root, null, .{ .key = &key, .target = &target });
    try doc.commit();
    const field = doc.getElementById("search").?;
    const chord: ui.events.KeyEvent = .{ .key = .enter, .modifiers = .{ .ctrl = true, .shift = true } };
    try doc.dispatch(try doc.inputFor(field, .{ .keydown = chord }));
    try t.expectEqual(field, target.?);
    try t.expectEqual(chord, key.?);
}
