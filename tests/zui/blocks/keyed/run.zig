//! Exercises a live keyed row across moves, duplicate rejection and removal.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");

test "keyed row keeps identity while its text, index and deferred click read the latest values" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = z.hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    const one = component.Item{ .id = "a", .title = "First" };
    const two = component.Item{ .id = "b", .title = "Second" };
    const rows = try g.RwSignal([]const component.Item).new(owner, &.{ one, two });
    var selected: ?component.Selection = null;
    const instance = try owner.child();
    var owners: [2]?g.Owner = @splat(null);
    try component.mount(instance, &doc, root, null, .{
        .rows = rows.split()[0],
        .selected = &selected,
        .runtime = &rt,
        .owners = &owners,
    });
    const a_owner = owners[0].?;
    const b_owner = owners[1].?;
    try t.expect(!@import("std").meta.eql(a_owner, b_owner));
    try doc.commit();
    const a = doc.getElementById("a").?;
    const b = doc.getElementById("b").?;
    const text = (try doc.getFirstChild(b)).?;
    const click = try doc.inputFor(b, .click);

    try rows.set(&.{ .{ .id = "b", .title = "Moved" }, one });
    try z.settle(&rt);
    try doc.commitPending();
    try t.expect(a_owner.isActive() and b_owner.isActive());
    try t.expectEqual(a, doc.getElementById("a").?);
    const start = (try doc.getFirstChild(root)).?;
    try t.expectEqual(b, (try doc.getNextSibling(start)).?);
    try t.expectEqualStrings("Moved", try doc.getText(text));
    try doc.dispatch(click);
    try t.expectEqualStrings("Moved", selected.?.title);
    try t.expectEqual(0, selected.?.index);

    try rows.set(&.{ two, two });
    try t.expectError(error.DuplicateKey, z.settle(&rt));
    try t.expectEqualStrings("Moved", try doc.getText(text));
    try t.expectEqual(a, doc.getElementById("a").?);
    try t.expectEqual(b, (try doc.getNextSibling(start)).?);
    try t.expect(a_owner.isActive() and b_owner.isActive());
    try rows.set(&.{});
    try z.settle(&rt);
    try doc.commitPending();
    try t.expect(a_owner.isDisposed() and b_owner.isDisposed());
    const empty = doc.getElementById("empty").?;
    try t.expectError(error.StaleNode, doc.getNodeType(b));
    try rows.set(&.{two});
    try z.settle(&rt);
    try doc.commitPending();
    try t.expectError(error.StaleNode, doc.getNodeType(empty));
    try t.expect(owners[0].?.isActive());
    try t.expect(b_owner.isDisposed());
    selected = null;
    try doc.dispatch(click);
    try t.expect(selected == null);
    instance.deinit();
    try t.expect(owners[0].?.isDisposed());
    try t.expectEqual(0, rt.stats.effects);
    try t.expectEqual(1, doc.storage().live);
}
