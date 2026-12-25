//! Owns formula token boundaries when the input grammar changes.
const std = @import("std");

pub const Token = struct {
    kind: enum { equals, number, end, unsupported },
    start: usize,
    end: usize,
};

pub const Lexer = struct {
    source: []const u8,
    offset: usize = 0,

    pub fn next(self: *Lexer) Token {
        while (self.offset < self.source.len and std.ascii.isWhitespace(self.source[self.offset])) self.offset += 1;
        const start = self.offset;
        if (start == self.source.len) return .{ .kind = .end, .start = start, .end = start };
        const ch = self.source[start];
        self.offset += 1;
        if (std.ascii.isDigit(ch)) {
            while (self.offset < self.source.len and std.ascii.isDigit(self.source[self.offset])) self.offset += 1;
            return .{ .kind = .number, .start = start, .end = self.offset };
        }
        return .{ .kind = if (ch == '=') .equals else .unsupported, .start = start, .end = self.offset };
    }
};
