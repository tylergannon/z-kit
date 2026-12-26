//! Checks bind:value suppresses edit echoes and restores text beyond Vec capacity.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");
const stores = @import("reactive_stores");

fn record(raw: ?*anyopaque, _: u32, ops: [*]const ui.sdk.Op, n: usize) callconv(.c) c_int {
    const writes: *usize = @ptrCast(@alignCast(raw.?));
    for (ops[0..n]) |op| {
        if (op.code == .attr and op.detail == @backingInt(ui.Attribute.value)) writes.* += 1;
    }
    return 0;
}

test "bind:value suppresses edit echoes and restores text beyond Vec capacity" {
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
    const model = try stores.Store(stores.Vec(u8, 4)).new(owner, .{});
    var input_len: usize = 0;
    try component.mount(owner, &doc, root, null, .{ .query = model, .input_len = &input_len });
    try doc.commit();
    const node = (try doc.getFirstChild(root)).?;
    writes = 0;
    var edit = try doc.inputFor(node, .{ .edit = "find" });
    edit.source = @backingInt(ui.sdk.InputSource.native);
    try doc.dispatch(edit);
    try doc.dispatch(edit);
    try t.expectEqualStrings("find", (try model.getUntracked()).slice());
    try t.expectEqual(0, writes);

    var overflow = try doc.inputFor(node, .{ .edit = "overflow" });
    overflow.source = @backingInt(ui.sdk.InputSource.native);
    try doc.dispatch(overflow);
    try t.expectEqual("overflow".len, input_len);
    try t.expectEqualStrings("find", (try model.getUntracked()).slice());
    try t.expectEqualStrings("find", (try doc.getAttribute(node, .value)).?);
    try t.expectEqual(1, writes);

    try model.set(.{});
    try z.settle(&rt);
    try doc.commitPending();
    try t.expectEqualStrings("", (try doc.getAttribute(node, .value)).?);
    try t.expectEqual(2, writes);
}
