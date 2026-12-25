//! The Sheets integrator owns the workbook vocabulary, including stable sheet IDs and coordinate bounds.
const std = @import("std");

/// IDs survive rename/reorder. The workbook assigns fresh IDs, never positions.
pub const SheetId = enum(u32) { first = 1, _ };

pub const WorkbookLimits = struct {
    pub const rows = 1_000_000;
    pub const columns = 16_384;

    // Policy inputs for whole-action preflight, independent of the address space.
    max_cells: usize,
    max_cell_bytes: usize,
    max_content_bytes: usize, // Total live text and formula bytes across all sheets.
    max_history_bytes: usize,
    max_import_bytes: usize,
};

/// Zero-based. Validate parsed or computed indices before narrowing.
pub const CellCoord = struct {
    row: u32,
    col: u16,

    pub fn init(row: usize, col: usize) error{OutOfBounds}!CellCoord {
        if (row >= WorkbookLimits.rows or col >= WorkbookLimits.columns) return error.OutOfBounds;
        return .{ .row = @intCast(row), .col = @intCast(col) };
    }
};

pub const Address = struct { sheet: SheetId, cell: CellCoord };

/// Inclusive rectangle on one sheet, ordered even for a backwards drag.
pub const Range = struct {
    sheet: SheetId,
    first: CellCoord,
    last: CellCoord,

    pub fn init(sheet: SheetId, a: CellCoord, b: CellCoord) Range {
        return .{
            .sheet = sheet,
            .first = .{ .row = @min(a.row, b.row), .col = @min(a.col, b.col) },
            .last = .{ .row = @max(a.row, b.row), .col = @max(a.col, b.col) },
        };
    }

    pub fn count(self: Range) u64 {
        const rows: u64 = self.last.row - self.first.row + 1;
        return rows * (self.last.col - self.first.col + 1);
    }
};

pub const ErrorCode = enum {
    div_zero,
    value,
    ref,
    name,
    na,
    num,
    cycle,

    pub fn label(self: ErrorCode) []const u8 {
        return switch (self) {
            .div_zero => "#DIV/0!",
            .value => "#VALUE!",
            .ref => "#REF!",
            .name => "#NAME?",
            .na => "#N/A",
            .num => "#NUM!",
            .cycle => "#CYCLE!",
        };
    }

    pub fn explanation(self: ErrorCode) []const u8 {
        return switch (self) {
            .div_zero => "The divisor is zero or the average has no numbers.",
            .value => "A value has the wrong type for this calculation.",
            .ref => "A referenced cell or sheet does not exist.",
            .name => "The formula uses an unknown name or function.",
            .na => "No matching value was found.",
            .num => "A number is outside the valid range for this calculation.",
            .cycle => "This formula depends on itself, directly or through other cells.",
        };
    }
};

/// All slices borrow their producer's storage. Retained edits must copy them.
/// Numbers retain full precision. Percentage and currency are display choices.
pub const Value = union(enum) {
    blank,
    number: f64,
    text: []const u8,
    boolean: bool,
    date: struct { year: i32, month: u8, day: u8 },
    err: struct { code: ErrorCode, origin: ?Address = null },
};

/// Only explicit formula input carries the leading '=' as formula source.
pub const CellContent = union(enum) {
    literal: Value,
    formula: []const u8,
};

pub const NumberFormat = enum { general, decimal, thousands, currency, percent, date, time };

pub const Style = struct {
    bold: bool = false,
    italic: bool = false,
    underline: bool = false,
    text_rgb: ?u24 = null,
    fill_rgb: ?u24 = null,
    alignment: enum { automatic, left, center, right } = .automatic,
    wrap: bool = false,
    borders: packed struct { top: bool = false, right: bool = false, bottom: bool = false, left: bool = false } = .{},
};

pub const Format = struct {
    number: NumberFormat = .general,
    decimals: ?u8 = null,
    currency: ?[3]u8 = null,
    style: Style = .{},
};

pub const Cell = struct {
    content: CellContent = .{ .literal = .blank },
    format: Format = .{},
};

/// One atomic undo step. History owns retained snapshots, including slice data.
pub const EditDelta = struct {
    pub const Change = struct { address: Address, before: Cell, after: Cell };
    changes: []const Change,
    selection_before: Range,
    selection_after: Range,
};

test "the full sheet rectangle fits without truncating either axis or its area" {
    const first = try CellCoord.init(0, 0);
    const last = try CellCoord.init(999_999, 16_383);
    const all = Range.init(.first, last, first);
    try std.testing.expectEqual(first, all.first);
    try std.testing.expectEqual(last, all.last);
    try std.testing.expectEqual(16_384_000_000, all.count());
    try std.testing.expectError(error.OutOfBounds, CellCoord.init(1_000_000, 0));
    try std.testing.expectError(error.OutOfBounds, CellCoord.init(0, 16_384));
}

test "each error has a display label and a separate explanation" {
    const labels = [_][]const u8{ "#DIV/0!", "#VALUE!", "#REF!", "#NAME?", "#N/A", "#NUM!", "#CYCLE!" };
    for (std.enums.values(ErrorCode), labels) |code, label| {
        try std.testing.expectEqualStrings(label, code.label());
        try std.testing.expect(code.explanation().len > label.len);
    }
}
