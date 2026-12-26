//! Checks toggle changes and popover events use native boolean payloads.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");

test "toggle changes and popover events use native boolean payloads" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = z.hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    const checked = try g.RwSignal(bool).new(owner, false);
    const open = try g.RwSignal(bool).new(owner, true);
    var changed: ?bool = null;
    try component.mount(owner, &doc, root, null, .{ .checked = checked, .changed = &changed, .open = open });
    try doc.commit();
    const tools = doc.getElementById("tools").?;
    const menu = doc.getElementById("menu").?;
    try doc.dispatch(try doc.inputFor(tools, .{ .toggle = true }));
    try t.expect(changed.? and try checked.getUntracked());
    try t.expect(try open.getUntracked());
    try doc.dispatch(try doc.inputFor(menu, .{ .toggle = false }));
    try t.expect(!try open.getUntracked());
    try t.expect(!(try doc.getAttribute(menu, .open)).?);
}
