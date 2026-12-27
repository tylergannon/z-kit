//! Proves evaluation changes from hand-built expressions without importing the parser.
const std = @import("std");
const ast = @import("ast.zig");
const eval = @import("eval.zig");
const reducer = @import("reduce.zig");
const reduce = reducer.reduce;
const t = @import("../types.zig");

const testing = std.testing;

fn num(x: f64) t.Value {
    return .{ .number = x };
}

fn str(text: []const u8) t.Value {
    return .{ .text = text };
}

fn day(year: i32, month: u8, d: u8) t.Value {
    return .{ .date = .{ .year = year, .month = month, .day = d } };
}

fn bad(code: t.ErrorCode) t.Value {
    return .{ .err = .{ .code = code } };
}

const yes: t.Value = .{ .boolean = true };
const no: t.Value = .{ .boolean = false };

/// A small sheet held as rows, with a log of every cell a formula read.
/// The formula sits at row 900, column 90.
const Sheet = struct {
    arena: std.heap.ArenaAllocator,
    rows: []const []const t.Value,
    reads: std.ArrayList(t.CellCoord) = .empty,

    const home: t.Address = .{ .sheet = .first, .cell = .{ .row = 900, .col = 90 } };

    fn init(rows: []const []const t.Value) Sheet {
        return .{ .arena = .init(testing.allocator), .rows = rows };
    }

    fn deinit(self: *Sheet) void {
        self.arena.deinit();
    }

    fn read(ptr: *anyopaque, address: t.Address) !t.Value {
        const self: *Sheet = @ptrCast(@alignCast(ptr));
        try self.reads.append(self.arena.allocator(), address.cell);
        if (address.cell.row >= self.rows.len) return .blank;
        const row = self.rows[address.cell.row];
        return if (address.cell.col < row.len) row[address.cell.col] else .blank;
    }

    fn eval(self: *Sheet, expr: *const ast.Expr) !t.Value {
        self.reads.clearRetainingCapacity();
        return evaluate(.{ .arena = self.arena.allocator(), .current = home, .data = self, .read = read }, expr);
    }

    fn node(self: *Sheet, expr: ast.Expr) *const ast.Expr {
        const out = self.arena.allocator().create(ast.Expr) catch @panic("out of memory");
        out.* = expr;
        return out;
    }

    fn lit(self: *Sheet, value: t.Value) *const ast.Expr {
        return self.node(.{ .literal = value });
    }

    fn cell(self: *Sheet, row: u32, col: u16) *const ast.Expr {
        return self.node(.{ .reference = .{ .cell = .{ .row = row, .col = col } } });
    }

    fn area(self: *Sheet, row: u32, col: u16, last_row: u32, last_col: u16) *const ast.Expr {
        return self.node(.{ .range = .{
            .first = .{ .cell = .{ .row = row, .col = col } },
            .last = .{ .cell = .{ .row = last_row, .col = last_col } },
        } });
    }

    fn un(self: *Sheet, op: ast.Unary, operand: *const ast.Expr) *const ast.Expr {
        return self.node(.{ .unary = .{ .op = op, .operand = operand } });
    }

    fn bin(self: *Sheet, op: ast.Binary, left: *const ast.Expr, right: *const ast.Expr) *const ast.Expr {
        return self.node(.{ .binary = .{ .op = op, .left = left, .right = right } });
    }

    fn fun(self: *Sheet, function: ast.Function, args: []const *const ast.Expr) *const ast.Expr {
        const kept = self.arena.allocator().dupe(*const ast.Expr, args) catch @panic("out of memory");
        return self.node(.{ .call = .{ .function = function, .args = kept } });
    }

    /// Arguments are *const ast.Expr or t.Value.
    fn expect(self: *Sheet, wanted: t.Value, function: ast.Function, args: anytype) !void {
        var list: [args.len]*const ast.Expr = undefined;
        inline for (args, 0..) |arg, i| list[i] = if (@TypeOf(arg) == t.Value) self.lit(arg) else arg;
        try self.expectExpr(wanted, self.fun(function, &list));
    }

    fn expectBin(self: *Sheet, wanted: t.Value, op: ast.Binary, a: t.Value, b: t.Value) !void {
        try self.expectExpr(wanted, self.bin(op, self.lit(a), self.lit(b)));
    }

    fn expectExpr(self: *Sheet, wanted: t.Value, expr: *const ast.Expr) !void {
        const got = try self.eval(expr);
        // An expected error without an origin must come from the formula itself.
        const full = if (wanted == .err and wanted.err.origin == null) from(wanted.err.code, home.cell) else wanted;
        try testing.expectEqualDeep(full, got);
    }

    fn wasRead(self: *Sheet, row: u32, col: u16) bool {
        for (self.reads.items) |at| if (at.row == row and at.col == col) return true;
        return false;
    }
};

const evaluate = eval.evaluate;

fn from(code: t.ErrorCode, cell: t.CellCoord) t.Value {
    return .{ .err = .{ .code = code, .origin = .{ .sheet = .first, .cell = cell } } };
}

const every_error = std.enums.values(t.ErrorCode);

test "a bound reference reads from its sheet and a deleted one reports REF" {
    const Reader = struct {
        fn read(ptr: *anyopaque, address: t.Address) !t.Value {
            const target: *t.Address = @ptrCast(@alignCast(ptr));
            target.* = address;
            return .{ .number = 4 };
        }
    };
    var target: t.Address = undefined;
    const other: t.SheetId = @fromBackingInt(@intCast(2));
    const cell = try t.CellCoord.init(2, 3);
    const ctx: eval.Context = .{
        .arena = std.testing.allocator,
        .current = .{ .sheet = .first, .cell = cell },
        .data = &target,
        .read = Reader.read,
    };
    const result = try eval.evaluate(ctx, &.{ .reference = .{ .sheet = .{ .bound = other }, .cell = cell, .absolute_col = true } });
    try std.testing.expectEqual(4, result.number);
    try std.testing.expectEqual(t.Address{ .sheet = other, .cell = cell }, target);
    const missing = try eval.evaluate(ctx, &.{ .reference = .{ .sheet = .deleted, .cell = cell } });
    try std.testing.expectEqual(.ref, missing.err.code);
    try std.testing.expectError(error.Unsupported, eval.evaluate(ctx, &.unsupported));
}

