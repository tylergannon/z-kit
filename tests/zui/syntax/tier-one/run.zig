//! Verifies one settled event updates a mixed caption and class list in the same host batch.
const std = @import("std");
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const rt = @import("zui_rt");
const component = @import("component");
const t = std.testing;

const Host = struct {
    batches: usize = 0,
    classes: usize = 0,
    caption: bool = false,

    fn apply(raw: ?*anyopaque, _: u32, ops: [*]const ui.sdk.Op, n: usize) callconv(.c) c_int {
        const host: *Host = @ptrCast(@alignCast(raw.?));
        host.batches += 1;
        for (ops[0..n]) |op| {
            if (op.code == .attr and op.detail == @backingInt(ui.Attribute.class)) host.classes += 1;
            if (op.code == .text and std.mem.eql(u8, op.payload(), "Add more")) host.caption = true;
        }
        return 0;
    }
};

test "one click settles the whole view before flush" {
    var runtime = g.Runtime.init(t.allocator);
    defer runtime.deinit();
    var host: Host = .{};
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = rt.hooks(&runtime);
    try doc.bind(.{ .context = &host, .apply = Host.apply });
    const owner = try g.Owner.new(&runtime);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    try component.mount(owner, &doc, root, null, .{ .active = try g.RwSignal(bool).new(owner, false) });
    try doc.commit();
    const column = (try doc.getFirstChild(root)).?;
    const button = doc.getElementById("add").?;
    const caption = (try doc.getFirstChild(button)).?;
    try t.expectEqualStrings("Add one", try doc.getText(caption));
    try t.expectEqualStrings("editor", (try doc.getAttribute(column, .class)).?);
    const split = (try doc.getLastChild(column)).?;
    const row = (try doc.getFirstChild(split)).?;
    try t.expectEqual(ui.Align.start, (try doc.getAttribute(row, .@"align")).?);
    try t.expectEqual(ui.Align.center, (try doc.getAttribute(row, .justify)).?);
    const overlay = (try doc.getLastChild(split)).?;
    const canvas = (try doc.getFirstChild(overlay)).?;
    try t.expectEqualStrings("canvas", (try doc.getAttribute(canvas, .surface_kind)).?);
    host = .{};
    try doc.dispatch(try doc.inputFor(button, .click));
    try doc.commitPending();
    try t.expectEqual(1, host.batches);
    try t.expectEqual(1, host.classes);
    try t.expect(host.caption);
    try t.expectEqualStrings("Add more", try doc.getText(caption));
    try t.expectEqualStrings("editor active", (try doc.getAttribute(column, .class)).?);
}

test "failed attachment closes the instance and discards all staged nodes" {
    var runtime = g.Runtime.init(t.allocator);
    defer runtime.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    const owner = try g.Owner.new(&runtime);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.setAttribute(root, .id, "add");
    try doc.mount(root);
    const instance = try owner.child();
    try t.expectError(error.DuplicateId, component.mount(instance, &doc, root, null, .{
        .active = try g.RwSignal(bool).new(instance, false),
    }));
    try t.expect(instance.isDisposed());
    try t.expectEqual(0, runtime.stats.effects);
    try t.expectEqual(1, doc.storage().live);
    try t.expect((try doc.getFirstChild(root)) == null);
    try doc.commit();
}
