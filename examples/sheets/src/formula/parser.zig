//! Owns formula syntax diagnostics at the boundary from source to arena-backed expressions.
const std = @import("std");
const ast = @import("ast.zig");
const t = @import("../types.zig");
const Lexer = @import("lexer.zig").Lexer;
const Token = @import("lexer.zig").Token;

const nesting_limit = 128;

/// Source includes '='. Retain the arena for as long as the expression is used.
/// Prefix signs bind tighter than postfix percent, which binds tighter than
/// power. Binary operators associate to the left, including power.
pub fn parse(arena: std.mem.Allocator, source: []const u8) !*const ast.Expr {
    if (!std.unicode.utf8ValidateSlice(source)) return error.InvalidUtf8;

    var lexer: Lexer = .{ .source = source };
    if (lexer.next().kind != .equals) return error.ExpectedFormula;
    var parser: Parser = .{ .arena = arena, .lexer = lexer, .token = undefined };
    try parser.advance();
    const result = try parser.expression(.comparison, 1);
    if (parser.token.kind != .end) return error.UnexpectedToken;
    return result.expr;
}

const Precedence = enum(u8) {
    comparison,
    concat,
    sum,
    product,
    power,
    percent,
    prefix,
};

const Infix = struct {
    op: ast.Binary,
    precedence: Precedence,

    fn from(kind: Token.Kind) ?Infix {
        return switch (kind) {
            .equals => .{ .op = .eq, .precedence = .comparison },
            .not_equal => .{ .op = .ne, .precedence = .comparison },
            .less => .{ .op = .lt, .precedence = .comparison },
            .less_equal => .{ .op = .le, .precedence = .comparison },
            .greater => .{ .op = .gt, .precedence = .comparison },
            .greater_equal => .{ .op = .ge, .precedence = .comparison },
            .ampersand => .{ .op = .concat, .precedence = .concat },
            .plus => .{ .op = .add, .precedence = .sum },
            .minus => .{ .op = .subtract, .precedence = .sum },
            .star => .{ .op = .multiply, .precedence = .product },
            .slash => .{ .op = .divide, .precedence = .product },
            .caret => .{ .op = .power, .precedence = .power },
            else => null,
        };
    }
};

const Parsed = struct {
    expr: *const ast.Expr,
    depth: usize,
};

