//! Checks that closing a bound popover can dispose its own branch during dispatch.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");

test "a child toggle and popover share a model without closing the window" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = z.hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const open = try g.RwSignal(bool).new(owner, true);
    const menu = try g.RwSignal(bool).new(owner, false);
    try component.mountRoot(owner, &doc, .{ .open = open, .menu = menu });
    try doc.commit();
    const window = doc.getElementById("window").?;
    const button = doc.getElementById("button").?;
    try t.expect(doc.getElementById("menu") == null);
    try doc.dispatch(try doc.inputFor(button, .{ .toggle = true }));
    const popover = doc.getElementById("menu").?;
    try t.expect(try menu.getUntracked());
    try t.expect((try doc.getAttribute(popover, .open)).?);
    try doc.dispatch(try doc.inputFor(popover, .{ .toggle = false }));
    try t.expectError(error.StaleNode, doc.getNodeType(popover));
    try t.expect(!(try menu.getUntracked()));
    try t.expect(!(try doc.getAttribute(button, .checked)).?);
    try t.expect(try open.getUntracked());
    try t.expect((try doc.getAttribute(window, .open)).?);

    try menu.set(true);
    try z.settle(&rt);
    try doc.commitPending();
    try t.expect((try doc.getAttribute(button, .checked)).?);
    try t.expect(doc.getElementById("menu") != null);
    try doc.dispatch(try doc.inputFor(button, .{ .toggle = false }));
    try t.expect(doc.getElementById("menu") == null);
    try t.expect(try open.getUntracked());
    try doc.dispatch(try doc.inputFor(window, .{ .toggle = false }));
    try t.expect(!(try open.getUntracked()));
    try open.set(true);
    try z.settle(&rt);
    try t.expect((try doc.getAttribute(window, .open)).?);
}
