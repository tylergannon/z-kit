//! Checks state pinning and exact listener removal when a handler closes its Owner.
const std = @import("std");
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");

test "click may close this component while the handler is still executing" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, click, .{});
}

fn click(a: std.mem.Allocator) !void {
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    var doc = ui.Document.init(a);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    var count: usize = 0;
    try component.mount(owner, &doc, root, null, .{ .count = &count, .owner = owner });
    try doc.commit();
    const button = doc.getElementById("add").?;
    const input = try doc.inputFor(button, .click);
    try doc.dispatch(input);
    try doc.dispatch(input);
    try std.testing.expectEqual(1, count);
    try std.testing.expectEqual(0, rt.stats.owners);
}
