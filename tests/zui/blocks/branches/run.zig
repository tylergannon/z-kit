//! Checks branch identity and the lifetime of a snippet's reactive caption.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");

test "same arm preserves its snippet, switching drops the caption effect" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const page = try g.RwSignal(u8).new(owner, 0);
    const title = try g.RwSignal([]const u8).new(owner, "One");
    const root = try doc.createElement(.column);
    try doc.mount(root);
    const instance = try owner.child();
    var branch: ?g.Owner = null;
    try component.mount(instance, &doc, root, null, .{
        .page = page.split()[0],
        .title = title.split()[0],
        .runtime = &rt,
        .branch = &branch,
    });
    const original = branch.?;
    try t.expect(original.isActive());
    try doc.commit();
    const start = (try doc.getFirstChild(root)).?;
    const heading = (try doc.getNextSibling(start)).?;
    const text = (try doc.getFirstChild(heading)).?;
    try t.expectEqualStrings("One", try doc.getText(text));
    try page.set(1);
    try title.set("Two");
    try rt.executor.runUntilIdle();
    try t.expect(original.isActive());
    try t.expectEqual(heading, (try doc.getNextSibling(start)).?);
    try t.expectEqualStrings("Two", try doc.getText(text));

    try page.set(2);
    try rt.executor.runUntilIdle();
    try t.expect(original.isDisposed());
    try t.expectError(error.StaleNode, doc.getNodeType(text));
    try t.expectEqual(1, rt.stats.effects);
    const loading = doc.getElementById("loading").?;
    try page.set(3);
    try rt.executor.runUntilIdle();
    try t.expectError(error.StaleNode, doc.getNodeType(loading));
    try t.expect(doc.getElementById("empty") != null);

    instance.deinit();
    try t.expectEqual(0, rt.stats.effects);
    try t.expectEqual(1, doc.storage().live);
}
