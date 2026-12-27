//! Checks deferred click reads the current signal once before closing its own owner.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");

test "deferred click reads the current signal once before closing its own owner" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = z.hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    var removed: ?u32 = null;
    const item = try g.RwSignal(u32).new(owner, 10);
    try component.mount(owner, &doc, root, null, .{
        .item_id = item.split()[0],
        .removed = &removed,
        .owner = owner,
    });
    try doc.commit();
    const click = try doc.inputFor((try doc.getFirstChild(root)).?, .click);
    try item.set(20);
    try z.settle(&rt);
    try t.expectEqual(null, removed);
    try t.expectEqual(0, rt.stats.effects);
    try doc.dispatch(click);
    try t.expectEqual(20, removed.?);
    try t.expect(owner.isDisposed());
    removed = null;
    try doc.dispatch(click);
    try t.expectEqual(null, removed);
}
