//! Proves syntax changes against raw formula source without evaluating expressions.
const std = @import("std");
const ast = @import("ast.zig");
const parse = @import("parser.zig").parse;
const Lexer = @import("lexer.zig").Lexer;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;

test "formula input requires a marker and an expression" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    for ([_][]const u8{ "", "   ", "42", "+42" }) |source| {
        try expectError(error.ExpectedFormula, parse(allocator, source));
    }
    for ([_][]const u8{ "=", "=  ", "=\t\r\n" }) |source| {
        try expectError(error.ExpectedExpression, parse(allocator, source));
    }
    try expectNumber(42, try parse(allocator, " \t= 42 "));
}

test "lexer distinguishes numbers and doubled quotes from formula punctuation" {
    var lexer: Lexer = .{ .source = "  =.5E-2<=\"a\"\"b\"<>'O''Neil'!$A$1%" };
    const expected = .{
        .{ .equals, "=" },
        .{ .number, ".5E-2" },
        .{ .less_equal, "<=" },
        .{ .text, "\"a\"\"b\"" },
        .{ .not_equal, "<>" },
        .{ .quoted_sheet, "'O''Neil'" },
        .{ .bang, "!" },
        .{ .word, "$A$1" },
        .{ .percent, "%" },
        .{ .end, "" },
    };
    inline for (expected) |item| {
        const token = lexer.next();
        try expectEqual(item[0], token.kind);
        try expectEqualStrings(item[1], lexer.source[token.start..token.end]);
    }
}

test "dot decimals, scientific numbers and case-insensitive booleans" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    try expectNumber(128, try parse(allocator, "=128"));
    try expectNumber(0.75, try parse(allocator, "=.75"));
    try expectNumber(15, try parse(allocator, "=15."));
    try expectNumber(1250, try parse(allocator, "=1.25E+3"));
    try expectNumber(0.004, try parse(allocator, "=4e-3"));
    try expectNumber(200, try parse(allocator, "=2.e2"));
    try expectNumber(0, try parse(allocator, "=1e-9999999999999999999999"));
    try expectError(error.NumberOutOfRange, parse(allocator, "=1e309"));
    try expectError(error.NumberOutOfRange, parse(allocator, "=1e9999999999999999999999"));

    const yes = try literal(try parse(allocator, "=trUE"));
    const no = try literal(try parse(allocator, "=False"));
    try expectEqual(.boolean, std.meta.activeTag(yes));
    try expectEqual(.boolean, std.meta.activeTag(no));
    try expect(yes.boolean);
    try expect(!no.boolean);

    const sum = try parse(allocator, "=SuM(1.25, 2.5)");
    try expectEqual(.call, std.meta.activeTag(sum.*));
    try expectEqual(.SUM, sum.call.function);
    try expectEqual(2, sum.call.args.len);
    try expectNumber(1.25, sum.call.args[0]);
    try expectNumber(2.5, sum.call.args[1]);
    try expectError(error.UnexpectedToken, parse(allocator, "=1,25"));
    try expectError(error.InvalidToken, parse(allocator, "=SUM(1;2)"));
}

test "strings preserve UTF-8 and decode doubled double quotes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    try expectText("", try parse(allocator, "=\"\""));
    try expectText("\"", try parse(allocator, "=\"\"\"\""));
    try expectText("He said \"hola, café\".", try parse(allocator, "=\"He said \"\"hola, café\"\".\""));
    try expectText("a\n=b", try parse(allocator, "=\"a\n=b\""));
}

test "dates require quoted ISO text or a DATE call" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    try expectText("2026-03-01", try parse(allocator, "=\"2026-03-01\""));
    const date = try parse(allocator, "=dATE(2026,3,1)");
    try expectEqual(.call, std.meta.activeTag(date.*));
    try expectEqual(.DATE, date.call.function);
    try expectEqual(3, date.call.args.len);
    try expectError(error.BareDate, parse(allocator, "=2026-03-01"));
    try expectError(error.BareDate, parse(allocator, "=YEAR(2026-03-01)"));
    const subtraction = try binary(try parse(allocator, "=2026 - 03 - 01"), .subtract);
    _ = try binary(subtraction.left, .subtract);
    try expectNumber(1, subtraction.right);
}

