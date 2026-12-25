//! Owns scalar evaluation rules for bound expressions supplied by recalculation.
//!
//! What a formula reads: every operand and argument, even after one of them is
//! an error, so the reader sees each active reference. Only these are lazy:
//! IF reads the branch it takes, IFERROR reads its fallback when it needs it,
//! INDEX reads the chosen cell, MATCH and VLOOKUP stop once the answer is
//! known, and SUMIF reads the sum cells that match.
//!
//! Which error wins: the leftmost operand's, and within a range the first in
//! row-major order. COUNT, COUNTA and conditions skip errors as documented.
//! Deciding that a cell belongs to a cycle is the reader's job. Here #CYCLE! is
//! a value that IFERROR refuses to catch.
//!
//! Choices the spec leaves open, all independent of locale:
//! - Numeric text is dot-decimal with an optional sign and exponent, such as
//!   "-1.5e3". ISO text is a date. Other text is #VALUE! in arithmetic.
//! - A date plus or minus whole days is a date; two dates subtract to days.
//! - Comparison ignores case, is exact for numbers, and orders numbers before
//!   text before booleans. Numeric text is not a number here, but ISO text
//!   compares with a date as a date.
//! - Text length and position count Unicode code points; a malformed byte
//!   counts as one. UPPER and LOWER cover the Latin, Greek, Cyrillic, Armenian
//!   and fullwidth letters listed below; ß and other scripts are unchanged.
//! - A range where one value is needed is #VALUE!, unless it is a single cell.
//! - Criteria have no wildcards: "*" and "?" match themselves.
const std = @import("std");
const t = @import("../types.zig");
const ast = @import("ast.zig");
const reduce = @import("reduce.zig");

/// Resolve only active references. Returned text borrows a cell or the evaluation arena.
pub const Context = struct {
    arena: std.mem.Allocator,
    current: t.Address,
    data: *anyopaque,
    read: *const fn (*anyopaque, t.Address) anyerror!t.Value,
};

/// Nesting beyond this returns error.FormulaTooDeep. A flat chain such as
/// 1+2+3 does not nest, whatever its length.
const max_depth = 256;

/// Joined text longer than this is #VALUE!, so a chain of cells that each
/// double the last cannot exhaust memory.
const max_text_bytes = 1 << 20;

/// Formula errors raised in this cell. Errors read from other cells stay values.
const Fault = error{ FormulaDivZero, FormulaValue, FormulaRef, FormulaNotFound, FormulaNumber };

const blank: t.Value = .blank;

pub fn evaluate(ctx: Context, expr: *const ast.Expr) anyerror!t.Value {
    const result = try scalar(ctx, expr, 0);
    if (result != .err or result.err.origin != null) return result;
    return .{ .err = .{ .code = result.err.code, .origin = ctx.current } };
}

/// References stay unread until a function asks for the cells.
const Operand = union(enum) { value: t.Value, range: t.Range };

fn scalar(ctx: Context, expr: *const ast.Expr, depth: u32) anyerror!t.Value {
    return switch (try operand(ctx, expr, depth)) {
        .value => |value| value,
        .range => |range| if (range.count() == 1)
            readCell(ctx, .{ .sheet = range.sheet, .cell = range.first })
        else
            failure(.value),
    };
}

fn operand(ctx: Context, expr: *const ast.Expr, depth: u32) anyerror!Operand {
    if (depth > max_depth) return error.FormulaTooDeep;
    return switch (expr.*) {
        .literal => |value| .{ .value = finite(value) },
        .unknown_name => .{ .value = failure(.name) },
        .reference => |ref| rangeOperand(ctx, ref, ref),
        .range => |range| rangeOperand(ctx, range.first, range.last),
        .unary => |unary| .{ .value = try caught(applyUnary(unary.op, try scalar(ctx, unary.operand, depth + 1))) },
        .binary => .{ .value = try binaryChain(ctx, expr, depth) },
        .call => |c| call(ctx, c.function, c.args, depth + 1) catch |err| .{ .value = try faultValue(err) },
        .unsupported => error.Unsupported,
    };
}

/// The second corner of Sheet2!A1:B2 may be spelled without its sheet.
fn rangeOperand(ctx: Context, first: ast.Ref, last: ast.Ref) error{Unsupported}!Operand {
    if (first.sheet == .deleted or last.sheet == .deleted) return .{ .value = failure(.ref) };
    // Coordinates in an expression are not checked before they get here.
    for ([_]ast.Ref{ first, last }) |ref| {
        _ = t.CellCoord.init(ref.cell.row, ref.cell.col) catch return .{ .value = failure(.ref) };
    }
    const sheet = try sheetId(ctx, first.sheet);
    if (last.sheet != .local and try sheetId(ctx, last.sheet) != sheet) return .{ .value = failure(.value) };
    return .{ .range = .init(sheet, first.cell, last.cell) };
}

fn sheetId(ctx: Context, sheet: ast.Sheet) error{Unsupported}!t.SheetId {
    return switch (sheet) {
        .local => ctx.current.sheet,
        .bound => |id| id,
        .named, .deleted => error.Unsupported,
    };
}

fn readCell(ctx: Context, address: t.Address) anyerror!t.Value {
    var value = finite(try ctx.read(ctx.data, address));
    if (value == .err and value.err.origin == null) value.err.origin = address;
    return value;
}

