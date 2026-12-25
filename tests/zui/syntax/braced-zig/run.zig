//! Verifies that delimiters inside Zig tokens survive in the mounted label.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");

test "braced attribute and adjacent text expressions retain their boundaries" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    try component.mount(owner, &doc, root, null, .{});
    try doc.commit();

    const label = (try doc.getFirstChild(root)).?;
    try t.expectEqualStrings("Use \"}\" <here>", (try doc.getAttribute(label, .tooltip)).?);
    const first = (try doc.getFirstChild(label)).?;
    const second = (try doc.getNextSibling(first)).?;
    try t.expectEqualStrings("second", try doc.getText(first));
    try t.expectEqualStrings("} <label> ] )\nstill text", try doc.getText(second));
    try t.expect(try doc.getNextSibling(second) == null);
}
