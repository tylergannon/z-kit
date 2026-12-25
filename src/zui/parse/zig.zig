//! Locates Zig islands and validates each with the Zig parser in its original byte coordinates.
const std = @import("std");
const src = @import("../source.zig");

pub fn tree(s: *src.Source, span: src.Span, mode: std.zig.Ast.Mode) src.Error!std.zig.Ast {
    const bytes = try s.arena.dupeSentinel(u8, span.text(s), 0);
    const ast = try std.zig.Ast.parse(s.arena, bytes, .{ .mode = mode });
    if (ast.errors.len != 0) {
        const e = ast.errors[0];
        var msg = std.Io.Writer.Allocating.init(s.arena);
        ast.renderError(e, &msg.writer) catch return error.OutOfMemory;
        return s.fail(span.start + @min(bytes.len, ast.tokenStart(e.token) + ast.errorOffset(e)), "{s}", .{msg.written()});
    }
    return ast;
}

pub fn script(s: *src.Source, opener: usize, start: usize) src.Error!src.Span {
    var tokens = std.zig.Tokenizer.init(s.text[start..]);
    while (true) {
        const token = tokens.next();
        if (token.tag == .eof) return s.fail(opener, "unclosed <script>", .{});
        const at = start + token.loc.start;
        if (std.mem.startsWith(u8, s.text[at..], "</script>")) return .{ .start = start, .end = at };
    }
}

pub fn expression(s: *src.Source, opener: usize) src.Error!src.Span {
    const span: src.Span = .{ .start = opener + 1, .end = try closingBrace(s, opener) };
    _ = try tree(s, span, .zon);
    return span;
}

// The outer markup brace is implicit. Keep absolute offsets for nested Zig openers.
fn closingBrace(s: *src.Source, opener: usize) src.Error!usize {
    const start = opener + 1;
    var tokens = std.zig.Tokenizer.init(s.text[start..]);
    var nested: std.ArrayList(usize) = .empty;
    defer nested.deinit(s.arena);
    while (true) {
        const token = tokens.next();
        const at = start + token.loc.start;
        switch (token.tag) {
            .l_paren, .l_bracket, .l_brace => try nested.append(s.arena, at),
            .r_paren, .r_bracket, .r_brace => {
                const open = nested.pop() orelse {
                    if (token.tag == .r_brace) return at;
                    return s.fail(at, "unmatched '{c}' in expression", .{s.text[at]});
                };
                const expected: u8 = switch (s.text[open]) {
                    '(' => ')',
                    '[' => ']',
                    '{' => '}',
                    else => unreachable,
                };
                if (s.text[at] != expected) return s.fail(at, "expected '{c}' to close '{c}' at {f}, found '{c}'", .{
                    expected, s.text[open], s.position(open), s.text[at],
                });
            },
            .invalid => return s.fail(at, "invalid Zig token in expression", .{}),
            .eof => {
                const open = nested.pop() orelse return s.fail(opener, "unclosed expression", .{});
                return s.fail(open, "unclosed '{c}' in expression", .{s.text[open]});
            },
            else => {},
        }
    }
}