fn finite(value: t.Value) t.Value {
    return if (value == .number and !std.math.isFinite(value.number)) failure(.num) else value;
}

fn failure(code: t.ErrorCode) t.Value {
    return .{ .err = .{ .code = code } };
}

fn faultValue(err: anyerror) anyerror!t.Value {
    return failure(switch (err) {
        error.FormulaDivZero => .div_zero,
        error.FormulaValue => .value,
        error.FormulaRef => .ref,
        error.FormulaNotFound => .na,
        error.FormulaNumber => .num,
        else => return err,
    });
}

fn caught(result: anyerror!t.Value) anyerror!t.Value {
    return result catch |err| faultValue(err);
}

// Operators

fn applyUnary(op: ast.Unary, value: t.Value) Fault!t.Value {
    if (value == .err) return value;
    if (op == .plus and value == .date) return value;
    const x = try toNumber(value);
    return number(switch (op) {
        .plus => x,
        .minus => 0 - x,
        .percent => x / 100,
    });
}

fn binaryChain(ctx: Context, expr: *const ast.Expr, depth: u32) anyerror!t.Value {
    const binary = expr.binary;
    if (binary.left.* != .binary) {
        const left = try scalar(ctx, binary.left, depth + 1);
        const right = try scalar(ctx, binary.right, depth + 1);
        return caught(applyBinary(ctx, binary.op, left, right));
    }

    // Walk longer left-leaning chains in a loop to keep stack use bounded.
    var chain: std.ArrayList(*const ast.Expr) = .empty;
    defer chain.deinit(ctx.arena);
    var leftmost = expr;
    while (leftmost.* == .binary) : (leftmost = leftmost.binary.left) try chain.append(ctx.arena, leftmost);
    var left = try scalar(ctx, leftmost, depth + 1);
    while (chain.pop()) |node| {
        const right = try scalar(ctx, node.binary.right, depth + 1);
        left = try caught(applyBinary(ctx, node.binary.op, left, right));
    }
    return left;
}

fn applyBinary(ctx: Context, op: ast.Binary, a: t.Value, b: t.Value) anyerror!t.Value {
    if (a == .err) return a;
    if (b == .err) return b;
    switch (op) {
        .add, .subtract => {
            const x = try toNumber(a);
            const y = try toNumber(b);
            const result = if (op == .add) x + y else x - y;
            const dated = isDate(a) != isDate(b) and (op == .add or isDate(a));
            if (dated and result == @floor(result)) return .{ .date = try serialToDate(result) };
            return number(result);
        },
        .multiply => return number(try toNumber(a) * try toNumber(b)),
        .divide => {
            const x = try toNumber(a);
            const y = try toNumber(b);
            return if (y == 0) error.FormulaDivZero else number(x / y);
        },
        .power => {
            const x = try toNumber(a);
            const y = try toNumber(b);
            return if (x == 0 and y < 0) error.FormulaDivZero else number(std.math.pow(f64, x, y));
        },
        .concat => return joinText(ctx, &.{ try toText(ctx, a), try toText(ctx, b) }),
        .eq => return .{ .boolean = order(a, b) == .eq },
        .ne => return .{ .boolean = order(a, b) != .eq },
        .lt => return .{ .boolean = order(a, b) == .lt },
        .le => return .{ .boolean = order(a, b) != .gt },
        .gt => return .{ .boolean = order(a, b) == .gt },
        .ge => return .{ .boolean = order(a, b) != .lt },
    }
}

/// Every numeric result passes here. Turns -0 into 0.
fn number(x: f64) Fault!t.Value {
    return if (std.math.isFinite(x)) .{ .number = x + 0.0 } else error.FormulaNumber;
}

// Functions

fn argumentCounts(function: ast.Function) struct { usize, usize } {
    const any = std.math.maxInt(usize);
    return switch (function) {
        // No arguments aggregate nothing, just like an empty range.
        .SUM, .AVERAGE, .MIN, .MAX, .COUNT, .COUNTA => .{ 0, any },
        .AND, .OR, .CONCAT => .{ 1, any },
        .ABS, .NOT, .LEN, .TRIM, .UPPER, .LOWER, .YEAR, .MONTH, .DAY => .{ 1, 1 },
        .ROUND, .LEFT, .RIGHT => .{ 1, 2 },
        .COUNTIF, .IFERROR => .{ 2, 2 },
        .SUMIF, .IF, .INDEX, .MATCH => .{ 2, 3 },
        .MID, .DATE => .{ 3, 3 },
        .VLOOKUP => .{ 3, 4 },
    };
}

