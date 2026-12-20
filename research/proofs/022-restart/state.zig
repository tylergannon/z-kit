const std = @import("std");

pub const count = 10_000;

// Only the fixture's fields. Strings are borrowed from the process arguments.
// GTK cursor offsets count characters, not bytes.
pub const State = struct {
    query: [:0]const u8,
    selected: u32,
    draft: [:0]const u8,
    cursor: c_int,
    scroll: u32,

    pub fn read(args: []const [:0]const u8) !State {
        if (args.len != 5) return error.BadSnapshot;
        const id = try std.fmt.parseInt(u32, args[1], 10);
        const cursor = try std.fmt.parseInt(u32, args[3], 10);
        if (id >= count or cursor > try std.unicode.utf8CountCodepoints(args[2])) return error.BadSnapshot;
        return .{
            .query = args[0],
            .selected = id,
            .draft = args[2],
            .cursor = @intCast(cursor),
            .scroll = try std.fmt.parseInt(u32, args[4], 10),
        };
    }
};

pub fn title(buf: *[32]u8, id: u32) [:0]const u8 {
    return std.mem.printSentinel(buf, "{s} {d}", .{ if (id % 10 == 0) @as([]const u8, "pear") else "plum", id }, 0) catch unreachable;
}

test "a character offset and a selected key are independent of UTF-8 bytes and row position" {
    const s = try State.read(&.{ "pear", "500", "café", "4", "1000" });
    try std.testing.expectEqual(4, s.cursor);
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("pear 500", title(&buf, s.selected));
    try std.testing.expectError(error.BadSnapshot, State.read(&.{ "pear", "500", "café", "5", "1000" }));
    try std.testing.expectError(error.BadSnapshot, State.read(&.{ "pear", "10000", "", "0", "0" }));
    try std.testing.expectError(error.BadSnapshot, State.read(&.{}));
}
