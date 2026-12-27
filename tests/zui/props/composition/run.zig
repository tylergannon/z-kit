//! Exercises typed props and component events across an imported child.
const std = @import("std");
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");
const t = std.testing;

test "child observes a read handle, writes a binding and calls back only on delivery" {
    try t.checkAllAllocationFailures(t.allocator, exercise, .{});
}

fn exercise(a: std.mem.Allocator) !void {
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    var doc = ui.Document.init(a);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    const anchor = try doc.createComment("end");
    try doc.insert(root, anchor, null);
    const title = try g.RwSignal([]const u8).new(owner, "Home");
    const selected = try g.RwSignal(bool).new(owner, false);
    var clicks: usize = 0;
    const instance = try owner.child();
    try component.mount(instance, &doc, root, anchor, .{ .title = title.split()[0], .selected = selected, .clicks = &clicks });
    try doc.commit();
    const button = doc.getElementById("save").?;
    try t.expectEqual(anchor, (try doc.getNextSibling(button)).?);
    const text = (try doc.getFirstChild(button)).?;
    try t.expectEqualStrings("Home", try doc.getText(text));
    try title.set("Work");
    try rt.executor.runUntilIdle();
    try doc.commit();
    try t.expectEqualStrings("Work", try doc.getText(text));
    try t.expectEqual(0, clicks);
    const input = try doc.inputFor(button, .click);
    try doc.dispatch(input);
    try t.expect(try selected.get());
    try t.expectEqual(2, clicks);
    try doc.dispatch(input);
    try t.expect(!try selected.get());
    try t.expectEqual(3, clicks);
    instance.deinit();
    try t.expectEqual(0, rt.stats.effects);
    try t.expectEqual(1, rt.stats.owners);
    try doc.dispatch(input);
    try t.expectEqual(3, clicks);
}