fn call(ctx: Context, function: ast.Function, args: []const *const ast.Expr, depth: u32) anyerror!Operand {
    const least, const most = argumentCounts(function);
    if (args.len < least or args.len > most) return error.FormulaValue;
    return switch (function) {
        .IF => choose(ctx, args, depth),
        .INDEX => index(ctx, args, depth),
        .IFERROR => .{ .value = try ifError(ctx, args, depth) },
        .SUM, .AVERAGE, .MIN, .MAX, .COUNT, .COUNTA => .{ .value = try aggregate(ctx, function, args, depth) },
        .AND, .OR => .{ .value = try logical(ctx, function, args, depth) },
        .CONCAT => .{ .value = try concat(ctx, args, depth) },
        .SUMIF, .COUNTIF => .{ .value = try aggregateIf(ctx, function, args, depth) },
        .MATCH => .{ .value = try match(ctx, args, depth) },
        .VLOOKUP => .{ .value = try vlookup(ctx, args, depth) },
        .ROUND, .ABS, .NOT, .LEN, .LEFT, .RIGHT, .MID, .TRIM, .UPPER, .LOWER, .DATE, .YEAR, .MONTH, .DAY => value: {
            var values: [3]t.Value = undefined;
            for (args, values[0..args.len]) |arg, *value| value.* = try scalar(ctx, arg, depth);
            for (values[0..args.len]) |value| if (value == .err) break :value .{ .value = value };
            break :value .{ .value = try applyScalar(ctx, function, values[0..args.len]) };
        },
    };
}

/// A missing third argument is FALSE. The branch may itself be a range.
fn choose(ctx: Context, args: []const *const ast.Expr, depth: u32) anyerror!Operand {
    const condition = try scalar(ctx, args[0], depth);
    if (condition == .err) return .{ .value = condition };
    if (try toBool(condition)) return operand(ctx, args[1], depth);
    if (args.len == 3) return operand(ctx, args[2], depth);
    return .{ .value = .{ .boolean = false } };
}

fn ifError(ctx: Context, args: []const *const ast.Expr, depth: u32) anyerror!t.Value {
    const value = try scalar(ctx, args[0], depth);
    if (value != .err or value.err.code == .cycle) return value;
    return scalar(ctx, args[1], depth);
}

/// Text and booleans are skipped in a reference but converted when given
/// directly, so SUM("5", TRUE) is 6. COUNT ignores what does not convert.
fn aggregate(ctx: Context, function: ast.Function, args: []const *const ast.Expr, depth: u32) anyerror!t.Value {
    var reducer: reduce.Reducer = try .init(function, .simd);
    for (args) |arg| switch (try operand(ctx, arg, depth)) {
        .range => |range| {
            var cells: Cells = .init(range);
            while (cells.next()) |address| reducer.add(try readCell(ctx, address));
        },
        .value => |value| switch (value) {
            .blank, .number, .date, .err => reducer.add(value),
            .text, .boolean => if (function == .COUNTA)
                reducer.add(value)
            else if (toNumber(value)) |x|
                reducer.add(.{ .number = x })
            else |err| if (function != .COUNT) reducer.add(try faultValue(err)),
        },
    };
    return reducer.finish();
}

/// Text and blanks are skipped in a reference. Nothing to test is #VALUE!.
fn logical(ctx: Context, function: ast.Function, args: []const *const ast.Expr, depth: u32) anyerror!t.Value {
    var result = function == .AND;
    var tested = false;
    var first_error: ?t.Value = null;
    for (args) |arg| {
        const target = try operand(ctx, arg, depth);
        var cells: ?Cells = if (target == .range) .init(target.range) else null;
        while (true) {
            const value = if (cells) |*c| try readCell(ctx, c.next() orelse break) else target.value;
            if (value == .err) {
                if (first_error == null) first_error = value;
            } else if (cells == null or (value != .text and value != .blank)) {
                if (toBool(value)) |truth| {
                    tested = true;
                    result = if (function == .AND) result and truth else result or truth;
                } else |err| if (first_error == null) {
                    first_error = try faultValue(err);
                }
            }
            if (cells == null) break;
        }
    }
    return first_error orelse if (tested) .{ .boolean = result } else error.FormulaValue;
}

fn concat(ctx: Context, args: []const *const ast.Expr, depth: u32) anyerror!t.Value {
    var joined: std.ArrayList(u8) = .empty;
    errdefer joined.deinit(ctx.arena);
    var first_error: ?t.Value = null;
    for (args) |arg| {
        const target = try operand(ctx, arg, depth);
        var cells: ?Cells = if (target == .range) .init(target.range) else null;
        while (true) {
            const value = if (cells) |*c| try readCell(ctx, c.next() orelse break) else target.value;
            if (first_error == null) {
                if (value == .err) {
                    first_error = value;
                } else {
                    var buffer: [64]u8 = undefined;
                    const piece = writeText(&buffer, value);
                    if (joined.items.len + piece.len > max_text_bytes) {
                        first_error = failure(.value);
                    } else try joined.appendSlice(ctx.arena, piece);
                }
            }
            if (cells == null) break;
        }
    }
    if (first_error) |err| {
        joined.deinit(ctx.arena);
        return err;
    }
    return .{ .text = try joined.toOwnedSlice(ctx.arena) };
}

