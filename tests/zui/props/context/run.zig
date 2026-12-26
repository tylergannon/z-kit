//! Checks exact-type inheritance and isolation of sibling context scopes.
const std = @import("std");
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");
const t = std.testing;

test "failed init rolls back the mounted scope and each reader shadows only its own context" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    try t.expectError(error.InitFailed, component.mount(try owner.child(), &doc, root, null, .{ .fail = true }));
    try t.expectEqual(1, rt.stats.owners);
    try t.expectEqual(1, doc.storage().live);
    try component.mount(try owner.child(), &doc, root, null, .{});
    try doc.commit();
    var label = try doc.getFirstChild(root);
    for (0..2) |_| {
        const text = (try doc.getFirstChild(label.?)).?;
        try t.expectEqualStrings("shared", try doc.getText(text));
        label = try doc.getNextSibling(label.?);
    }
    try t.expect(label == null);
}
