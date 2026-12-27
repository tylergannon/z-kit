//! Exercises generated group choices through live rows and a rejecting callback.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const z = @import("zui_rt");
const component = @import("component");
const Theme = component.Theme;

const Model = struct {
    theme: g.RwSignal(Theme),
    writes: usize = 0,

    fn choose(self: *Model, next: Theme) !void {
        self.writes += 1;
        if (next == .light) return error.BindingRejected;
        try self.theme.set(next);
    }
};

test "live choices follow a keyed row through replacement, selection and removal" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = z.hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    var model = Model{ .theme = try g.RwSignal(Theme).new(owner, .dark) };
    const sink = try z.Callback(Theme).init(owner, &model, Model.choose);
    const rows = try g.RwSignal([]const component.Row).new(owner, &.{.{ .id = "custom", .theme = .system }});
    const override = try g.RwSignal(?Theme).new(owner, null);
    const instance = try owner.child();
    try component.mount(instance, &doc, root, null, .{
        .theme = z.Bound(Theme).fromSignal(model.theme.split()[0], sink),
        .rows = rows.split()[0],
        .override = override.split()[0],
    });
    try doc.commit();
    const dark = doc.getElementById("dark").?;
    const light = doc.getElementById("light").?;
    const custom = doc.getElementById("custom").?;
    const pick = try doc.inputFor(custom, .{ .toggle = true });
    try t.expect((try doc.getAttribute(dark, .checked)).?);
    try t.expect(!(try doc.getAttribute(light, .checked)).?);
    try doc.dispatch(try doc.inputFor(dark, .{ .toggle = false }));
    try t.expect((try doc.getAttribute(dark, .checked)).?);
    try t.expectEqual(0, model.writes);
    try doc.dispatch(try doc.inputFor(light, .{ .toggle = true }));
    try t.expectEqual(1, model.writes);
    try t.expectEqual(Theme.dark, try model.theme.getUntracked());
    try t.expect((try doc.getAttribute(dark, .checked)).?);
    try t.expect(!(try doc.getAttribute(light, .checked)).?);

    // An off event must never select the old option, even before settling.
    try model.theme.set(.system);
    try doc.dispatch(try doc.inputFor(dark, .{ .toggle = false }));
    try t.expectEqual(1, model.writes);
    try t.expect(!(try doc.getAttribute(dark, .checked)).?);
    try t.expect((try doc.getAttribute(custom, .checked)).?);
    // The snippet argument is itself live, independent of the keyed list.
    try override.set(.sepia);
    try z.settle(&rt);
    try doc.commitPending();
    try t.expect(!(try doc.getAttribute(custom, .checked)).?);
    try override.set(null);
    try z.settle(&rt);
    try doc.commitPending();
    try t.expect((try doc.getAttribute(custom, .checked)).?);

    // Moving the same key changes its choice through the captured index.
    try rows.set(&.{
        .{ .id = "other", .theme = .system },
        .{ .id = "custom", .theme = .system },
    });
    try z.settle(&rt);
    try doc.commitPending();
    try t.expectEqual(custom, doc.getElementById("custom").?);
    try t.expect(!(try doc.getAttribute(custom, .checked)).?);
    try t.expect((try doc.getAttribute(doc.getElementById("other").?, .checked)).?);
    try rows.set(&.{.{ .id = "custom", .theme = .system }});
    try z.settle(&rt);
    try doc.commitPending();
    try t.expect((try doc.getAttribute(custom, .checked)).?);

    try rows.set(&.{.{ .id = "custom", .theme = .sepia }});
    try z.settle(&rt);
    try doc.commitPending();
    try t.expectEqual(custom, doc.getElementById("custom").?);
    try t.expect(!(try doc.getAttribute(custom, .checked)).?);
    try doc.dispatch(pick);
    try t.expectEqual(Theme.sepia, try model.theme.getUntracked());
    try t.expect((try doc.getAttribute(custom, .checked)).?);
    try doc.dispatch(pick);
    try t.expectEqual(2, model.writes);

    try rows.set(&.{});
    try z.settle(&rt);
    try doc.commitPending();
    try t.expectError(error.StaleNode, doc.getNodeType(custom));
    try doc.dispatch(pick);
    try t.expectEqual(Theme.sepia, try model.theme.getUntracked());
    try t.expectEqual(2, model.writes);
    instance.deinit();
    try t.expectEqual(0, rt.stats.effects);
}