test "every W2 function parses case-insensitively" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const functions = std.enums.values(ast.Function);
    try expectEqual(30, functions.len);
    for (functions) |function| {
        var lower_buf: [32]u8 = undefined;
        var formula_buf: [40]u8 = undefined;
        const lower = std.ascii.lowerString(&lower_buf, @tagName(function));
        const source = try std.fmt.bufPrint(&formula_buf, "={s}(A1)", .{lower});
        const expr = try parse(allocator, source);
        try expectEqual(.call, std.meta.activeTag(expr.*));
        try expectEqual(function, expr.call.function);
        try expectEqual(1, expr.call.args.len);
        try expectEqual(.reference, std.meta.activeTag(expr.call.args[0].*));
    }

    const empty_call = try parse(allocator, "=SUM()");
    try expectEqual(.call, std.meta.activeTag(empty_call.*));
    try expectEqual(0, empty_call.call.args.len);

    const nested_call = try parse(allocator, "=IF(TRUE,SUM(A1:C10),0)");
    try expectEqual(.call, std.meta.activeTag(nested_call.*));
    try expectEqual(.IF, nested_call.call.function);
    try expectEqual(3, nested_call.call.args.len);
    try expectEqual(.call, std.meta.activeTag(nested_call.call.args[1].*));
    try expectEqual(.SUM, nested_call.call.args[1].call.function);
    try expectEqual(.range, std.meta.activeTag(nested_call.call.args[1].call.args[0].*));
}

test "comparison, concatenation, arithmetic and grouping follow precedence" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const eq = try binary(try parse(allocator, "=1+2*3^4&\"x\"=5"), .eq);
    const concat = try binary(eq.left, .concat);
    const add = try binary(concat.left, .add);
    const product = try binary(add.right, .multiply);
    const power = try binary(product.right, .power);
    try expectNumber(5, eq.right);
    try expectText("x", concat.right);
    try expectNumber(1, add.left);
    try expectNumber(2, product.left);
    try expectNumber(3, power.left);
    try expectNumber(4, power.right);

    const group = try binary(try parse(allocator, "=(1+2)*3"), .multiply);
    _ = try binary(group.left, .add);
    try expectNumber(3, group.right);

    const comparisons = .{
        .{ "=1=2", .eq },
        .{ "=1<>2", .ne },
        .{ "=1<2", .lt },
        .{ "=1<=2", .le },
        .{ "=1>2", .gt },
        .{ "=1>=2", .ge },
    };
    inline for (comparisons) |item| {
        const op = try binary(try parse(allocator, item[0]), item[1]);
        try expectNumber(1, op.left);
        try expectNumber(2, op.right);
    }
}

test "binary operators associate left and prefix signs bind before percent and power" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const power = try binary(try parse(allocator, "=2^3^4"), .power);
    const left_power = try binary(power.left, .power);
    try expectNumber(2, left_power.left);
    try expectNumber(3, left_power.right);
    try expectNumber(4, power.right);

    const signs = try binary(try parse(allocator, "=-2^+3"), .power);
    try expectNumber(2, try unary(signs.left, .minus));
    try expectNumber(3, try unary(signs.right, .plus));

    const percent_power = try binary(try parse(allocator, "=-50%^2"), .power);
    try expectNumber(50, try unary(try unary(percent_power.left, .percent), .minus));
    const grouped = try unary(try parse(allocator, "=-(2^2)"), .minus);
    _ = try binary(grouped, .power);
    try expectNumber(50, try unary(try unary(try parse(allocator, "=50%%"), .percent), .percent));
    try expectNumber(2, try unary(try unary(try parse(allocator, "=+-2"), .plus), .minus));

    const difference = try binary(try parse(allocator, "=8-4-2"), .subtract);
    _ = try binary(difference.left, .subtract);
    const quotient = try binary(try parse(allocator, "=8/4/2"), .divide);
    _ = try binary(quotient.left, .divide);
}

test "references retain axis locks and validate both workbook limits" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const cases = [_]struct { source: []const u8, absolute_col: bool, absolute_row: bool }{
        .{ .source = "=a1", .absolute_col = false, .absolute_row = false },
        .{ .source = "=$A1", .absolute_col = true, .absolute_row = false },
        .{ .source = "=A$1", .absolute_col = false, .absolute_row = true },
        .{ .source = "=$A$1", .absolute_col = true, .absolute_row = true },
    };
    for (cases) |case| {
        const expr = try parse(allocator, case.source);
        try expectEqual(.reference, std.meta.activeTag(expr.*));
        try expectEqual(.local, std.meta.activeTag(expr.reference.sheet));
        try expectRef(expr.reference, 0, 0, case.absolute_col, case.absolute_row);
    }
    const edge = try parse(allocator, "=$xFd$1000000");
    try expectEqual(.reference, std.meta.activeTag(edge.*));
    try expectRef(edge.reference, 999_999, 16_383, true, true);
    for ([_][]const u8{
        "=XFE1",                        "=A1000001",              "=A0",          "=$A$0",
        "=ABCDEFGHIJKLMNOPQRSTUVWXYZ1", "=A99999999999999999999", "=Sheet2!XFE1", "=SUM(A1:A1000001)",
    }) |source| {
        try expectError(error.OutOfBounds, parse(allocator, source));
    }
}