const Parser = struct {
    arena: std.mem.Allocator,
    lexer: Lexer,
    token: Token,

    fn advance(self: *Parser) !void {
        self.token = self.lexer.next();
        switch (self.token.kind) {
            .invalid => return error.InvalidToken,
            .malformed_number => return error.InvalidNumber,
            .unterminated_quote => return error.UnterminatedQuote,
            .bare_date => return error.BareDate,
            else => {},
        }
    }

    fn take(self: *Parser, kind: Token.Kind) !bool {
        if (self.token.kind != kind) return false;
        try self.advance();
        return true;
    }

    fn tokenText(self: Parser) []const u8 {
        return self.lexer.source[self.token.start..self.token.end];
    }

    fn node(self: Parser, expr: ast.Expr, child_depth: usize) !Parsed {
        // Also bound the tree for recursive consumers. A flat left-associative
        // chain can produce a deep tree without nesting the parser.
        if (child_depth >= nesting_limit) return error.NestingLimit;
        const result = try self.arena.create(ast.Expr);
        result.* = expr;
        return .{ .expr = result, .depth = child_depth + 1 };
    }

    fn expression(self: *Parser, minimum: Precedence, depth: usize) ParseError!Parsed {
        if (depth > nesting_limit) return error.NestingLimit;
        var left = try self.primary(depth);
        while (true) {
            if (@backingInt(minimum) <= @backingInt(Precedence.percent) and try self.take(.percent)) {
                left = try self.node(.{ .unary = .{ .op = .percent, .operand = left.expr } }, left.depth);
                continue;
            }
            const infix = Infix.from(self.token.kind) orelse break;
            if (@backingInt(infix.precedence) < @backingInt(minimum)) break;
            try self.advance();
            const tighter: Precedence = @fromBackingInt(@intCast(@backingInt(infix.precedence) + 1));
            const right = try self.expression(tighter, depth + 1);
            left = try self.node(.{ .binary = .{
                .op = infix.op,
                .left = left.expr,
                .right = right.expr,
            } }, @max(left.depth, right.depth));
        }
        return left;
    }

    fn primary(self: *Parser, depth: usize) !Parsed {
        const spelling = self.tokenText();
        switch (self.token.kind) {
            .plus, .minus => {
                const op: ast.Unary = if (self.token.kind == .plus) .plus else .minus;
                try self.advance();
                const operand = try self.expression(.prefix, depth + 1);
                return self.node(.{ .unary = .{ .op = op, .operand = operand.expr } }, operand.depth);
            },
            .left_paren => {
                try self.advance();
                const result = try self.expression(.comparison, depth + 1);
                if (!try self.take(.right_paren)) return error.ExpectedClosingParen;
                return result;
            },
            .number => {
                const number = std.fmt.parseFloat(f64, spelling) catch return error.InvalidNumber;
                if (!std.math.isFinite(number)) return error.NumberOutOfRange;
                try self.advance();
                return self.node(.{ .literal = .{ .number = number } }, 0);
            },
            .text => {
                try self.advance();
                const value = try self.decodeQuoted(spelling, '"');
                return self.node(.{ .literal = .{ .text = value } }, 0);
            },
            .quoted_sheet => {
                try self.advance();
                if (!try self.take(.bang)) return error.ExpectedSheetSeparator;
                if (spelling.len == 2) return error.ExpectedSheetName;
                return self.qualifiedReference(try self.decodeQuoted(spelling, '\''));
            },
            .word => return self.word(spelling, depth),
            else => return error.ExpectedExpression,
        }
    }

    fn word(self: *Parser, spelling: []const u8, depth: usize) !Parsed {
        try self.advance();
        const has_dollar = std.mem.indexOfScalar(u8, spelling, '$') != null;
        if (!has_dollar) {
            if (try self.take(.bang)) return self.qualifiedReference(try self.arena.dupe(u8, spelling));
            if (try self.take(.left_paren)) return self.call(spelling, depth);
        }
        if (try parseRef(spelling, .local)) |first| return self.reference(first);
        if (has_dollar) return error.InvalidReference;
        if (std.ascii.eqlIgnoreCase(spelling, "TRUE")) return self.node(.{ .literal = .{ .boolean = true } }, 0);
        if (std.ascii.eqlIgnoreCase(spelling, "FALSE")) return self.node(.{ .literal = .{ .boolean = false } }, 0);
        return self.unknownName(spelling);
    }

    fn qualifiedReference(self: *Parser, name: []const u8) !Parsed {
        return self.reference(try self.requiredRef(.{ .named = name }));
    }

    fn reference(self: *Parser, first: ast.Ref) !Parsed {
        if (!try self.take(.colon)) return self.node(.{ .reference = first }, 0);
        // Preserve the written endpoint order and use one sheet for the rectangle.
        const last = try self.requiredRef(first.sheet);
        return self.node(.{ .range = .{ .first = first, .last = last } }, 0);
    }

    fn requiredRef(self: *Parser, sheet: ast.Sheet) !ast.Ref {
        if (self.token.kind != .word) return error.ExpectedReference;
        const ref = try parseRef(self.tokenText(), sheet) orelse return error.ExpectedReference;
        try self.advance();
        return ref;
    }

    fn call(self: *Parser, spelling: []const u8, depth: usize) !Parsed {
        const function = findFunction(spelling);
        var args: std.ArrayList(*const ast.Expr) = .empty;
        var args_depth: usize = 0;
        if (!try self.take(.right_paren)) {
            while (true) {
                const arg = try self.expression(.comparison, depth + 1);
                if (function != null) {
                    try args.append(self.arena, arg.expr);
                    args_depth = @max(args_depth, arg.depth);
                }
                if (!try self.take(.comma)) break;
            }
            if (!try self.take(.right_paren)) return error.ExpectedClosingParen;
        }
        // Unknown calls still have to contain a syntactically valid argument list.
        if (function) |known| {
            return self.node(.{ .call = .{ .function = known, .args = args.items } }, args_depth);
        }
        return self.unknownName(spelling);
    }

    fn unknownName(self: Parser, spelling: []const u8) !Parsed {
        return self.node(.{ .unknown_name = try self.arena.dupe(u8, spelling) }, 0);
    }

    fn decodeQuoted(self: Parser, spelling: []const u8, quote: u8) ![]const u8 {
        const contents = spelling[1 .. spelling.len - 1];
        const escapes = std.mem.count(u8, contents, &.{ quote, quote });
        const decoded = try self.arena.alloc(u8, contents.len - escapes);
        var offset: usize = 0;
        for (decoded) |*ch| {
            ch.* = contents[offset];
            offset += if (ch.* == quote) @as(usize, 2) else 1;
        }
        return decoded;
    }
};

const ParseError = error{
    OutOfMemory,
    OutOfBounds,
    InvalidToken,
    InvalidNumber,
    UnterminatedQuote,
    BareDate,
    NestingLimit,
    ExpectedClosingParen,
    NumberOutOfRange,
    ExpectedSheetSeparator,
    ExpectedSheetName,
    ExpectedExpression,
    InvalidReference,
    ExpectedReference,
};

fn findFunction(spelling: []const u8) ?ast.Function {
    for (std.enums.values(ast.Function)) |function| {
        if (std.ascii.eqlIgnoreCase(spelling, @tagName(function))) return function;
    }
    return null;
}

fn parseRef(spelling: []const u8, sheet: ast.Sheet) !?ast.Ref {
    const absolute_col = spelling[0] == '$';
    const letters_start: usize = @intFromBool(absolute_col);
    var letters_end = letters_start;
    while (letters_end < spelling.len and std.ascii.isAlphabetic(spelling[letters_end])) {
        letters_end += 1;
    }
    if (letters_end == letters_start or letters_end == spelling.len) return null;
    const absolute_row = spelling[letters_end] == '$';
    const digits_start = letters_end + @intFromBool(absolute_row);
    const digits = spelling[digits_start..];
    if (digits.len == 0) return null;
    for (digits) |ch| {
        if (!std.ascii.isDigit(ch)) return null;
    }

    // Before each step the accumulated value is already bounded, so neither
    // multiplication can overflow, even for cell-like tokens of arbitrary length.
    var col: usize = 0;
    for (spelling[letters_start..letters_end]) |ch| {
        col = col * 26 + (std.ascii.toUpper(ch) - 'A' + 1);
        if (col > t.WorkbookLimits.columns) return error.OutOfBounds;
    }
    var row: usize = 0;
    for (digits) |ch| {
        row = row * 10 + (ch - '0');
        if (row > t.WorkbookLimits.rows) return error.OutOfBounds;
    }
    if (row == 0) return error.OutOfBounds;
    return .{
        .sheet = sheet,
        .cell = try t.CellCoord.init(row - 1, col - 1),
        .absolute_row = absolute_row,
        .absolute_col = absolute_col,
    };
}
