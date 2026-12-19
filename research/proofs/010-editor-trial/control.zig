//! Executable comparison with no AST tool, generated module or compiler plugin.
const std = @import("std");
const Harness = @import("harness.zig").Harness;
test "untransformed Zig view passes the same independent oracle" {
    var h = Harness(.plain, false).init(std.testing.allocator);
    defer h.deinit();
    try @import("oracle.zig").run(std.testing.allocator, &h);
}