/// Row or column 0, or a column left out of a wide range, selects all of it.
fn index(ctx: Context, args: []const *const ast.Expr, depth: u32) anyerror!Operand {
    const target = try operand(ctx, args[0], depth);
    const row_value = try scalar(ctx, args[1], depth);
    const col_value: ?t.Value = if (args.len == 3) try scalar(ctx, args[2], depth) else null;
    if (target == .value and target.value == .err) return target;
    if (row_value == .err) return .{ .value = row_value };
    if (col_value) |value| if (value == .err) return .{ .value = value };
    if (target == .value) return error.FormulaValue;

    const range = target.range;
    const height = range.last.row - range.first.row + 1;
    const width = range.last.col - range.first.col + 1;
    var row = try toWhole(row_value);
    var col = if (col_value) |value| try toWhole(value) else 0;
    if (col_value == null and height == 1) {
        col = row;
        row = 1;
    }
    if (row < 0 or col < 0) return error.FormulaValue;
    if (row > height or col > width) return error.FormulaRef;
    var picked = range;
    if (row > 0) {
        picked.first.row += @intCast(row - 1);
        picked.last.row = picked.first.row;
    }
    if (col > 0) {
        picked.first.col += @intCast(col - 1);
        picked.last.col = picked.first.col;
    }
    return .{ .range = picked };
}

/// The sum range is anchored at its first cell and takes the shape of the
/// tested range. An error in a tested cell is not returned: it equals no
/// criterion, so like a blank it matches only "<>" conditions.
fn aggregateIf(ctx: Context, function: ast.Function, args: []const *const ast.Expr, depth: u32) anyerror!t.Value {
    const target = try operand(ctx, args[0], depth);
    const wanted = try scalar(ctx, args[1], depth);
    const source = if (args.len == 3) try operand(ctx, args[2], depth) else target;
    if (target == .value and target.value == .err) return target.value;
    if (wanted == .err) return wanted;
    if (source == .value and source.value == .err) return source.value;
    if (target == .value or source == .value) return error.FormulaValue;

    const tested = target.range;
    const summed = source.range;
    _ = t.CellCoord.init(
        @as(usize, summed.first.row) + (tested.last.row - tested.first.row),
        @as(usize, summed.first.col) + (tested.last.col - tested.first.col),
    ) catch return error.FormulaRef;

    const criterion: Criterion = .init(wanted);
    var matches: u64 = 0;
    var sum: reduce.Reducer = try .init(.SUM, .simd);
    var cells: Cells = .init(tested);
    while (cells.next()) |address| {
        const value = try readCell(ctx, address);
        if (!criterion.accepts(value)) continue;
        matches += 1;
        if (function == .COUNTIF) continue;
        sum.add(if (args.len == 2) value else try readCell(ctx, .{ .sheet = summed.sheet, .cell = .{
            .row = summed.first.row + (address.cell.row - tested.first.row),
            .col = summed.first.col + (address.cell.col - tested.first.col),
        } }));
    }
    return if (function == .COUNTIF) .{ .number = @floatFromInt(matches) } else sum.finish();
}

/// A criterion is a value, or text with an optional comparison in front.
/// Equality also accepts text spelled the same, so "00123" finds that ID as
/// well as the number 123. "=" alone finds blank cells, "<>" everything else, errors included.
const Criterion = struct {
    op: ast.Binary = .eq,
    key: t.Value,
    /// What followed the comparison, when the criterion was text.
    spelling: ?[]const u8 = null,
    explicit: bool = false,

    fn init(wanted: t.Value) Criterion {
        if (wanted == .blank) return .{ .key = .{ .number = 0 } };
        if (wanted != .text) return .{ .key = wanted };
        const prefixes = [_]struct { []const u8, ast.Binary }{
            .{ ">=", .ge }, .{ "<=", .le }, .{ "<>", .ne }, .{ ">", .gt }, .{ "<", .lt }, .{ "=", .eq },
        };
        for (prefixes) |prefix| if (std.mem.startsWith(u8, wanted.text, prefix[0])) {
            const rest = wanted.text[prefix[0].len..];
            return .{ .op = prefix[1], .key = typed(rest), .spelling = rest, .explicit = true };
        };
        return .{ .key = typed(wanted.text), .spelling = wanted.text };
    }

    fn typed(text: []const u8) t.Value {
        if (parseNumber(text)) |x| if (std.math.isFinite(x)) return .{ .number = x };
        if (parseBool(text)) |truth| return .{ .boolean = truth };
        if (parseDate(text)) |date| return .{ .date = date };
        return .{ .text = text };
    }

    fn accepts(self: Criterion, cell: t.Value) bool {
        return switch (self.op) {
            .eq => self.equals(cell),
            .ne => !self.equals(cell),
            else => {
                if (self.spelling) |text| if (text.len == 0) return false;
                const found = orderSameKind(cell, self.key) orelse return false;
                return switch (self.op) {
                    .lt => found == .lt,
                    .le => found != .gt,
                    .gt => found == .gt,
                    .ge => found != .lt,
                    else => unreachable,
                };
            },
        };
    }

    fn equals(self: Criterion, cell: t.Value) bool {
        if (self.spelling) |text| {
            if (text.len == 0) return cell == .blank or (!self.explicit and cell == .text and cell.text.len == 0);
            if (cell == .text and orderText(cell.text, text) == .eq) return true;
        }
        return orderSameKind(cell, self.key) == .eq;
    }
};

const Search = enum { exact, ascending, descending };