test "empty ranges distinguish SUM from AVERAGE" {
    try std.testing.expectEqual(0, (try reduce(.SUM, &.{})).number);
    try std.testing.expectEqual(.div_zero, (try reduce(.AVERAGE, &.{})).err.code);
}

test "arithmetic converts blanks, numeric text, booleans and nothing else" {
    var s = Sheet.init(&.{});
    defer s.deinit();
    try s.expectBin(num(5), .add, .blank, num(5));
    try s.expectBin(num(-1498.5), .add, str(" -1.5e3 "), num(1.5));
    try s.expectBin(num(0.5), .multiply, str(".5"), yes);
    for ([_][]const u8{ "", " ", "abc", "1,5", "1_000", "0x10", "inf", "nan", "1.2.3", "1e", "e5", "--1", ".", "2026-02-30" }) |text| {
        try s.expectBin(bad(.value), .add, str(text), num(1));
    }
    try s.expectBin(bad(.num), .add, str("1e999"), num(1));
    try s.expectBin(num(8), .power, num(2), num(3));
    try s.expectBin(num(1), .power, num(0), num(0));
    try s.expectBin(bad(.div_zero), .power, num(0), num(-1));
    try s.expectBin(bad(.num), .power, num(-8), num(0.5));
    try s.expectBin(bad(.div_zero), .divide, num(1), .blank);
    try s.expectBin(bad(.num), .multiply, num(1e200), num(1e200));
    try s.expectExpr(num(0.1), s.un(.percent, s.lit(num(10))));
    try s.expectExpr(num(-3), s.un(.minus, s.lit(str("3"))));
    try s.expectExpr(num(3), s.un(.plus, s.lit(str("3"))));
    const zero = try s.eval(s.un(.minus, s.lit(num(0))));
    try testing.expect(!std.math.signbit(zero.number));
    try s.expectExpr(bad(.num), s.lit(num(std.math.inf(f64))));
    try s.expectExpr(bad(.name), s.node(.{ .unknown_name = "SUMM" }));
}

test "A1+1 and A1*B1 evaluate without allocating" {
    var s = Sheet.init(&.{&.{ num(3), num(4) }});
    defer s.deinit();
    try s.reads.ensureTotalCapacity(s.arena.allocator(), 2);
    const a1 = s.cell(0, 0);
    const add = s.bin(.add, a1, s.lit(num(1)));
    const multiply = s.bin(.multiply, a1, s.cell(0, 1));

    var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    const ctx: eval.Context = .{ .arena = failing.allocator(), .current = Sheet.home, .data = &s, .read = Sheet.read };
    try expectSame(num(4), try evaluate(ctx, add));
    s.reads.clearRetainingCapacity();
    try expectSame(num(12), try evaluate(ctx, multiply));
    try testing.expectEqual(0, failing.allocated_bytes);
    try testing.expect(!failing.has_induced_failure);
}

test "single binary expressions and left-deep chains read in order and keep the first error's origin" {
    const cells: [3]t.CellCoord = .{ .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 }, .{ .row = 0, .col = 2 } };
    const inherited = from(.na, .{ .row = 7, .col = 8 });
    const cases = [_]struct {
        row: [3]t.Value,
        single_result: t.Value,
        chain_result: t.Value,
    }{
        .{ .row = .{ num(12), num(3), num(2) }, .single_result = num(4), .chain_result = num(2) },
        .{ .row = .{ bad(.ref), inherited, num(2) }, .single_result = from(.ref, cells[0]), .chain_result = from(.ref, cells[0]) },
        .{ .row = .{ num(12), inherited, num(2) }, .single_result = inherited, .chain_result = inherited },
        .{ .row = .{ num(12), num(0), inherited }, .single_result = bad(.div_zero), .chain_result = bad(.div_zero) },
    };
    var row = cases[0].row;
    var s = Sheet.init(&.{&row});
    defer s.deinit();
    const single = s.bin(.divide, s.cell(0, 0), s.cell(0, 1));
    const chain = s.bin(.subtract, single, s.cell(0, 2));
    for (cases) |case| {
        row = case.row;
        try s.expectExpr(case.single_result, single);
        try testing.expectEqualSlices(t.CellCoord, cells[0..2], s.reads.items);
        try s.expectExpr(case.chain_result, chain);
        try testing.expectEqualSlices(t.CellCoord, &cells, s.reads.items);
    }
}

test "text join writes numbers with 15 digits and dates as ISO" {
    var s = Sheet.init(&.{});
    defer s.deinit();
    const cases = [_]struct { t.Value, []const u8 }{
        .{ num(0.1 + 0.2), "0.3" },                      .{ num(-0.0), "0" },                     .{ num(1200), "1200" },
        .{ num(-12.5), "-12.5" },                        .{ num(1e20), "100000000000000000000" }, .{ num(1e21), "1E+21" },
        .{ num(-1.25e-10), "-1.25E-10" },                .{ num(0.00001), "0.00001" },            .{ num(1.5e300), "1.5E+300" },
        .{ num(999999999999999.9), "1000000000000000" }, .{ yes, "TRUE" },                        .{ .blank, "" },
        .{ day(2026, 3, 1), "2026-03-01" },
    };
    for (cases) |case| try s.expectBin(str(case[1]), .concat, case[0], str(""));
    try s.expectBin(str("né"), .concat, str("n"), str("é"));
}

