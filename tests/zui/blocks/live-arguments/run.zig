//! Call sites retain live captures even when the same formatter and row owners are reused.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");

test "live snippet arguments share a format buffer and track current keyed rows through nested calls" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = @import("zui_rt").hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    const size = try g.RwSignal(u32).new(owner, 1);
    const a: component.Row = .{ .id = "a", .title = "One" };
    const b: component.Row = .{ .id = "b", .title = "Two" };
    const rows = try g.RwSignal([]const component.Row).new(owner, &.{ a, b });
    var selected: ?component.Selection = null;
    const instance = try owner.child();
    try component.mount(instance, &doc, root, null, .{
        .size = size.split()[0],
        .rows = rows.split()[0],
        .selected = &selected,
    });
    try doc.commit();
    const usage = doc.getElementById("usage").?;
    const cache = doc.getElementById("cache").?;
    const first = (try doc.getFirstChild(usage)).?;
    const second = (try doc.getFirstChild(cache)).?;
    const button = doc.getElementById("b").?;
    const click = try doc.inputFor(button, .click);
    const title = (try doc.getFirstChild(button)).?;
    try t.expectEqualStrings("Using 1 KB", try doc.getText(first));
    try t.expectEqualStrings("Cache 1 KB", try doc.getText(second));
    try t.expectEqualStrings("Two", try doc.getText(title));

    try size.set(15);
    try rows.set(&.{ .{ .id = "b", .title = "Moved" }, a });
    try rt.executor.runUntilIdle();
    try doc.commitPending();
    try t.expectEqualStrings("Using 15 KB", try doc.getText(first));
    try t.expectEqualStrings("Cache 15 KB", try doc.getText(second));
    try t.expectEqualStrings("full", (try doc.getAttribute(usage, .class)).?);
    try t.expectEqualStrings("", (try doc.getAttribute(cache, .class)) orelse "");
    try t.expectEqual(button, doc.getElementById("b").?);
    try t.expectEqualStrings("Moved", try doc.getText(title));

    // Dispatch before the next text effect runs. The handler reads the latest size.
    try size.set(100);
    try doc.dispatch(click);
    try t.expectEqualStrings("Moved", selected.?.title);
    try t.expectEqual(0, selected.?.index);
    try t.expectEqual(100, selected.?.size);
    try t.expectEqualStrings("Using 100 KB", try doc.getText(first));
    try t.expectEqualStrings("Cache 100 KB", try doc.getText(second));
    try t.expectEqualStrings("full", (try doc.getAttribute(cache, .class)).?);

    selected = null;
    try rows.set(&.{});
    try rt.executor.runUntilIdle();
    try doc.commitPending();
    try doc.dispatch(click);
    try t.expect(selected == null);
    try t.expectError(error.StaleNode, doc.getNodeType(button));
    instance.deinit();
    try rt.executor.runUntilIdle();
    try t.expectEqual(0, rt.stats.effects);
    try t.expectEqual(0, rt.stats.guards);
    try t.expectEqual(0, rt.stats.tasks);
}
