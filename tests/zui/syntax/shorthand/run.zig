//! Exercises native attribute shorthand and bare bindings against their same-named props.
const t = @import("std").testing;
const g = @import("reactive_graph");
const stores = @import("reactive_stores");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");

test "shorthand reads id and binds checked and value to their writable props" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = z.hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    const checked = try g.RwSignal(bool).new(owner, true);
    const value = try stores.Store(stores.Vec(u8, 16)).new(owner, .{});
    try component.mount(owner, &doc, root, null, .{ .id = "enabled", .checked = checked, .value = value });
    try doc.commit();

    const checkbox = doc.getElementById("enabled").?;
    try t.expect((try doc.getAttribute(checkbox, .checked)).?);
    const field = (try doc.getNextSibling(checkbox)).?;
    try doc.dispatch(try doc.inputFor(checkbox, .{ .toggle = false }));
    try doc.dispatch(try doc.inputFor(field, .{ .edit = "hello" }));
    try t.expect(!try checked.getUntracked());
    try t.expectEqualStrings("hello", (try value.getUntracked()).slice());
}