test "comparison orders kinds, ignores case and reads ISO text beside a date" {
    var s = Sheet.init(&.{});
    defer s.deinit();
    try s.expectBin(yes, .eq, str("Éa"), str("éA"));
    try s.expectBin(no, .eq, str("5"), num(5));
    try s.expectBin(yes, .lt, num(1e9), str("a"));
    try s.expectBin(yes, .lt, str("z"), no);
    try s.expectBin(yes, .gt, yes, no);
    try s.expectBin(yes, .lt, str("ab"), str("abc"));
    try s.expectBin(yes, .eq, .blank, num(0));
    try s.expectBin(yes, .eq, str(""), .blank);
    try s.expectBin(yes, .eq, .blank, no);
    try s.expectBin(yes, .eq, .blank, .blank);
    try s.expectBin(yes, .ge, num(2), num(2));
    try s.expectBin(yes, .le, num(2), num(2));
    try s.expectBin(yes, .ne, num(2), num(3));
    try s.expectBin(yes, .gt, day(2026, 3, 2), str("2026-03-01"));
    try s.expectBin(yes, .eq, str("2026-03-01"), day(2026, 3, 1));
}

test "range aggregates skip blanks and text and convert direct arguments" {
    var s = Sheet.init(&.{
        &.{ num(4), str("7"), .blank },
        &.{ yes, num(-1), str("x") },
        &.{ .blank, str(""), .blank },
        &.{ bad(.na), num(2) },
    });
    defer s.deinit();
    const mixed = s.area(0, 0, 1, 2);
    try s.expect(num(3), .SUM, .{mixed});
    try s.expect(num(1.5), .AVERAGE, .{mixed});
    try s.expect(num(-1), .MIN, .{mixed});
    try s.expect(num(4), .MAX, .{mixed});
    try s.expect(num(2), .COUNT, .{mixed});
    try s.expect(num(5), .COUNTA, .{mixed});
    // Backwards corners and a single reference follow the same rules.
    try s.expect(num(3), .SUM, .{s.area(1, 2, 0, 0)});
    try s.expect(num(0), .SUM, .{s.cell(0, 1)});
    try s.expect(num(9), .SUM, .{ mixed, str("5"), yes });
    try s.expect(bad(.value), .SUM, .{ mixed, str("five") });
    try s.expect(num(3), .COUNT, .{ mixed, str("5"), str("five") });

    const nothing = s.area(2, 0, 2, 2);
    try s.expect(num(0), .SUM, .{nothing});
    try s.expect(bad(.div_zero), .AVERAGE, .{nothing});
    try s.expect(num(0), .MIN, .{nothing});
    try s.expect(num(0), .MAX, .{nothing});
    try s.expect(num(0), .COUNT, .{nothing});
    try s.expect(num(1), .COUNTA, .{nothing}); // Empty text is not blank.

    const with_error = s.area(0, 0, 3, 1);
    try s.expect(num(3), .COUNT, .{with_error});
    try s.expect(num(7), .COUNTA, .{with_error});
    try s.expect(from(.na, .{ .row = 3, .col = 0 }), .SUM, .{with_error});
}

test "the first error in row-major order wins and the rest is still read" {
    var s = Sheet.init(&.{
        &.{ num(1), num(std.math.nan(f64)) },
        &.{ bad(.ref), bad(.cycle) },
    });
    defer s.deinit();
    const range = s.area(0, 0, 1, 1);
    for ([_]ast.Function{ .SUM, .AVERAGE, .MIN, .MAX }) |function| {
        try s.expect(from(.num, .{ .row = 0, .col = 1 }), function, .{range});
        try testing.expect(s.wasRead(1, 1));
    }
    try s.expect(from(.ref, .{ .row = 1, .col = 0 }), .SUM, .{ s.cell(1, 0), str("x") });
    try s.expect(bad(.value), .SUM, .{ str("x"), s.cell(1, 0) });
    try s.expectExpr(from(.ref, .{ .row = 1, .col = 0 }), s.bin(.add, s.cell(1, 0), s.cell(1, 1)));
    try testing.expect(s.wasRead(1, 1));
}

test "an error keeps the origin it was read with" {
    const deep = from(.div_zero, .{ .row = 77, .col = 7 });
    var s = Sheet.init(&.{&.{deep}});
    defer s.deinit();
    try s.expectExpr(deep, s.bin(.multiply, s.cell(0, 0), s.lit(num(2))));
    try s.expect(deep, .LEN, .{s.cell(0, 0)});
    try s.expect(deep, .MAX, .{s.area(0, 0, 4, 0)});
}

test "IF reads only the branch it takes" {
    var s = Sheet.init(&.{&.{ num(1), num(0), bad(.div_zero) }});
    defer s.deinit();
    try s.expect(num(10), .IF, .{ s.cell(0, 0), num(10), s.cell(0, 2) });
    try testing.expect(!s.wasRead(0, 2));
    try s.expect(num(20), .IF, .{ s.cell(0, 1), s.cell(0, 2), num(20) });
    try testing.expect(!s.wasRead(0, 2));
    try testing.expectEqual(1, s.reads.items.len);
    try s.expect(num(1), .IF, .{ yes, num(1), s.node(.unsupported) });
    try s.expect(no, .IF, .{ no, num(1) });
    try s.expect(num(1), .IF, .{ str("true"), num(1), num(2) });
    try s.expect(bad(.value), .IF, .{ str("maybe"), num(1), num(2) });
    // An error condition takes neither branch.
    try s.expect(from(.div_zero, .{ .row = 0, .col = 2 }), .IF, .{ s.cell(0, 2), s.cell(0, 0), s.cell(0, 1) });
    try testing.expectEqual(1, s.reads.items.len);
    // The chosen branch can be a range.
    try s.expect(num(1), .SUM, .{s.fun(.IF, &.{ s.lit(yes), s.area(0, 0, 0, 1), s.area(0, 2, 0, 2) })});
}

