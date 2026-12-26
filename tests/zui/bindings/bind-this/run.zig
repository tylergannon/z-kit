//! Checks bind:this assigns the exact mounted handle.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");

test "bind:this assigns the exact mounted handle" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = z.hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    var node: ?ui.Node = null;
    try component.mount(owner, &doc, root, null, .{ .node = &node });
    try doc.commit();
    try t.expectEqual((try doc.getFirstChild(root)).?, node.?);
    try doc.perform(node.?, .focus);
    try doc.destroyTree(node.?);
    try t.expectError(error.StaleNode, doc.perform(node.?, .focus));
}
