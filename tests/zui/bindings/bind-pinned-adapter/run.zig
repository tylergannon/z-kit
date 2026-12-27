//! Checks that a scalar binding borrows the adapter from pinned component state.
const t = @import("std").testing;
const g = @import("reactive_graph");
const ui = @import("z_kit").native;
const component = @import("component");

test "the initial read receives the adapter from the mounted component" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = ui.Document.init(t.allocator);
    defer doc.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    var expected: usize = 0;
    var actual: usize = 0;
    const amount = try g.RwSignal(f64).new(owner, 3);
    try component.mount(owner, &doc, root, null, .{
        .adapter = .{ .amount = amount, .actual = &actual },
        .expected = &expected,
    });
    try t.expect(expected != 0);
    try t.expectEqual(expected, actual);
}