test "IFERROR catches every error except CYCLE and reads its fallback only then" {
    var s = Sheet.init(&.{&.{num(9)}});
    defer s.deinit();
    for (every_error) |code| {
        const wanted = if (code == .cycle) bad(.cycle) else num(9);
        try s.expect(wanted, .IFERROR, .{ bad(code), s.cell(0, 0) });
        try testing.expectEqual(code != .cycle, s.wasRead(0, 0));
    }
    try s.expect(num(3), .IFERROR, .{ num(3), s.cell(0, 0) });
    try testing.expect(!s.wasRead(0, 0));
    try s.expect(num(9), .IFERROR, .{ s.bin(.divide, s.lit(num(1)), s.lit(num(0))), s.cell(0, 0) });
    try s.expect(num(9), .IFERROR, .{ s.node(.{ .unknown_name = "x" }), s.cell(0, 0) });
    try testing.expectError(error.Unsupported, s.eval(s.fun(.IFERROR, &.{ s.node(.unsupported), s.lit(num(1)) })));
}

test "AND, OR and NOT" {
    var s = Sheet.init(&.{&.{ yes, str("no"), .blank, num(0), bad(.na) }});
    defer s.deinit();
    try s.expect(yes, .AND, .{s.area(0, 0, 0, 2)});
    try s.expect(no, .AND, .{s.area(0, 0, 0, 3)});
    try s.expect(yes, .OR, .{s.area(0, 0, 0, 3)});
    try s.expect(no, .OR, .{ no, num(0) });
    try s.expect(bad(.value), .AND, .{s.area(0, 1, 0, 2)});
    try s.expect(bad(.value), .OR, .{ yes, str("no") });
    try s.expect(from(.na, .{ .row = 0, .col = 4 }), .OR, .{ yes, s.cell(0, 4) });
    try s.expect(no, .NOT, .{num(2)});
    try s.expect(yes, .NOT, .{@as(t.Value, .blank)});
}

test "ROUND decides halves on the written digits, away from zero" {
    var s = Sheet.init(&.{});
    defer s.deinit();
    const cases = [_][3]f64{
        .{ 2.675, 2, 2.68 },  .{ 1.005, 2, 1.01 }, .{ -2.5, 0, -3 },                           .{ 2.4, 0, 2 },
        .{ 1250, -2, 1300 },  .{ 49, -2, 0 },      .{ 50, -2, 100 },                           .{ 0.4999, 0, 0 },
        .{ 9.995, 2, 10 },    .{ 1.5, 400, 1.5 },  .{ 1.5, -400, 0 },                          .{ 0, 3, 0 },
        .{ 1e300, 2, 1e300 }, .{ 2.55, 1.9, 2.6 }, .{ 1234567890123456, 0, 1234567890123456 },
    };
    for (cases) |case| try s.expect(num(case[2]), .ROUND, .{ num(case[0]), num(case[1]) });
    try s.expect(num(3), .ROUND, .{num(2.5)});
    try s.expect(bad(.num), .ROUND, .{ num(1.7e308), num(-308) });
    try s.expect(num(2), .ABS, .{str("-2")});
}

test "SUMIF and COUNTIF criteria" {
    var s = Sheet.init(&.{
        &.{ num(5), num(1) },
        &.{ str("Pear"), num(2) },
        &.{ str("00123"), num(4) },
        &.{ yes, num(8) },
        &.{ .blank, num(16) },
        &.{ bad(.na), num(32) },
        &.{ day(2026, 3, 1), num(64) },
        &.{ num(123), num(128) },
        &.{ str("p*"), num(256) },
    });
    defer s.deinit();
    const keys = s.area(0, 0, 8, 0);
    const amounts = s.area(0, 1, 8, 1);
    const cases = [_]struct { t.Value, f64 }{
        .{ num(5), 1 },              .{ str("5"), 1 },         .{ str("=5"), 1 },
        .{ str("pear"), 2 },         .{ str("p*"), 256 },      .{ str("00123"), 4 + 128 },
        .{ yes, 8 },                 .{ str("TRUE"), 8 },      .{ str("="), 16 },
        .{ str(""), 16 },            .{ str("<>"), 511 - 16 }, .{ str("<>5"), 511 - 1 },
        .{ str("<>pear"), 511 - 2 }, .{ str(">5"), 64 + 128 }, .{ str(">= 5"), 1 + 64 + 128 },
        .{ str("<=5"), 1 },          .{ str("<5"), 0 },        .{ str(">=2026-03-01"), 64 },
        .{ day(2026, 3, 1), 64 },    .{ str(">o"), 2 + 256 },  .{ str(">"), 0 },
        .{ .blank, 0 },
    };
    for (cases) |case| {
        try s.expect(num(case[1]), .SUMIF, .{ keys, case[0], amounts });
        const count: f64 = @floatFromInt(@popCount(@as(u32, @trunc(case[1]))));
        try s.expect(num(count), .COUNTIF, .{ keys, case[0] });
    }
    try s.expect(num(128), .SUMIF, .{ s.area(7, 0, 8, 0), str(">5"), s.cell(7, 1) });
    try s.expect(num(128), .SUMIF, .{ s.area(0, 1, 8, 1), num(128) });
    // An error differs from any criterion and equals none.
    try s.expect(num(1), .COUNTIF, .{ s.cell(5, 0), str("<>0") });
    try s.expect(num(0), .COUNTIF, .{ s.cell(5, 0), str("=0") });
    try s.expect(bad(.value), .COUNTIF, .{ num(5), num(5) });
    try s.expect(from(.na, .{ .row = 5, .col = 0 }), .COUNTIF, .{ keys, s.cell(5, 0) });
    try s.expect(bad(.ref), .SUMIF, .{ keys, num(5), s.cell(999_999, 0) });
    // Only matching sum cells are read, and their errors flow.
    try s.expect(from(.na, .{ .row = 5, .col = 0 }), .SUMIF, .{ amounts, num(32), keys });
    try s.expect(num(5), .SUMIF, .{ amounts, num(1), keys });
    try testing.expect(!s.wasRead(5, 0));
}