/// Position of the match in a one-column or one-row range. Cells of another
/// kind, blanks and errors are passed over. A sorted search returns the last
/// cell before the first one past the key.
fn find(ctx: Context, range: t.Range, wanted: t.Value, search: Search) anyerror!u32 {
    const key: t.Value = if (wanted == .blank) .{ .number = 0 } else wanted;
    var found: ?u32 = null;
    var position: u32 = 0;
    var cells: Cells = .init(range);
    while (cells.next()) |address| : (position += 1) {
        const cell_order = orderSameKind(try readCell(ctx, address), key) orelse continue;
        switch (search) {
            .exact => if (cell_order == .eq) return position,
            .ascending => if (cell_order == .gt) break else {
                found = position;
            },
            .descending => if (cell_order == .lt) break else {
                found = position;
            },
        }
    }
    return found orelse error.FormulaNotFound;
}

fn match(ctx: Context, args: []const *const ast.Expr, depth: u32) anyerror!t.Value {
    const key = try scalar(ctx, args[0], depth);
    const target = try operand(ctx, args[1], depth);
    const mode: t.Value = if (args.len == 3) try scalar(ctx, args[2], depth) else .{ .number = 1 };
    if (key == .err) return key;
    if (target == .value and target.value == .err) return target.value;
    if (mode == .err) return mode;
    if (target == .value) return error.FormulaValue;
    const kind = try toNumber(mode);
    const range = target.range;
    if (range.first.row != range.last.row and range.first.col != range.last.col) return error.FormulaNotFound;
    const position = try find(ctx, range, key, if (kind == 0) .exact else if (kind > 0) .ascending else .descending);
    return .{ .number = @floatFromInt(position + 1) };
}

fn vlookup(ctx: Context, args: []const *const ast.Expr, depth: u32) anyerror!t.Value {
    const key = try scalar(ctx, args[0], depth);
    const target = try operand(ctx, args[1], depth);
    const column = try scalar(ctx, args[2], depth);
    const sorted: t.Value = if (args.len == 4) try scalar(ctx, args[3], depth) else .{ .boolean = true };
    if (key == .err) return key;
    if (target == .value and target.value == .err) return target.value;
    if (column == .err) return column;
    if (sorted == .err) return sorted;
    if (target == .value) return error.FormulaValue;
    const range = target.range;
    const offset = try toWhole(column) - 1;
    if (offset < 0) return error.FormulaValue;
    if (offset > range.last.col - range.first.col) return error.FormulaRef;
    var keys = range;
    keys.last.col = keys.first.col;
    const row = try find(ctx, keys, key, if (try toBool(sorted)) .ascending else .exact);
    return readCell(ctx, .{ .sheet = range.sheet, .cell = .{
        .row = range.first.row + row,
        .col = range.first.col + @as(u16, @intCast(offset)),
    } });
}

/// Arguments are already evaluated and none is an error.
fn applyScalar(ctx: Context, function: ast.Function, args: []const t.Value) anyerror!t.Value {
    switch (function) {
        .ABS => return number(@abs(try toNumber(args[0]))),
        .ROUND => return number(roundTo(try toNumber(args[0]), if (args.len == 2) try toWhole(args[1]) else 0)),
        .NOT => return .{ .boolean = !try toBool(args[0]) },
        .LEN => {
            var chars: Chars = .{ .bytes = try toText(ctx, args[0]) };
            return .{ .number = @floatFromInt(chars.skip(std.math.maxInt(i64))) };
        },
        .LEFT, .RIGHT, .MID => {
            const text = try toText(ctx, args[0]);
            const start = if (function == .MID) try toWhole(args[1]) - 1 else 0;
            const count = if (args.len > 1) try toWhole(args[args.len - 1]) else 1;
            if (start < 0 or count < 0) return error.FormulaValue;
            var chars: Chars = .{ .bytes = text };
            if (function == .RIGHT) {
                const length = chars.skip(std.math.maxInt(i64));
                chars.at = 0;
                _ = chars.skip(length - @min(length, count));
                return .{ .text = text[chars.at..] };
            }
            _ = chars.skip(start);
            const from = chars.at;
            _ = chars.skip(count);
            return .{ .text = text[from..chars.at] };
        },
        .TRIM => return .{ .text = try trim(ctx, try toText(ctx, args[0])) },
        .UPPER, .LOWER => {
            const text = try toText(ctx, args[0]);
            var out: std.ArrayList(u8) = try .initCapacity(ctx.arena, text.len);
            errdefer out.deinit(ctx.arena);
            var chars: Chars = .{ .bytes = text };
            while (chars.next()) |char| {
                const from = codepoint(char);
                const to = if (function == .UPPER) upper(from) else lower(from);
                var encoded: [4]u8 = undefined;
                const changed = if (from == to) char else encoded[0 .. std.unicode.utf8Encode(to, &encoded) catch unreachable];
                try out.appendSlice(ctx.arena, changed);
            }
            return .{ .text = try out.toOwnedSlice(ctx.arena) };
        },
        .DATE => {
            // The year is taken as written. Months and days roll over, so
            // DATE(2026,14,1) is 2027-02-01 and day 0 ends the month before.
            const year = try toWhole(args[0]);
            const month = try toWhole(args[1]);
            const day = try toWhole(args[2]);
            if (year < 1 or year > 9999 or @abs(month) > 1_000_000) return error.FormulaNumber;
            const months = year * 12 + month - 1;
            const first: reduce.Date = .{ .year = @intCast(@divFloor(months, 12)), .month = @intCast(@mod(months, 12) + 1), .day = 1 };
            return .{ .date = reduce.dateFromSerial(reduce.serialFromDate(first) + day - 1) orelse return error.FormulaNumber };
        },
        .YEAR, .MONTH, .DAY => {
            const date = if (args[0] == .date) args[0].date else try serialToDate(@floor(try toNumber(args[0])));
            return .{ .number = switch (function) {
                .YEAR => @floatFromInt(date.year),
                .MONTH => @floatFromInt(date.month),
                else => @floatFromInt(date.day),
            } };
        },
        else => unreachable, // `call` handles functions that read ranges or skip arguments.
    }
}

