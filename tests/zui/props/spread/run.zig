//! Exercises ordered spread evaluation and the lifetime of row captures.
const std = @import("std");
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const zui = @import("zui_rt");
const component = @import("component");
const t = std.testing;

test "spreads evaluate once in order and preserve bindings, callbacks and bodies" {
    try t.checkAllAllocationFailures(t.allocator, exercise, .{});
}

fn forward(count: *usize, _: bool) !void {
    count.* += 1;
}

fn caption(doc: *ui.Document, id: []const u8, expected: []const u8) !void {
    const node = doc.getElementById(id) orelse return error.MissingElement;
    try t.expectEqualStrings(expected, try doc.getText((try doc.getFirstChild(node)).?));
}

fn exercise(a: std.mem.Allocator) !void {
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    var doc = ui.Document.init(a);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    const original = try g.RwSignal(bool).new(owner, false);
    const selected = try g.RwSignal(bool).new(owner, false);
    const rows = try g.RwSignal([]const component.Row).new(owner, &.{.{ .id = "row", .title = "Before" }});
    var order: usize = 0;
    var forwarded: usize = 0;
    var clicked = false;
    var changed: ?[]const u8 = null;
    const instance = try owner.child();
    try component.mount(instance, &doc, root, null, .{
        .full = .{
            .id = "full",
            .title = "Full",
            .selected = original,
            .on_click = try zui.Callback(bool).init(owner, &forwarded, forward),
        },
        .selected = selected,
        .rows = rows.split()[0],
        .order = &order,
        .clicked = &clicked,
        .changed = &changed,
    });
    try doc.commit();
    try t.expectEqual(12345, order);
    try caption(&doc, "full", "Full");
    try caption(&doc, "mixed", "under");
    try caption(&doc, "partial", "last");
    try caption(&doc, "row", "Before");
    try caption(&doc, "body", "Before");

    try t.expect(!clicked);
    try t.expectEqual(0, forwarded);
    try doc.dispatch(try doc.inputFor(doc.getElementById("mixed").?, .click));
    try t.expect(clicked);
    try t.expect(try selected.get());
    try t.expect(!try original.get());
    try t.expectEqual(0, forwarded);
    try doc.dispatch(try doc.inputFor(doc.getElementById("partial").?, .click));
    try t.expect(!try selected.get());
    try t.expectEqual(1, forwarded);

    // Mounted values are snapshots. The body and callback read the live row.
    const input = try doc.inputFor(doc.getElementById("row").?, .click);
    try rows.set(&.{.{ .id = "row", .title = "After" }});
    try rt.executor.runUntilIdle();
    try doc.commit();
    try caption(&doc, "row", "Before");
    try caption(&doc, "body", "After");
    try t.expectEqual(null, changed);
    try doc.dispatch(input);
    try t.expectEqualStrings("After", changed.?);
    try t.expectEqual(2, forwarded);

    instance.deinit();
    if (doc.failure) |err| return err;
    try t.expectEqual(0, rt.stats.effects);
    try t.expectEqual(1, rt.stats.owners);
    try doc.dispatch(input);
    try t.expectEqual(2, forwarded);
}
