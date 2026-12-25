//! The Sheets integrator owns the expression variants shared across formula lanes.
const t = @import("../types.zig");

pub const Function = enum {
    SUM,
    AVERAGE,
    MIN,
    MAX,
    COUNT,
    COUNTA,
    ROUND,
    ABS,
    SUMIF,
    COUNTIF,
    IF,
    AND,
    OR,
    NOT,
    IFERROR,
    INDEX,
    MATCH,
    VLOOKUP,
    LEN,
    LEFT,
    RIGHT,
    MID,
    TRIM,
    UPPER,
    LOWER,
    CONCAT,
    DATE,
    YEAR,
    MONTH,
    DAY,
};

pub const Unary = enum { plus, minus, percent };
pub const Binary = enum { add, subtract, multiply, divide, power, concat, eq, ne, lt, le, gt, ge };

/// The parser preserves sheet spelling until binding to a stable ID.
/// A deleted target stays broken even if another sheet takes its name.
pub const Sheet = union(enum) { local, named: []const u8, bound: t.SheetId, deleted };

/// Coordinates are resolved at the source cell. Copy shifts each unlocked axis.
pub const Ref = struct {
    sheet: Sheet = .local,
    cell: t.CellCoord,
    absolute_row: bool = false,
    absolute_col: bool = false,
};

/// Nodes and decoded strings live in the caller's parse arena.
/// Unknown names evaluate to #NAME?. Unimplemented syntax returns error.Unsupported.
pub const Expr = union(enum) {
    literal: t.Value,
    reference: Ref,
    range: struct { first: Ref, last: Ref },
    unary: struct { op: Unary, operand: *const Expr },
    binary: struct { op: Binary, left: *const Expr, right: *const Expr },
    call: struct { function: Function, args: []const *const Expr },
    unknown_name: []const u8,
    unsupported,
};