test "INDEX picks one cell, a whole row or column, or REF" {
    var s = Sheet.init(&.{ &.{ num(1), num(2), num(3) }, &.{ num(4), num(5), bad(.na) } });
    defer s.deinit();
    const range = s.area(0, 0, 1, 2);
    try s.expect(num(5), .INDEX, .{ range, num(2), num(2) });
    try testing.expectEqual(1, s.reads.items.len);
    try s.expect(num(3), .INDEX, .{ s.area(0, 0, 0, 2), num(3) });
    try s.expect(num(4), .INDEX, .{ s.area(0, 0, 1, 0), num(2) });
    try s.expect(num(7), .SUM, .{s.fun(.INDEX, &.{ range, s.lit(num(0)), s.lit(num(2)) })});
    try s.expect(num(6), .SUM, .{s.fun(.INDEX, &.{ range, s.lit(num(1)) })});
    try s.expect(bad(.value), .INDEX, .{ range, num(0), num(2) });
    try s.expect(bad(.ref), .INDEX, .{ range, num(3), num(1) });
    try s.expect(bad(.ref), .INDEX, .{ range, num(1), num(4) });
    try s.expect(bad(.value), .INDEX, .{ range, num(-1), num(1) });
    try s.expect(bad(.value), .INDEX, .{ num(1), num(1), num(1) });
    try s.expect(from(.na, .{ .row = 1, .col = 2 }), .INDEX, .{ range, num(2), num(3) });
}

test "MATCH finds exact, ascending and descending positions" {
    var s = Sheet.init(&.{
        &.{ num(10), num(30), str("b"), day(2026, 1, 1) },
        &.{ str("x"), num(20), str("A"), day(2026, 3, 1) },
        &.{ num(20), num(20), str("é"), day(2026, 5, 1) },
        &.{ num(30), num(10), bad(.na), .blank },
    });
    defer s.deinit();
    const up = s.area(0, 0, 3, 0);
    const down = s.area(0, 1, 3, 1);
    try s.expect(num(3), .MATCH, .{ num(20), up, num(0) });
    try s.expect(num(3), .MATCH, .{ num(25), up });
    try s.expect(num(4), .MATCH, .{ num(99), up, num(1) });
    try s.expect(bad(.na), .MATCH, .{ num(5), up, num(1) });
    try s.expect(num(3), .MATCH, .{ num(15), down, num(-1) });
    try s.expect(num(2), .MATCH, .{ num(20), down, num(0) });
    try s.expect(bad(.na), .MATCH, .{ num(31), down, num(-1) });
    try s.expect(num(3), .MATCH, .{ str("É"), s.area(0, 2, 3, 2), num(0) });
    try s.expect(bad(.na), .MATCH, .{ str("20"), up, num(0) });
    try s.expect(num(2), .MATCH, .{ str("2026-03-01"), s.area(0, 3, 3, 3), num(0) });
    try s.expect(num(2), .MATCH, .{ num(30), s.area(0, 0, 0, 1), num(0) });
    try s.expect(bad(.na), .MATCH, .{ num(10), s.area(0, 0, 1, 1), num(0) });
    try s.expect(from(.na, .{ .row = 3, .col = 2 }), .MATCH, .{ s.cell(3, 2), up, num(0) });
}

test "VLOOKUP exact and approximate, with N/A and REF" {
    var s = Sheet.init(&.{
        &.{ num(1), str("one") },
        &.{ num(5), str("five") },
        &.{ num(9), bad(.div_zero) },
    });
    defer s.deinit();
    const table = s.area(0, 0, 2, 1);
    try s.expect(str("five"), .VLOOKUP, .{ num(5), table, num(2), no });
    try testing.expect(!s.wasRead(0, 1));
    try s.expect(bad(.na), .VLOOKUP, .{ num(6), table, num(2), no });
    try s.expect(str("five"), .VLOOKUP, .{ num(6), table, num(2), yes });
    try s.expect(str("five"), .VLOOKUP, .{ num(6), table, num(2) });
    try s.expect(bad(.na), .VLOOKUP, .{ num(0), table, num(2) });
    try s.expect(bad(.ref), .VLOOKUP, .{ num(5), table, num(3), no });
    try s.expect(bad(.value), .VLOOKUP, .{ num(5), table, num(0), no });
    try s.expect(bad(.value), .VLOOKUP, .{ num(5), table, num(-1), no });
    try s.expect(from(.div_zero, .{ .row = 2, .col = 1 }), .VLOOKUP, .{ num(9), table, num(2), no });
}

