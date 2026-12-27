//! Checks a passed body uses its defining component state until it is retired.
const std = @import("std");
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");
const zui = @import("zui_rt");
const t = std.testing;

test "a child receives a callable body with parent lexical scope" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    var content: ?zui.Snippet = null;
    const instance = try owner.child();
    try component.mount(instance, &doc, root, null, .{ .content = &content });
    const column = (try doc.getFirstChild(root)).?;
    try t.expect(try doc.getFirstChild(column) == null);
    try content.?.render(.{ .owner = instance, .doc = &doc, .parent = column });
    try doc.commit();
    const label = (try doc.getFirstChild(column)).?;
    try t.expectEqualStrings("from parent", try doc.getText((try doc.getFirstChild(label)).?));
    instance.deinit();
    try t.expectError(error.Disposed, content.?.render(.{ .owner = owner, .doc = &doc, .parent = column }));
}
