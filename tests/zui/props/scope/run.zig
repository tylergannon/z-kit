//! Distinguishes shadowed names from live state, props and a module function.
const std = @import("std");
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");

test "only free uses read component storage" {
    var rt = g.Runtime.init(std.testing.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(std.testing.allocator);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    try component.mount(owner, &doc, root, null, .{});
    try doc.commit();
    var label = try doc.getFirstChild((try doc.getFirstChild(root)).?);
    for ([_][]const u8{ "state", "prop", "prop", "state", "state", "prop", "prop", "prop", "state", "state" }) |expected| {
        const text = (try doc.getFirstChild(label.?)).?;
        try std.testing.expectEqualStrings(expected, try doc.getText(text));
        label = try doc.getNextSibling(label.?);
    }
    try std.testing.expect(label == null);
}
