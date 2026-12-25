//! Checks bind:checked sends only model-originated writes to the host.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");

fn record(raw: ?*anyopaque, _: u32, ops: [*]const ui.sdk.Op, n: usize) callconv(.c) c_int {
    const writes: *usize = @ptrCast(@alignCast(raw.?));
    for (ops[0..n]) |op| {
        if (op.code == .attr and op.detail == @backingInt(ui.Attribute.checked)) writes.* += 1;
    }
    return 0;
}

test "bind:checked sends only model-originated writes to the host" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = z.hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    var writes: usize = 0;
    try doc.bind(.{ .context = &writes, .apply = record });
    const model = try g.RwSignal(bool).new(owner, false);
    try component.mount(owner, &doc, root, null, .{ .enabled = model });
    try doc.commit();
    const node = (try doc.getFirstChild(root)).?;
    writes = 0;
    var toggle = try doc.inputFor(node, .{ .toggle = true });
    toggle.source = @backingInt(ui.sdk.InputSource.native);
    try doc.dispatch(toggle);
    try doc.dispatch(toggle);
    try t.expect(try model.getUntracked());
    try t.expectEqual(0, writes);

    try model.set(false);
    try z.settle(&rt);
    try doc.commitPending();
    try t.expect(!(try doc.getAttribute(node, .checked)).?);
    try t.expectEqual(1, writes);
}
