const std = @import("std");
const t = std.testing;
const ui = @import("z_kit").native;
const g = @import("reactive_graph");
const z = @import("zui_rt");
const component = @import("component");

test "a generated window mounts directly, updates and handles close" {
    try t.checkAllAllocationFailures(t.allocator, exercise, .{});
}

fn exercise(allocator: std.mem.Allocator) !void {
    var rt = g.Runtime.init(allocator);
    defer rt.deinit();
    var doc = ui.Document.init(allocator);
    defer doc.deinit();
    doc.hooks = z.hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const title = try g.RwSignal([]const u8).new(owner, "Editor");
    const open = try g.RwSignal(bool).new(owner, true);
    const instance = try owner.child();
    try component.mountRoot(instance, &doc, .{ .title = title.split()[0], .open = open });
    try doc.commit();

    const window = doc.getElementById("main").?;
    try t.expectEqual(ui.Element.window, try doc.getElement(window));
    try t.expectEqual(null, try doc.getParent(window));
    try t.expectEqual(800, (try doc.getAttribute(window, .width)).?);
    try t.expectEqual(600, (try doc.getAttribute(window, .height)).?);
    const bar = doc.getElementById("bar").?;
    try t.expectEqual(bar, (try doc.getFirstChild(window)).?);
    try t.expectEqual(ui.Element.header, try doc.getElement(bar));
    try t.expectEqual(doc.getElementById("content").?, (try doc.getNextSibling(bar)).?);
    const label = (try doc.getFirstChild(bar)).?;
    const text = (try doc.getFirstChild(label)).?;
    try t.expectEqualStrings("Editor", try doc.getText(text));
    try title.set("Notes");
    try z.settle(&rt);
    try doc.commitPending();
    try t.expectEqualStrings("Notes", (try doc.getAttribute(window, .title)).?);
    try t.expectEqualStrings("Notes", try doc.getText(text));
    try doc.dispatch(try doc.inputFor(window, .{ .toggle = false }));
    try t.expect(!try open.getUntracked());
    try t.expect(!(try doc.getAttribute(window, .open)).?);
    instance.deinit();
    try t.expectEqual(0, rt.stats.effects);
}

test "a rejected second root rolls back and the same component mounts as a dialog" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const title = try g.RwSignal([]const u8).new(owner, "Settings");
    const props: component.Props = .{ .title = title.split()[0], .open = try .new(owner, true) };
    const root = try doc.createElement(.column);
    try doc.mount(root);
    const anchor = try doc.createComment("end");
    try doc.insert(root, anchor, null);
    const rejected = try owner.child();
    try t.expectError(error.InvalidRoot, component.mountRoot(rejected, &doc, props));
    try t.expect(rejected.isDisposed());
    try t.expectEqual(0, rt.stats.effects);
    try t.expectEqual(2, doc.storage().live);
    try t.expectEqual(null, doc.getElementById("main"));
    try component.mount(try owner.child(), &doc, root, anchor, props);
    try doc.commit();
    const dialog = doc.getElementById("main").?;
    try t.expectEqual(root, (try doc.getParent(dialog)).?);
    try t.expectEqual(anchor, (try doc.getNextSibling(dialog)).?);
}
