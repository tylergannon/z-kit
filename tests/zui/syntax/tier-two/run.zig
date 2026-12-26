//! Mount the generated controls and deliver the events a host would send.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");

fn send(doc: *ui.Document, trace: *component.Trace, id: []const u8, data: ui.events.Data) !void {
    const node = doc.getElementById(id).?;
    const before = trace.calls;
    try doc.dispatch(try doc.inputFor(node, data));
    try t.expectEqual(before + 1, trace.calls);
    try t.expectEqual(node, trace.target);
    try t.expectEqual(@as(ui.events.Kind, data), trace.kind);
}

test "Tier-2 controls distinguish changes, toggles, activation and rejection" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = z.hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    var trace = component.Trace{};
    try component.mount(owner, &doc, root, null, .{ .trace = &trace });
    try doc.commit();

    const grid = doc.getElementById("layout").?;
    try t.expectEqual(2, (try doc.getAttribute(grid, .columns)).?);
    try t.expect((try doc.getAttribute(grid, .equal)).?);
    try t.expectEqual(0.625, (try doc.getAttribute(doc.getElementById("done").?, .fraction)).?);
    try t.expectEqualStrings("Options", (try doc.getAttribute(doc.getElementById("dialog").?, .title)).?);
    try send(&doc, &trace, "dialog", .{ .toggle = true });
    try t.expect(trace.checked);
    try send(&doc, &trace, "enabled", .focus);
    try send(&doc, &trace, "enabled", .{ .toggle = false });
    try t.expect(!trace.checked);

    const units = doc.getElementById("units").?;
    try t.expectEqualStrings("Miles\nKilometres", (try doc.getAttribute(units, .choices)).?);
    try send(&doc, &trace, "units", .{ .change = .{ .index = 1 } });
    try t.expectEqual(1, trace.change.index);
    try t.expectEqual(1, (try doc.getAttribute(units, .selected_index)).?);
    try send(&doc, &trace, "panes", .{ .change = .{ .index = 240 } });
    try t.expectEqual(240, trace.change.index);
    const level = doc.getElementById("level").?;
    try t.expectEqual(-2.5, (try doc.getAttribute(level, .min)).?);
    try send(&doc, &trace, "level", .{ .change = .{ .amount = -1.25 } });
    try t.expectEqual(-1.25, trace.change.amount);
    try t.expectEqual(-1.25, (try doc.getAttribute(level, .amount)).?);
    try send(&doc, &trace, "level", .activate);

    const list = doc.getElementById("results").?;
    try send(&doc, &trace, "two", .{ .change = .{ .selected = true } });
    try t.expectEqual(list, trace.listener);
    try t.expect(trace.change.selected);
    try t.expect(!(try doc.getAttribute(doc.getElementById("one").?, .selected)).?);
    try send(&doc, &trace, "two", .activate);
    try t.expectEqual(list, trace.listener);

    try send(&doc, &trace, "query", .activate);
    try send(&doc, &trace, "query", .reject);
    const search = doc.getElementById("query").?;
    const esc = try doc.inputFor(search, .{ .keydown = .{ .key = .escape } });
    try t.expectEqual(.prevent, doc.answer(&esc));
    const link = doc.getElementById("help").?;
    try t.expectEqualStrings("Read more", try doc.getText((try doc.getFirstChild(link)).?));
    const click = try doc.inputFor(link, .click);
    try t.expectEqual(.prevent, doc.answer(&click));
    owner.deinit();
    try t.expectEqual(.proceed, doc.answer(&click));
    try rt.executor.runUntilIdle();
    try t.expectEqual(0, rt.stats.nodes);
}
