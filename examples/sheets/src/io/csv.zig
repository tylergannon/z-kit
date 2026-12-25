//! Owns delimited text conversion when importing or exporting a rectangular table.
const std = @import("std");
const t = @import("../types.zig");

pub const Options = struct {
    delimiter: u8 = ',',
    decimal_separator: u8 = '.',
    header: bool = false,
    mode: enum { text, infer } = .text,
};

/// Rows borrow the import arena. Only values cross this boundary, never formulas.
pub const Table = []const []const t.Value;

pub fn decode(arena: std.mem.Allocator, bytes: []const u8, options: Options, limits: t.WorkbookLimits) !Table {
    if (bytes.len > limits.max_import_bytes) return error.ImportLimit;
    if (options.mode != .text or options.header) return error.Unsupported;
    if (bytes.len == 0) return &.{};
    if (std.mem.indexOfAny(u8, bytes, &.{ options.delimiter, '"', '\r', '\n' }) != null) return error.Unsupported;
    if (bytes.len > limits.max_cell_bytes or limits.max_cells == 0) return error.CellLimit;
    if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
    const rows = try arena.alloc([]const t.Value, 1);
    const row = try arena.alloc(t.Value, 1);
    row[0] = .{ .text = try arena.dupe(u8, bytes) };
    rows[0] = row;
    return rows;
}

pub fn encode(writer: *std.Io.Writer, table: Table, options: Options) !void {
    if (table.len == 0) return;
    if (options.header or table.len != 1 or table[0].len != 1 or table[0][0] != .text) return error.Unsupported;
    const text = table[0][0].text;
    if (text.len == 0 or std.mem.indexOfAny(u8, text, &.{ options.delimiter, '"', '\r', '\n' }) != null) return error.Unsupported;
    try writer.writeAll(text);
}
