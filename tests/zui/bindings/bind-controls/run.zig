//! Checks native changes for echo, correction and model-driven projection.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");

fn record(raw: ?*anyopaque, _: u32, ops: [*]const ui.sdk.Op, n: usize) callconv(.c) c_int {
    const writes: *usize = @ptrCast(@alignCast(raw.?));
    for (ops[0..n]) |op| {
        if (op.code == .attr) writes.* += 1;
    }
    return 0;
}

fn change(doc: *ui.Document, node: ui.Node, value: ui.events.Change) !void {
    var input = try doc.inputFor(node, .{ .change = value });
    input.source = @backingInt(ui.sdk.InputSource.native);
    try doc.dispatch(input);
}

const Limit = struct {
    amount: g.RwSignal(f64),
    calls: usize = 0,

    fn update(self: *Limit, value: f64) !void {
        self.calls += 1;
        if (value < 0) return error.BindingRejected;
        try self.amount.set(@min(value, 10));
    }
};

test "split, select and number accept native values without echo and correct rejected or clamped amounts" {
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
    const position = try g.RwSignal(u32).new(owner, 50);
    const index = try g.RwSignal(u32).new(owner, 1);
    var limit = Limit{ .amount = try g.RwSignal(f64).new(owner, 2.5) };
    const sink = try z.Callback(f64).init(owner, &limit, Limit.update);
    try component.mount(owner, &doc, root, null, .{
        .position = position,
        .selected_index = index,
        .amount = z.Bound(f64).fromSignal(limit.amount.split()[0], sink),
    });
    try doc.commit();
    const split = doc.getElementById("split").?;
    const select = doc.getElementById("select").?;
    const number = doc.getElementById("number").?;
    try t.expectEqual(50, (try doc.getAttribute(split, .position)).?);
    try t.expectEqual(1, (try doc.getAttribute(select, .selected_index)).?);
    try t.expectEqual(2.5, (try doc.getAttribute(number, .amount)).?);

    writes = 0;
    try change(&doc, split, .{ .index = 80 });
    try change(&doc, select, .{ .index = 2 });
    try change(&doc, number, .{ .amount = 4.5 });
    try change(&doc, number, .{ .amount = 4.5 });
    try t.expectEqual(80, try position.getUntracked());
    try t.expectEqual(2, try index.getUntracked());
    try t.expectEqual(4.5, try limit.amount.getUntracked());
    try t.expectEqual(1, limit.calls);
    try t.expectEqual(0, writes);

    try change(&doc, number, .{ .amount = -1 });
    try t.expectEqual(4.5, (try doc.getAttribute(number, .amount)).?);
    try t.expectEqual(1, writes);
    try change(&doc, number, .{ .amount = 20 });
    try t.expectEqual(10, try limit.amount.getUntracked());
    try t.expectEqual(10, (try doc.getAttribute(number, .amount)).?);
    try t.expectEqual(2, writes);
    try t.expectEqual(3, limit.calls);

    writes = 0;
    try position.set(60);
    try index.set(0);
    try limit.amount.set(2);
    try z.settle(&rt);
    try doc.commitPending();
    try t.expectEqual(3, writes);
    try t.expectEqual(60, (try doc.getAttribute(split, .position)).?);
    try t.expectEqual(0, (try doc.getAttribute(select, .selected_index)).?);
    try t.expectEqual(2, (try doc.getAttribute(number, .amount)).?);
    try t.expectEqual(3, limit.calls);
}