test "text functions count code points and survive malformed bytes" {
    var s = Sheet.init(&.{&.{ str("a"), num(1.5), .blank, yes }});
    defer s.deinit();
    const text = str("né日本🎉");
    try s.expect(num(5), .LEN, .{text});
    try s.expect(num(3), .LEN, .{num(1.5)});
    try s.expect(num(0), .LEN, .{s.cell(0, 2)});
    try s.expect(str("né"), .LEFT, .{ text, num(2) });
    try s.expect(str("n"), .LEFT, .{text});
    try s.expect(str("本🎉"), .RIGHT, .{ text, num(2) });
    try s.expect(text, .RIGHT, .{ text, num(1e300) });
    try s.expect(str(""), .RIGHT, .{ text, num(0) });
    try s.expect(str("é日"), .MID, .{ text, num(2), num(2) });
    try s.expect(str(""), .MID, .{ text, num(9), num(2) });
    try s.expect(bad(.value), .MID, .{ text, num(0), num(2) });
    try s.expect(bad(.value), .LEFT, .{ text, num(-1) });
    try s.expect(str("a b\u{a0}"), .TRIM, .{str("  a   b\u{a0} ")});
    try s.expect(str("STRAßE ÉŸŽ ΣΆ ЯЁ Ơ"), .UPPER, .{str("straße éÿž σά яё ơ")});
    try s.expect(str("éÿž σά яё ơ i"), .LOWER, .{str("ÉŸŽ ΣΆ ЯЁ Ơ İ")});
    try s.expect(num(3), .LEN, .{str("\xffa\xe2")});
    try s.expect(str("\xe9"), .UPPER, .{str("\xe9")});
    try s.expectBin(no, .eq, str("\xe9"), str("é"));
    try s.expect(str("\xffA\xe2"), .UPPER, .{str("\xffa\xe2")});
    try s.expect(str("a1.5TRUE!"), .CONCAT, .{ s.area(0, 0, 0, 3), str("!") });
    try s.expect(from(.na, .{ .row = 7, .col = 7 }), .CONCAT, .{ str("a"), from(.na, .{ .row = 7, .col = 7 }), bad(.ref) });
}

test "joined text is bounded" {
    var s = Sheet.init(&.{});
    defer s.deinit();
    const half = str(try s.arena.allocator().dupe(u8, &@as([600_000]u8, @splat('x'))));
    try s.expectBin(bad(.value), .concat, half, half);
    try s.expect(bad(.value), .CONCAT, .{ half, half });
    try s.expect(num(600_000), .LEN, .{s.bin(.concat, s.lit(half), s.lit(.blank))});
}

test "dates roll over, respect leap years and refuse other years" {
    var s = Sheet.init(&.{});
    defer s.deinit();
    const cases = [_]struct { f64, f64, f64, t.Value }{
        .{ 2024, 2, 29, day(2024, 2, 29) }, .{ 2023, 2, 29, day(2023, 3, 1) },
        .{ 1900, 2, 29, day(1900, 3, 1) },  .{ 2000, 2, 29, day(2000, 2, 29) },
        .{ 2026, 14, 1, day(2027, 2, 1) },  .{ 2026, 0, 1, day(2025, 12, 1) },
        .{ 2026, 3, 0, day(2026, 2, 28) },  .{ 2026, -11, 1, day(2025, 1, 1) },
        .{ 1, 1, 1, day(1, 1, 1) },         .{ 9999, 12, 31, day(9999, 12, 31) },
        .{ 1, 1, 0, bad(.num) },            .{ 9999, 12, 32, bad(.num) },
        .{ 0, 1, 1, bad(.num) },            .{ 10000, 1, 1, bad(.num) },
        .{ 2026, 1e300, 1, bad(.num) },     .{ 2026, 1, -1e300, bad(.num) },
    };
    for (cases) |case| try s.expect(case[3], .DATE, .{ num(case[0]), num(case[1]), num(case[2]) });
    try s.expect(num(2026), .YEAR, .{str("2026-03-01")});
    try s.expect(num(3), .MONTH, .{day(2026, 3, 1)});
    try s.expect(num(1), .DAY, .{str("2026-03-01")});
    try s.expect(num(1970), .YEAR, .{num(25569.75)});
    try s.expect(num(1899), .YEAR, .{@as(t.Value, .blank)});
    try s.expect(bad(.value), .YEAR, .{str("2026-02-29")});
    try s.expect(bad(.value), .MONTH, .{str("March")});
    try s.expect(bad(.num), .DAY, .{num(-1e300)});
}

test "date arithmetic moves by whole days" {
    var s = Sheet.init(&.{&.{ day(2026, 3, 1), str("x"), day(2024, 2, 29) }});
    defer s.deinit();
    try s.expectBin(day(2024, 3, 1), .add, str("2024-02-28"), num(2));
    try s.expectBin(day(2023, 12, 31), .subtract, day(2024, 1, 1), num(1));
    try s.expectBin(num(366), .subtract, str("2025-01-01"), day(2024, 1, 1));
    try s.expectBin(num(25569.5), .add, day(1970, 1, 1), num(0.5));
    try s.expectBin(num(2), .subtract, num(25571), day(1970, 1, 1));
    try s.expectBin(bad(.num), .add, day(9999, 12, 31), num(1));
    try s.expect(day(2024, 2, 29), .MIN, .{s.area(0, 0, 0, 2)});
    try s.expect(day(2026, 3, 1), .MAX, .{s.area(0, 0, 0, 2)});
    try s.expect(num(2), .COUNT, .{s.area(0, 0, 0, 2)});
}