/// Row-major addresses of a range.
const Cells = struct {
    range: t.Range,
    row: u32,
    col: u16,

    fn init(range: t.Range) Cells {
        return .{ .range = range, .row = range.first.row, .col = range.first.col };
    }

    fn next(self: *Cells) ?t.Address {
        if (self.row > self.range.last.row) return null;
        const address: t.Address = .{ .sheet = self.range.sheet, .cell = .{ .row = self.row, .col = self.col } };
        if (self.col == self.range.last.col) {
            self.col = self.range.first.col;
            self.row += 1;
        } else self.col += 1;
        return address;
    }
};

// Conversion. Callers return errors as they are before converting.

fn toNumber(value: t.Value) Fault!f64 {
    switch (value) {
        .blank => return 0,
        .number => |x| return x,
        .boolean => |truth| return if (truth) 1 else 0,
        .date => |date| return @floatFromInt(reduce.serialFromDate(date)),
        .text => |text| {
            if (parseNumber(text)) |x| return if (std.math.isFinite(x)) x else error.FormulaNumber;
            if (parseDate(text)) |date| return @floatFromInt(reduce.serialFromDate(date));
            return error.FormulaValue;
        },
        .err => unreachable,
    }
}

/// Truncates toward zero. Clamped far outside every index, length and date.
fn toWhole(value: t.Value) Fault!i64 {
    return @trunc(std.math.clamp(try toNumber(value), -1e12, 1e12));
}

/// Of text, only TRUE and FALSE convert.
fn toBool(value: t.Value) Fault!bool {
    return switch (value) {
        .text => |text| parseBool(text) orelse error.FormulaValue,
        else => try toNumber(value) != 0,
    };
}

fn toText(ctx: Context, value: t.Value) ![]const u8 {
    if (value == .text) return value.text;
    var buffer: [64]u8 = undefined;
    return ctx.arena.dupe(u8, writeText(&buffer, value));
}

