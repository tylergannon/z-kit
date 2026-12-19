const std = @import("std");
const Harness = @import("harness.zig").Harness;
test "original host and compiler, later expectations" {
    inline for (.{ .plain, .whole, .dynamic }) |mode| {
        var h = Harness(mode, false).init(std.testing.allocator);
        defer h.deinit();
        try @import("oracle.zig").run(std.testing.allocator, &h);
    }
}