test "every day number of the calendar converts back" {
    var serial = reducer.serialFromDate(.{ .year = 1, .month = 1, .day = 1 });
    var date: reducer.Date = .{ .year = 1, .month = 1, .day = 1 };
    while (reducer.dateFromSerial(serial)) |got| : (serial += 1) {
        try testing.expectEqual(date, got);
        try testing.expectEqual(serial, reducer.serialFromDate(date));
        const leap = @mod(date.year, 4) == 0 and (@mod(date.year, 100) != 0 or @mod(date.year, 400) == 0);
        const lengths = [_]u8{ 31, if (leap) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
        date.day += 1;
        if (date.day > lengths[date.month - 1]) {
            date.day = 1;
            date.month += 1;
        }
        if (date.month > 12) {
            date.month = 1;
            date.year += 1;
        }
    }
    try testing.expectEqual(10_000, date.year);
}

test "every function refuses a wrong argument count and passes an error on" {
    var s = Sheet.init(&.{&.{num(1)}});
    defer s.deinit();
    const one = s.lit(num(1));
    const many: [5]*const ast.Expr = @splat(one);
    for (std.enums.values(ast.Function)) |function| {
        try s.expectExpr(switch (function) {
            .SUM, .MIN, .MAX, .COUNT, .COUNTA => num(0),
            .AVERAGE => bad(.div_zero),
            else => bad(.value),
        }, s.fun(function, &.{}));
        const unlimited = switch (function) {
            .SUM, .AVERAGE, .MIN, .MAX, .COUNT, .COUNTA, .AND, .OR, .CONCAT => true,
            else => false,
        };
        if (!unlimited) try s.expectExpr(bad(.value), s.fun(function, &many));

        const least: usize = switch (function) {
            .MID, .DATE, .VLOOKUP => 3,
            .SUMIF, .COUNTIF, .IF, .IFERROR, .INDEX, .MATCH => 2,
            else => 1,
        };
        var args = many;
        args[0] = s.lit(bad(.cycle));
        const wanted: t.Value = switch (function) {
            .COUNT => num(0),
            .COUNTA => num(1),
            else => bad(.cycle),
        };
        try s.expectExpr(wanted, s.fun(function, args[0..least]));
    }
}

test "ranges and sheets that do not resolve to one value" {
    var s = Sheet.init(&.{&.{ num(1), num(2) }});
    defer s.deinit();
    try s.expectExpr(bad(.value), s.bin(.add, s.area(0, 0, 0, 1), s.lit(num(1))));
    try s.expectExpr(num(3), s.bin(.add, s.area(0, 1, 0, 1), s.lit(num(1))));
    const at: t.CellCoord = .{ .row = 0, .col = 0 };
    const other: ast.Sheet = .{ .bound = @fromBackingInt(@intCast(2)) };
    const cases = [_]struct { ast.Sheet, ast.Sheet, t.Value }{
        .{ other, .local, num(1) },      .{ other, other, num(1) },
        .{ .local, other, bad(.value) }, .{ .local, .deleted, bad(.ref) },
    };
    for (cases) |case| {
        const range = s.node(.{ .range = .{ .first = .{ .sheet = case[0], .cell = at }, .last = .{ .sheet = case[1], .cell = at } } });
        try s.expect(case[2], .SUM, .{range});
    }
    try testing.expectError(error.Unsupported, s.eval(s.node(.{ .reference = .{ .sheet = .{ .named = "Q1" }, .cell = at } })));
}

test "a coordinate outside the sheet is REF and is never read" {
    var s = Sheet.init(&.{});
    defer s.deinit();
    const max_row = std.math.maxInt(u32);
    const max_col = std.math.maxInt(u16);
    for ([_]*const ast.Expr{
        s.cell(1_000_000, 0),           s.cell(0, 16_384),
        s.area(0, 0, max_row, max_col), s.area(max_row, 0, 0, 0),
        s.area(max_row, 0, max_row, 0),
    }) |outside| {
        try s.expect(bad(.ref), .SUM, .{outside});
        try s.expectExpr(bad(.ref), outside);
        try testing.expectEqual(0, s.reads.items.len);
    }
    try s.expectExpr(.blank, s.cell(999_999, 16_383));
}

test "a long chain evaluates and runaway nesting is refused" {
    var s = Sheet.init(&.{});
    defer s.deinit();
    var chain = s.lit(num(0));
    for (0..50_000) |_| chain = s.bin(.add, chain, s.lit(num(1)));
    try s.expectExpr(num(50_000), chain);

    const one = s.lit(num(1));
    var right_nested = one;
    for (0..256) |_| right_nested = s.bin(.add, one, right_nested);
    try s.expectExpr(num(257), right_nested);
    try testing.expectError(error.FormulaTooDeep, s.eval(s.bin(.add, one, right_nested)));

    var nested = s.lit(num(1));
    for (0..200) |_| nested = s.fun(.SUM, &.{nested});
    try s.expectExpr(num(1), nested);
    for (0..100_000) |_| nested = s.un(.minus, nested);
    try testing.expectError(error.FormulaTooDeep, s.eval(nested));
}

test "a reader failure is not a formula error" {
    const Broken = struct {
        fn read(ptr: *anyopaque, address: t.Address) !t.Value {
            const value = try Sheet.read(ptr, address);
            return if (address.cell.col == 1) error.Canceled else value;
        }
    };
    var s = Sheet.init(&.{&.{bad(.ref)}});
    defer s.deinit();
    const ctx: eval.Context = .{ .arena = s.arena.allocator(), .current = Sheet.home, .data = &s, .read = Broken.read };
    try testing.expectError(error.Canceled, evaluate(ctx, s.fun(.IFERROR, &.{ s.cell(0, 1), s.lit(num(1)) })));
    const single = s.bin(.add, s.cell(0, 0), s.cell(0, 1));
    const chain = s.bin(.add, single, s.cell(0, 2));
    for ([_]*const ast.Expr{ single, chain }) |expr| {
        s.reads.clearRetainingCapacity();
        try testing.expectError(error.Canceled, evaluate(ctx, expr));
        try testing.expectEqualSlices(t.CellCoord, &.{ .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 } }, s.reads.items);
    }
}

const numeric_functions = [_]ast.Function{ .SUM, .AVERAGE, .MIN, .MAX, .COUNT };

/// Bit for bit, so 0 and -0 differ and errors must be the same error.
fn expectSame(a: t.Value, b: t.Value) !void {
    if (a == .number and b == .number) {
        try testing.expectEqual(@as(u64, @bitCast(a.number)), @as(u64, @bitCast(b.number)));
    } else try testing.expectEqualDeep(a, b);
}

