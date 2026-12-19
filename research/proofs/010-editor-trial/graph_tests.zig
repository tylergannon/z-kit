const std = @import("std");
const d = @import("domain");
const views = @import("views");
const expect = std.testing.expect;
const expectEqualStrings = std.testing.expectEqualStrings;

test "blocker follows the current graph" {
    var nodes = [_]d.Node{
        .{ .id = 1, .open = true, .dependencies = &.{ 99, 2, 3 } },
        .{ .id = 2, .dependencies = &.{ 1, 4 } },
        .{ .id = 3, .dependencies = &.{ 4, 5 } },
        .{ .id = 4, .dependencies = &.{ 2, 6 } },
        .{ .id = 5, .open = true, .title = "waiting" },
        .{ .id = 6, .open = true, .title = "farther" },
    };
    const issue: d.Issue = .{ .id = 1 };
    var ctx: d.Context = .{ .nodes = &nodes };
    try expect(d.visible(&issue, &ctx));
    try expect(!d.visible(&.{ .id = 1, .hidden = true }, &ctx));
    try expectEqualStrings("waiting", views.blocker(&issue, &ctx).?);

    nodes[5].title = "waiting";
    nodes[2].dependencies = &.{ 4, 6 };
    try expectEqualStrings("waiting", views.blocker(&issue, &ctx).?);
    nodes[4].title = "old witness";
    try expectEqualStrings("waiting", views.blocker(&issue, &ctx).?);

    nodes[5].title = "";
    std.mem.reverse(d.Node, &nodes);
    try expectEqualStrings("", views.blocker(&issue, &ctx).?);
    ctx.nodes = nodes[1..]; // Delete node 6, leaving its incoming edges.
    try expect(views.blocker(&issue, &ctx) == null);
    ctx.nodes = nodes[1 .. nodes.len - 1]; // Delete the root.
    try expect(!d.visible(&issue, &ctx));
    try expect(views.blocker(&issue, &ctx) == null);
}
