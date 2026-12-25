//! Proves text-mode data safety when a field looks like a formula.
const std = @import("std");
const csv = @import("csv.zig");
const t = @import("../types.zig");

test "CSV keeps formula-looking text literal and refuses excess input" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const limits: t.WorkbookLimits = .{ .max_cells = 1, .max_cell_bytes = 4, .max_history_bytes = 0, .max_import_bytes = 4 };
    const table = try csv.decode(arena.allocator(), "=1+2", .{}, limits);
    try std.testing.expectEqualStrings("=1+2", table[0][0].text);
    var buffer: [16]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try csv.encode(&writer, table, .{});
    try std.testing.expectEqualStrings("=1+2", writer.buffered());
    try std.testing.expectError(error.ImportLimit, csv.decode(arena.allocator(), "=1+23", .{}, limits));
}