test "scalar and SIMD kernels agree bit for bit at every length" {
    var prng = std.Random.DefaultPrng.init(7);
    const random = prng.random();
    var numbers: [1027]f64 = undefined;
    for (&numbers) |*x| x.* = (random.float(f64) - 0.5) * std.math.pow(f64, 10, @floatFromInt(random.intRangeAtMost(i32, -20, 20)));
    for (0..numbers.len + 1) |len| for (numeric_functions) |function| {
        try expectSame(try reducer.reduceNumbersScalar(function, numbers[0..len]), try reducer.reduceNumbersSimd(function, numbers[0..len]));
    };
    const specials = [_]f64{ 0.0, -0.0, std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64), std.math.floatMax(f64), -std.math.floatMax(f64), std.math.floatTrueMin(f64), 1e16, 1, -1e16 };
    for (0..20_000) |_| {
        const len = random.uintLessThan(usize, 14);
        // Finite cases too: the later entries hold no NaN or infinity.
        const first: usize = if (random.boolean()) 0 else 5;
        for (numbers[0..len]) |*x| x.* = specials[random.intRangeLessThan(usize, first, specials.len)];
        for (numeric_functions) |function| {
            try expectSame(try reducer.reduceNumbersScalar(function, numbers[0..len]), try reducer.reduceNumbersSimd(function, numbers[0..len]));
        }
    }
    try testing.expectError(error.Unsupported, reducer.reduceNumbersSimd(.LEN, &.{}));
}

test "kernels give known answers for cancellation, zeros and non-finite input" {
    const inf = std.math.inf(f64);
    const nan = std.math.nan(f64);
    const max = std.math.floatMax(f64);
    const cases = [_]struct { ast.Function, []const f64, t.Value }{
        .{ .SUM, &.{ 1e16, 1, -1e16 }, num(1) },
        .{ .SUM, &.{ 1, 1e100, 1, -1e100 }, num(2) },
        .{ .SUM, &.{ 1e16, 0, 0, 0, 1, 0, 0, 0, -1e16 }, num(1) },
        .{ .AVERAGE, &.{ 1e16, 3, -1e16 }, num(1) },
        .{ .SUM, &.{ max, -max, 1 }, num(1) },
        .{ .SUM, &.{ max, max }, bad(.num) },
        .{ .SUM, &.{ 1, nan }, bad(.num) },
        .{ .AVERAGE, &.{ inf, -inf }, bad(.num) },
        .{ .MIN, &.{ 1, nan, -2, 3, 4 }, bad(.num) },
        .{ .MAX, &.{ 1, 2, 3, 4, inf }, bad(.num) },
        .{ .COUNT, &.{ 1, nan, 2, inf, 3 }, num(3) },
        .{ .MIN, &.{ -0.0, -0.0 }, num(0) },
        .{ .MIN, &.{ 5, 4, 3, 2, 1 }, num(1) },
        .{ .MAX, &.{ -5, -4, -3, -2, -1 }, num(-1) },
        .{ .SUM, &.{}, num(0) },
        .{ .AVERAGE, &.{}, bad(.div_zero) },
        .{ .MIN, &.{}, num(0) },
        .{ .MAX, &.{}, num(0) },
        .{ .COUNT, &.{}, num(0) },
    };
    for (cases) |case| {
        try expectSame(case[2], try reducer.reduceNumbersScalar(case[0], case[1]));
        try expectSame(case[2], try reducer.reduceNumbersSimd(case[0], case[1]));
    }
}

test "a 50,000 row mixed column gives one answer by either kernel and through a formula" {
    const gpa = testing.allocator;
    const values = try gpa.alloc(t.Value, 50_003);
    defer gpa.free(values);
    var expected_sum: i128 = 0;
    var expected_count: f64 = 0;
    for (values, 0..) |*value, i| {
        // Quarters add exactly, and the huge pairs cancel.
        const quarter: i64 = @as(i64, @intCast(i * 7919 % 10_007)) - 5000;
        value.* = switch (i % 11) {
            3 => .blank,
            5 => str("12"),
            7 => yes,
            8 => num(1e17),
            9 => num(-1e17),
            else => num(@as(f64, @floatFromInt(quarter)) / 4),
        };
        if (value.* == .number) {
            expected_count += 1;
            if (@abs(value.number) != 1e17) expected_sum += quarter;
        }
    }
    // The last row sits in a tail and must not leave an unmatched huge number.
    try testing.expect(values.len % 11 != 9);

    const Column = struct {
        fn read(ptr: *anyopaque, address: t.Address) !t.Value {
            const column: *const []t.Value = @ptrCast(@alignCast(ptr));
            return column.*[address.cell.row];
        }
    };
    var column = values;
    const ctx: eval.Context = .{ .arena = gpa, .current = Sheet.home, .data = @ptrCast(&column), .read = Column.read };
    const range: ast.Expr = .{ .range = .{ .first = .{ .cell = .{ .row = 0, .col = 0 } }, .last = .{ .cell = .{ .row = @intCast(values.len - 1), .col = 0 } } } };

    try testing.expectEqual(@as(f64, @floatFromInt(expected_sum)) / 4, (try reduce(.SUM, values)).number);
    try testing.expectEqual(expected_count, (try reduce(.COUNT, values)).number);
    for ([_]?usize{ null, 49_999, 30_000, 2 }) |broken| {
        // Later rounds add an earlier error each time, which must win.
        if (broken) |row| values[row] = from(if (row == 30_000) .na else .ref, .{ .row = @intCast(row), .col = 0 });
        for (numeric_functions ++ [_]ast.Function{.COUNTA}) |function| {
            var slow: reducer.Reducer = try .init(function, .scalar);
            for (values) |value| slow.add(value);
            const wanted = slow.finish();
            try expectSame(wanted, try reduce(function, values));
            try expectSame(wanted, try evaluate(ctx, &.{ .call = .{ .function = function, .args = &.{&range} } }));
            if (broken) |row| if (function != .COUNT and function != .COUNTA) {
                try testing.expectEqual(row, wanted.err.origin.?.cell.row);
            };
        }
    }
}
