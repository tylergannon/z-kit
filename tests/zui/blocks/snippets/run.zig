//! Verifies that rendered child content retains the caller's reactive scope.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");

test "a child renders parent snippets in order and accepts omitted content" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const caption = try g.RwSignal([]const u8).new(owner, "Before");
    const root = try doc.createElement(.column);
    try doc.mount(root);
    const instance = try owner.child();
    try component.mount(instance, &doc, root, null, .{ .caption = caption.split()[0] });
    try doc.commit();
    const panel = (try doc.getFirstChild(root)).?;
    const empty = (try doc.getNextSibling(panel)).?;
    try t.expect(try doc.getFirstChild(empty) == null);
    const first = doc.getElementById("first").?;
    const second = doc.getElementById("second").?;
    try t.expectEqual(first, (try doc.getFirstChild(panel)).?);
    try t.expectEqual(second, (try doc.getNextSibling(first)).?);
    const texts = [_]ui.Node{ (try doc.getFirstChild(first)).?, (try doc.getFirstChild(second)).? };
    for (texts) |text| try t.expectEqualStrings("Before", try doc.getText(text));
    try caption.set("After");
    try rt.executor.runUntilIdle();
    for (texts) |text| try t.expectEqualStrings("After", try doc.getText(text));
    instance.deinit();
    try t.expectEqual(0, rt.stats.effects);
}
