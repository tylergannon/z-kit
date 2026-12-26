const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");

fn text(doc: *ui.Document, id: []const u8) ![]const u8 {
    return doc.getText((try doc.getFirstChild(doc.getElementById(id).?)).?);
}

test "const tags run once per consuming effect and read live row handles at dispatch" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = @import("zui_rt").hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    const sig = try g.RwSignal(component.Status).new(owner, .{ .text = "One", .active = false });
    const a = component.Row{ .id = "a", .title = "First" };
    const b = component.Row{ .id = "b", .title = "Second" };
    const rows = try g.RwSignal([]const component.Row).new(owner, &.{ a, b });
    var selected: ?component.Selection = null;
    var reads: usize = 0;
    const instance = try owner.child();
    try component.mount(instance, &doc, root, null, .{
        .sig = sig.split()[0],
        .rows = rows.split()[0],
        .selected = &selected,
        .reads = &reads,
    });
    try doc.commit();
    const status = doc.getElementById("status").?;
    const button = doc.getElementById("b").?;
    const click = try doc.inputFor(button, .click);
    try t.expectEqual(1, reads);
    try t.expectEqualStrings("One / One", try text(&doc, "status"));
    try t.expectEqualStrings("One", try text(&doc, "branch"));
    try t.expectEqualStrings("One", try text(&doc, "note"));
    try t.expect((try doc.getAttribute(status, .disabled)).?);
    try t.expectEqualStrings("waiting", (try doc.getAttribute(status, .class)).?);

    try sig.set(.{ .text = "Two", .active = true });
    try rt.executor.runUntilIdle();
    try doc.commitPending();
    try t.expectEqual(2, reads);
    try t.expectEqualStrings("Two / Two", try text(&doc, "status"));
    try t.expectEqualStrings("Ready", try text(&doc, "branch"));
    try t.expectEqualStrings("Two", try text(&doc, "note"));
    try t.expectEqualStrings("Two", (try doc.getAttribute(status, .tooltip)).?);
    try t.expectEqualStrings("Two", (try doc.getAttribute(status, .a11y_label)).?);
    try t.expect(!(try doc.getAttribute(status, .disabled)).?);
    try t.expectEqualStrings("ready", (try doc.getAttribute(status, .class)).?);

    try rows.set(&.{ .{ .id = "b", .title = "Moved" }, a });
    try rt.executor.runUntilIdle();
    try doc.commitPending();
    try t.expectEqual(2, reads);
    try t.expectEqual(button, doc.getElementById("b").?);
    try t.expectEqualStrings("Moved", try text(&doc, "b"));
    try sig.set(.{ .text = "Three", .active = false });
    try doc.dispatch(click);
    try t.expectEqualStrings("Moved", selected.?.title);
    try t.expectEqual(0, selected.?.index);
    try t.expect(!selected.?.active);
    try t.expectEqual(3, reads);

    selected = null;
    try rows.set(&.{});
    try rt.executor.runUntilIdle();
    try doc.commitPending();
    try doc.dispatch(click);
    try t.expect(selected == null);
    try t.expectEqualStrings("No entries", try text(&doc, "empty"));
    instance.deinit();
    try rt.executor.runUntilIdle();
    try t.expectEqual(0, rt.stats.effects);
    try t.expectEqual(0, rt.stats.guards);
    try t.expectEqual(0, rt.stats.tasks);
}