test "ranges retain written endpoint order and individual locks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const expr = try parse(arena.allocator(), "=$C10 : A$1");
    try expectEqual(.range, std.meta.activeTag(expr.*));
    try expectEqual(.local, std.meta.activeTag(expr.range.first.sheet));
    try expectEqual(.local, std.meta.activeTag(expr.range.last.sheet));
    try expectRef(expr.range.first, 9, 2, true, false);
    try expectRef(expr.range.last, 0, 0, false, true);
}

test "sheet-qualified references preserve spelling and qualify the whole rectangle" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const plain = try parse(allocator, "=sHeEt2!A1");
    try expectEqual(.reference, std.meta.activeTag(plain.*));
    try expectSheet("sHeEt2", plain.reference.sheet);
    try expectRef(plain.reference, 0, 0, false, false);

    const cell_like = try parse(allocator, "=XFE1!A1");
    try expectEqual(.reference, std.meta.activeTag(cell_like.*));
    try expectSheet("XFE1", cell_like.reference.sheet);

    const quoted = try parse(allocator, "='My Sheet''s café'!$A$1:B$5");
    try expectEqual(.range, std.meta.activeTag(quoted.*));
    try expectSheet("My Sheet's café", quoted.range.first.sheet);
    try expectSheet("My Sheet's café", quoted.range.last.sheet);
    try expectRef(quoted.range.first, 0, 0, true, true);
    try expectRef(quoted.range.last, 4, 1, false, true);
}

test "unknown names and valid unknown calls preserve spelling" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const cases = .{
        .{ "=UnKnOwN", "UnKnOwN" },
        .{ "=SUM", "SUM" },
        .{ "=LOG10(10)", "LOG10" },
        .{ "=fOo(1,A1)", "fOo" },
        .{ "=FOO()", "FOO" },
        .{ "=tax_2026", "tax_2026" },
    };
    inline for (cases) |item| {
        const expr = try parse(allocator, item[0]);
        try expectEqual(.unknown_name, std.meta.activeTag(expr.*));
        try expectEqualStrings(item[1], expr.unknown_name);
    }
}

test "decoded and preserved spellings remain valid after the source changes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var source = "=CONCAT(\"a\"\"b\",Sheet2!A1,'It''s here'!A1,MiXeD(1))".*;
    const expr = try parse(arena.allocator(), &source);
    @memset(&source, 'x');
    try expectEqual(.call, std.meta.activeTag(expr.*));
    try expectEqual(4, expr.call.args.len);
    try expectText("a\"b", expr.call.args[0]);
    try expectEqual(.reference, std.meta.activeTag(expr.call.args[1].*));
    try expectSheet("Sheet2", expr.call.args[1].reference.sheet);
    try expectEqual(.reference, std.meta.activeTag(expr.call.args[2].*));
    try expectSheet("It's here", expr.call.args[2].reference.sheet);
    try expectEqual(.unknown_name, std.meta.activeTag(expr.call.args[3].*));
    try expectEqualStrings("MiXeD", expr.call.args[3].unknown_name);
}

test "malformed formulas return errors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const cases = [_]struct { source: []const u8, err: anyerror }{
        .{ .source = "=1+", .err = error.ExpectedExpression },
        .{ .source = "=()", .err = error.ExpectedExpression },
        .{ .source = "=(1", .err = error.ExpectedClosingParen },
        .{ .source = "=1)", .err = error.UnexpectedToken },
        .{ .source = "=2 3", .err = error.UnexpectedToken },
        .{ .source = "=1e", .err = error.InvalidNumber },
        .{ .source = "=1e+", .err = error.InvalidNumber },
        .{ .source = "=1e- 2", .err = error.InvalidNumber },
        .{ .source = "=1..2", .err = error.UnexpectedToken },
        .{ .source = "=1_000", .err = error.UnexpectedToken },
        .{ .source = "=\"truncated", .err = error.UnterminatedQuote },
        .{ .source = "=\"escaped\"\"", .err = error.UnterminatedQuote },
        .{ .source = "='truncated", .err = error.UnterminatedQuote },
        .{ .source = "='escaped''", .err = error.UnterminatedQuote },
        .{ .source = "='Sheet'", .err = error.ExpectedSheetSeparator },
        .{ .source = "=''!A1", .err = error.ExpectedSheetName },
        .{ .source = "=Sheet2!", .err = error.ExpectedReference },
        .{ .source = "=A1:", .err = error.ExpectedReference },
        .{ .source = "=A1:B2:C3", .err = error.UnexpectedToken },
        .{ .source = "=A1:B", .err = error.ExpectedReference },
        .{ .source = "=$1", .err = error.InvalidReference },
        .{ .source = "=A$$1", .err = error.InvalidReference },
        .{ .source = "=A$ 1", .err = error.InvalidReference },
        .{ .source = "=IF(1,2", .err = error.ExpectedClosingParen },
        .{ .source = "=IF(1,)", .err = error.ExpectedExpression },
        .{ .source = "=FOO(1,,2)", .err = error.ExpectedExpression },
        .{ .source = "=1!=2", .err = error.UnexpectedToken },
        .{ .source = "=\"\xff\"", .err = error.InvalidUtf8 },
        .{ .source = "='\xe2\x82'!A1", .err = error.InvalidUtf8 },
    };
    for (cases) |case| {
        errdefer std.debug.print("formula source: {any}\n", .{case.source});
        try expectError(case.err, parse(allocator, case.source));
    }
}

