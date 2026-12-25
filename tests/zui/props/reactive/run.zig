//! Exercises text and attribute effects over caller-supplied reactive handles.
const std = @import("std");
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");
const t = std.testing;

test "effects update in place and stop at component teardown" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const instance = try owner.child();
    const title = try g.RwSignal([]const u8).new(owner, "Home");
    const locked = try g.RwSignal(bool).new(owner, false);
    const root = try doc.createElement(.column);
    try doc.mount(root);
    try component.mount(instance, &doc, root, null, .{ .title = title.split()[0], .locked = locked.split()[0] });
    try doc.commit();
    const heading = (try doc.getFirstChild(root)).?;
    const text = (try doc.getFirstChild(heading)).?;
    const field = (try doc.getNextSibling(heading)).?;
    try t.expectEqualStrings("Home", try doc.getText(text));
    try t.expectEqual(false, (try doc.getAttribute(field, .disabled)).?);
    try title.set("Work");
    try locked.set(true);
    try rt.executor.runUntilIdle();
    try doc.commit();
    try t.expectEqualStrings("Work", try doc.getText(text));
    try t.expectEqual(true, (try doc.getAttribute(field, .disabled)).?);
    instance.deinit();
    try t.expectEqual(0, rt.stats.effects);
    try title.set("Away");
    try rt.executor.runUntilIdle();
    try t.expectEqualStrings("Work", try doc.getText(text));
}
