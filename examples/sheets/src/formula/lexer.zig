//! Owns formula token boundaries when the input grammar changes.
const std = @import("std");

pub const Token = struct {
    pub const Kind = enum {
        end,
        invalid,
        malformed_number,
        unterminated_quote,
        bare_date,
        number,
        text,
        quoted_sheet,
        word,
        equals,
        not_equal,
        less,
        less_equal,
        greater,
        greater_equal,
        plus,
        minus,
        star,
        slash,
        caret,
        percent,
        ampersand,
        left_paren,
        right_paren,
        comma,
        colon,
        bang,
    };

    kind: Kind,
    start: usize,
    end: usize,
};

pub const Lexer = struct {
    source: []const u8,
    offset: usize = 0,

    pub fn next(self: *Lexer) Token {
        while (std.ascii.isWhitespace(self.peek())) self.offset += 1;
        const start = self.offset;
        if (start == self.source.len) return .{ .kind = .end, .start = start, .end = start };
        const ch = self.source[start];
        self.offset += 1;
        const kind: Token.Kind = switch (ch) {
            '0'...'9' => if (looksLikeIsoDate(self.source[start..])) .bare_date else self.number(),
            '.' => if (std.ascii.isDigit(self.peek())) self.number() else .invalid,
            '"' => self.quoted('"', .text),
            '\'' => self.quoted('\'', .quoted_sheet),
            '=' => .equals,
            '<' => if (self.take('=')) .less_equal else if (self.take('>')) .not_equal else .less,
            '>' => if (self.take('=')) .greater_equal else .greater,
            '+' => .plus,
            '-' => .minus,
            '*' => .star,
            '/' => .slash,
            '^' => .caret,
            '%' => .percent,
            '&' => .ampersand,
            '(' => .left_paren,
            ')' => .right_paren,
            ',' => .comma,
            ':' => .colon,
            '!' => .bang,
            else => if (isWordStart(ch)) self.word() else .invalid,
        };
        if (kind == .bare_date) self.offset = start + 10;
        return .{ .kind = kind, .start = start, .end = self.offset };
    }

    fn peek(self: Lexer) u8 {
        return if (self.offset < self.source.len) self.source[self.offset] else 0;
    }

    fn take(self: *Lexer, ch: u8) bool {
        if (self.peek() != ch) return false;
        self.offset += 1;
        return true;
    }

    fn number(self: *Lexer) Token.Kind {
        // next() already consumed the first digit or the leading decimal point.
        if (self.source[self.offset - 1] != '.') {
            while (std.ascii.isDigit(self.peek())) self.offset += 1;
            _ = self.take('.');
        }
        while (std.ascii.isDigit(self.peek())) self.offset += 1;
        if (self.take('e') or self.take('E')) {
            _ = self.take('+') or self.take('-');
            if (!std.ascii.isDigit(self.peek())) return .malformed_number;
            while (std.ascii.isDigit(self.peek())) self.offset += 1;
        }
        return .number;
    }

    fn quoted(self: *Lexer, quote: u8, kind: Token.Kind) Token.Kind {
        while (self.offset < self.source.len) {
            const ch = self.source[self.offset];
            self.offset += 1;
            if (ch == quote and !self.take(quote)) return kind;
        }
        return .unterminated_quote;
    }

    fn word(self: *Lexer) Token.Kind {
        while (isWordStart(self.peek()) or std.ascii.isDigit(self.peek()) or self.peek() == '.') {
            self.offset += 1;
        }
        return .word;
    }
};

fn isWordStart(ch: u8) bool {
    // UTF-8 is validated once by the parser. A1 column letters are always ASCII.
    return std.ascii.isAlphabetic(ch) or ch == '_' or ch == '$' or ch >= 0x80;
}

fn looksLikeIsoDate(source: []const u8) bool {
    if (source.len < 10) return false;
    for (source[0..10], 0..) |ch, i| {
        if (i == 4 or i == 7) {
            if (ch != '-') return false;
        } else if (!std.ascii.isDigit(ch)) return false;
    }
    // A longer day operand can be subtraction, for example 2026-03-100 or 2026-03-01.5.
    if (source.len == 10) return true;
    const next = source[10];
    return !std.ascii.isDigit(next) and next != '.' and next != 'e' and next != 'E';
}