/// Text is returned as is; anything else is written into the buffer.
fn writeText(buffer: *[64]u8, value: t.Value) []const u8 {
    return switch (value) {
        .blank => "",
        .text => |text| text,
        .boolean => |truth| if (truth) "TRUE" else "FALSE",
        .number => |x| writeNumber(buffer, x),
        .date => |date| std.fmt.bufPrint(buffer, "{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u32, @intCast(@max(date.year, 0))), date.month, date.day }) catch unreachable,
        .err => unreachable,
    };
}

fn joinText(ctx: Context, pieces: []const []const u8) !t.Value {
    var length: usize = 0;
    for (pieces) |piece| length += piece.len;
    if (length > max_text_bytes) return error.FormulaValue;
    return .{ .text = try std.mem.concat(ctx.arena, u8, pieces) };
}

fn isDate(value: t.Value) bool {
    return value == .date or (value == .text and parseDate(value.text) != null);
}

fn serialToDate(serial: f64) Fault!reduce.Date {
    const day: i64 = @trunc(std.math.clamp(serial, -1e12, 1e12));
    return reduce.dateFromSerial(day) orelse error.FormulaNumber;
}

/// Digits with one optional dot, sign and exponent. `parseFloat` alone would
/// also take "0x10", "1_000", "inf" and "nan".
fn parseNumber(raw: []const u8) ?f64 {
    const text = std.mem.trim(u8, raw, &std.ascii.whitespace);
    var i: usize = 0;
    if (i < text.len and (text[i] == '+' or text[i] == '-')) i += 1;
    var digits: usize = 0;
    var dots: usize = 0;
    while (i < text.len) : (i += 1) {
        if (std.ascii.isDigit(text[i])) digits += 1 else if (text[i] == '.') dots += 1 else break;
    }
    if (digits == 0 or dots > 1) return null;
    if (i < text.len) {
        if (text[i] != 'e' and text[i] != 'E') return null;
        i += 1;
        if (i < text.len and (text[i] == '+' or text[i] == '-')) i += 1;
        if (i == text.len) return null;
        for (text[i..]) |char| if (!std.ascii.isDigit(char)) return null;
    }
    return std.fmt.parseFloat(f64, text) catch null;
}

fn parseBool(raw: []const u8) ?bool {
    const text = std.mem.trim(u8, raw, &std.ascii.whitespace);
    if (std.ascii.eqlIgnoreCase(text, "TRUE")) return true;
    if (std.ascii.eqlIgnoreCase(text, "FALSE")) return false;
    return null;
}

/// YYYY-MM-DD naming a real day.
fn parseDate(raw: []const u8) ?reduce.Date {
    const text = std.mem.trim(u8, raw, &std.ascii.whitespace);
    if (text.len != 10 or text[4] != '-' or text[7] != '-') return null;
    for (text, 0..) |char, i| if (i != 4 and i != 7 and !std.ascii.isDigit(char)) return null;
    const date: reduce.Date = .{
        .year = std.fmt.parseInt(i32, text[0..4], 10) catch return null,
        .month = std.fmt.parseInt(u8, text[5..7], 10) catch return null,
        .day = std.fmt.parseInt(u8, text[8..10], 10) catch return null,
    };
    if (date.month < 1 or date.month > 12 or date.day < 1) return null;
    // A day past the end of its month would come back as another date.
    const real = reduce.dateFromSerial(reduce.serialFromDate(date)) orelse return null;
    return if (std.meta.eql(real, date)) date else null;
}

// Comparison

/// Orders any two values. A blank takes the empty value of the other's kind.
fn order(a: t.Value, b: t.Value) std.math.Order {
    if (a == .blank and b == .blank) return .eq;
    const left = if (a == .blank) emptyLike(b) else a;
    const right = if (b == .blank) emptyLike(a) else b;
    return orderSameKind(left, right) orelse std.math.order(rank(left), rank(right));
}

fn emptyLike(value: t.Value) t.Value {
    return switch (value) {
        .text => .{ .text = "" },
        .boolean => .{ .boolean = false },
        else => .{ .number = 0 },
    };
}

fn rank(value: t.Value) u8 {
    return switch (value) {
        .blank, .number, .date => 0,
        .text => 1,
        .boolean => 2,
        .err => 3,
    };
}

/// Null when the two are not comparable, which is always so for blanks and errors.
fn orderSameKind(a: t.Value, b: t.Value) ?std.math.Order {
    if (a == .blank or b == .blank or a == .err or b == .err) return null;
    if (a == .text and b == .text) return orderText(a.text, b.text);
    if (a == .boolean and b == .boolean) return std.math.order(@intFromBool(a.boolean), @intFromBool(b.boolean));
    const both_numbers = rank(a) == 0 and rank(b) == 0;
    const date_and_iso = (a == .date and isDate(b)) or (b == .date and isDate(a));
    if (!both_numbers and !date_and_iso) return null;
    return std.math.order(toNumber(a) catch return null, toNumber(b) catch return null);
}

fn orderText(a: []const u8, b: []const u8) std.math.Order {
    var left: Chars = .{ .bytes = a };
    var right: Chars = .{ .bytes = b };
    while (true) {
        const x = left.next() orelse return if (right.next() == null) .eq else .lt;
        const y = right.next() orelse return .gt;
        const found = std.math.order(lower(codepoint(x)), lower(codepoint(y)));
        if (found != .eq) return found;
    }
}

// Text

/// Steps through code points. A byte that is not valid UTF-8 stands alone.
const Chars = struct {
    bytes: []const u8,
    at: usize = 0,

    fn next(self: *Chars) ?[]const u8 {
        if (self.at == self.bytes.len) return null;
        const rest = self.bytes[self.at..];
        var length: usize = std.unicode.utf8ByteSequenceLength(rest[0]) catch 1;
        if (length > rest.len or !std.unicode.utf8ValidateSlice(rest[0..length])) length = 1;
        self.at += length;
        return rest[0..length];
    }

    /// Returns how many were there to skip.
    fn skip(self: *Chars, count: i64) i64 {
        var skipped: i64 = 0;
        while (skipped < count and self.next() != null) skipped += 1;
        return skipped;
    }
};

/// A malformed byte maps above Unicode, so it equals only itself.
fn codepoint(char: []const u8) u21 {
    if (char.len == 1) return if (char[0] < 0x80) char[0] else 0x110000 + @as(u21, char[0]);
    return std.unicode.utf8Decode(char) catch unreachable; // `Chars` validated it.
}

/// Drops leading and trailing spaces and keeps one between words.
fn trim(ctx: Context, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(ctx.arena, text.len);
    errdefer out.deinit(ctx.arena);
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    while (words.next()) |word| {
        if (out.items.len > 0) try out.append(ctx.arena, ' ');
        try out.appendSlice(ctx.arena, word);
    }
    return out.toOwnedSlice(ctx.arena);
}

/// Lowercase ranges and the distance to their capitals.
const shifted_letters = [_]struct { first: u21, last: u21, to_upper: i32 }{
    .{ .first = 'a', .last = 'z', .to_upper = -32 },
    .{ .first = 0xE0, .last = 0xF6, .to_upper = -32 },
    .{ .first = 0xF8, .last = 0xFE, .to_upper = -32 },
    .{ .first = 0xFF, .last = 0xFF, .to_upper = 121 },
    .{ .first = 0x3AC, .last = 0x3AC, .to_upper = -38 },
    .{ .first = 0x3AD, .last = 0x3AF, .to_upper = -37 },
    .{ .first = 0x3B1, .last = 0x3C1, .to_upper = -32 },
    .{ .first = 0x3C3, .last = 0x3CB, .to_upper = -32 },
    .{ .first = 0x3CC, .last = 0x3CC, .to_upper = -64 },
    .{ .first = 0x3CD, .last = 0x3CE, .to_upper = -63 },
    .{ .first = 0x430, .last = 0x44F, .to_upper = -32 },
    .{ .first = 0x450, .last = 0x45F, .to_upper = -80 },
    .{ .first = 0x4CF, .last = 0x4CF, .to_upper = -15 },
    .{ .first = 0x561, .last = 0x586, .to_upper = -48 },
    .{ .first = 0xFF41, .last = 0xFF5A, .to_upper = -32 },
};

/// Ranges that start with a capital, each followed by its lowercase.
const paired_letters = [_][2]u21{
    .{ 0x100, 0x12F },   .{ 0x132, 0x137 }, .{ 0x139, 0x148 }, .{ 0x14A, 0x177 },
    .{ 0x179, 0x17E },   .{ 0x1A0, 0x1A5 }, .{ 0x1AF, 0x1B0 }, .{ 0x1CD, 0x1DC },
    .{ 0x1DE, 0x1EF },   .{ 0x1F8, 0x21F }, .{ 0x222, 0x233 }, .{ 0x460, 0x481 },
    .{ 0x48A, 0x4BF },   .{ 0x4C1, 0x4CE }, .{ 0x4D0, 0x52F }, .{ 0x1E00, 0x1E95 },
    .{ 0x1EA0, 0x1EFF },
};

fn upper(c: u21) u21 {
    for (shifted_letters) |range| {
        if (c >= range.first and c <= range.last) return @intCast(@as(i32, c) + range.to_upper);
    }
    for (paired_letters) |range| {
        if (c >= range[0] and c <= range[1]) return c - (c - range[0]) % 2;
    }
    return switch (c) {
        'ı' => 'I',
        'ſ' => 'S',
        'ς' => 'Σ',
        else => c,
    };
}

fn lower(c: u21) u21 {
    for (shifted_letters) |range| {
        const from = @as(i32, c) - range.to_upper;
        if (from >= range.first and from <= range.last) return @intCast(from);
    }
    for (paired_letters) |range| {
        if (c >= range[0] and c <= range[1]) return c + 1 - (c - range[0]) % 2;
    }
    return if (c == 'İ') 'i' else c;
}

// Decimal digits

/// d.ddd × 10^exponent without trailing zeros. Zero has no digits.
const Decimal = struct {
    digits: [24]u8 = undefined,
    len: usize = 0,
    exponent: i64 = 0,

    /// Null precision keeps the shortest digits that identify the number.
    fn of(x: f64, precision: ?usize) Decimal {
        var self: Decimal = .{};
        if (x == 0) return self;
        var buffer: [64]u8 = undefined;
        const text = std.fmt.float.render(&buffer, @abs(x), .{ .mode = .scientific, .precision = precision }) catch unreachable;
        const split = std.mem.findScalar(u8, text, 'e').?;
        for (text[0..split]) |char| if (char != '.') {
            self.digits[self.len] = char;
            self.len += 1;
        };
        while (self.len > 0 and self.digits[self.len - 1] == '0') self.len -= 1;
        self.exponent = std.fmt.parseInt(i64, text[split + 1 ..], 10) catch unreachable;
        return self;
    }
};

/// Text form of a number: 15 significant digits, with an exponent only for
/// very large or very small values.
fn writeNumber(buffer: *[64]u8, x: f64) []const u8 {
    var out: std.Io.Writer = .fixed(buffer);
    layOut(&out, .of(x, 14), x < 0) catch unreachable; // At most 40 bytes.
    return out.buffered();
}

fn layOut(out: *std.Io.Writer, decimal: Decimal, negative: bool) !void {
    const digits = decimal.digits[0..decimal.len];
    const exponent = decimal.exponent;
    if (digits.len == 0) return out.writeByte('0');
    if (negative) try out.writeByte('-');
    if (exponent < -9 or exponent > 20) {
        try out.writeByte(digits[0]);
        if (digits.len > 1) try out.print(".{s}", .{digits[1..]});
        return out.print("E{c}{d:0>2}", .{ @as(u8, if (exponent < 0) '-' else '+'), @abs(exponent) });
    }
    if (exponent < 0) {
        try out.writeAll("0.");
        try out.splatByteAll('0', @intCast(-exponent - 1));
        return out.writeAll(digits);
    }
    const whole: usize = @intCast(exponent + 1);
    if (digits.len > whole) return out.print("{s}.{s}", .{ digits[0..whole], digits[whole..] });
    try out.writeAll(digits);
    try out.splatByteAll('0', whole - digits.len);
}

/// Rounds halves away from zero as the number is written, so 2.675 to two
/// places is 2.68 although the stored binary value is slightly less.
fn roundTo(x: f64, places: i64) f64 {
    const decimal: Decimal = .of(x, null);
    const keep = decimal.exponent + 1 + places;
    if (keep >= decimal.len) return x;
    if (keep < 0) return 0;
    const kept: usize = @intCast(keep);
    var units: u64 = 0;
    for (decimal.digits[0..kept]) |digit| units = units * 10 + (digit - '0');
    if (decimal.digits[kept] >= '5') units += 1;
    var buffer: [64]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}e{d}", .{ units, -places }) catch unreachable;
    const rounded = std.fmt.parseFloat(f64, text) catch unreachable;
    return if (x < 0) -rounded else rounded;
}
