//! Runs generated components with default props in a real in-memory Document.
const std = @import("std");
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");

test "mount generated template" {
    var rt = g.Runtime.init(std.testing.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(std.testing.allocator);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    const anchor = try doc.createComment("end");
    try doc.insert(root, anchor, null);
    try component.mount(owner, &doc, root, anchor, .{});
    try doc.commit();
    try std.testing.expect((try doc.getLastChild(root)).?.eql(anchor));
    owner.deinit();
    try doc.destroyTree(root);
    try std.testing.expectEqual(0, rt.stats.nodes);
    try std.testing.expectEqual(0, rt.stats.owners);
    try std.testing.expectEqual(0, doc.storage().live);
}