test "nesting limit bounds recursive parsing and the resulting expression tree" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    try expectNumber(1, try parse(allocator, "=" ++ repeat("(", 127) ++ "1" ++ repeat(")", 127)));
    for ([_][]const u8{
        "=" ++ repeat("(", 128) ++ "1" ++ repeat(")", 128),
        "=" ++ repeat("-", 128) ++ "1",
        "=" ++ repeat("IF(TRUE,", 128) ++ "1,0" ++ repeat(")", 128),
        "=" ++ repeat("FOO(", 128) ++ "1" ++ repeat(")", 128),
        "=1" ++ repeat("+1", 128),
        "=1" ++ repeat("%", 128),
    }) |source| {
        try expectError(error.NestingLimit, parse(allocator, source));
    }
}

test "out-of-memory errors propagate and arena storage is released" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parseWithFailingArena, .{});
}

fn parseWithFailingArena(backing: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(backing);
    defer arena.deinit();
    // The wide argument list grows repeatedly and each long lexeme forces arena growth.
    const expr = try parse(arena.allocator(), "=CONCAT(" ++ repeat("1,", 64) ++ "\"a\"\"b" ++ repeat("a", 4096) ++ "\"," ++
        "'it''s " ++ repeat("b", 4096) ++ "'!A1," ++ "UNKNOWN_" ++ repeat("c", 4096) ++ "(2))");
    try expectEqual(.call, std.meta.activeTag(expr.*));
    try expectEqual(67, expr.call.args.len);
    try expectEqual(.unknown_name, std.meta.activeTag(expr.call.args[66].*));
}

fn repeat(comptime chunk: []const u8, comptime count: usize) [chunk.len * count]u8 {
    if (chunk.len == 1) return @splat(chunk[0]);
    return comptime bytes: {
        var bytes: [chunk.len * count]u8 = undefined;
        for (0..count) |i| @memcpy(bytes[i * chunk.len ..][0..chunk.len], chunk);
        break :bytes bytes;
    };
}

fn literal(expr: *const ast.Expr) !@FieldType(ast.Expr, "literal") {
    try expectEqual(.literal, std.meta.activeTag(expr.*));
    return expr.literal;
}

fn expectNumber(expected: f64, expr: *const ast.Expr) !void {
    const value = try literal(expr);
    try expectEqual(.number, std.meta.activeTag(value));
    try expectEqual(expected, value.number);
}

fn expectText(expected: []const u8, expr: *const ast.Expr) !void {
    const value = try literal(expr);
    try expectEqual(.text, std.meta.activeTag(value));
    try expectEqualStrings(expected, value.text);
}

fn expectRef(ref: ast.Ref, row: u32, col: u16, absolute_col: bool, absolute_row: bool) !void {
    try expectEqual(row, ref.cell.row);
    try expectEqual(col, ref.cell.col);
    try expectEqual(absolute_col, ref.absolute_col);
    try expectEqual(absolute_row, ref.absolute_row);
}

fn expectSheet(name: []const u8, sheet: ast.Sheet) !void {
    try expectEqual(.named, std.meta.activeTag(sheet));
    try expectEqualStrings(name, sheet.named);
}

fn binary(expr: *const ast.Expr, op: ast.Binary) !@FieldType(ast.Expr, "binary") {
    try expectEqual(.binary, std.meta.activeTag(expr.*));
    try expectEqual(op, expr.binary.op);
    return expr.binary;
}

fn unary(expr: *const ast.Expr, op: ast.Unary) !*const ast.Expr {
    try expectEqual(.unary, std.meta.activeTag(expr.*));
    try expectEqual(op, expr.unary.op);
    return expr.unary.operand;
}
