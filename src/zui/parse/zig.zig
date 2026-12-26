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
        if (token.tag != .angle_bracket_left) continue;
        const at = start + token.loc.start;
        if (std.mem.startsWith(u8, s.text[at..], "</script>")) return .{ .start = start, .end = at };
    }
}

/// Scan after any template prefix. Header callers need only outer tokens,
/// including paired delimiters and the final '}', in authored coordinates.
pub fn braced(s: *src.Source, opener: usize, start: usize, header: ?*std.ArrayList(std.zig.Token)) src.Error!src.Span {
    var tokens = std.zig.Tokenizer.init(s.text[start..]);
    var nested: std.ArrayList(usize) = .empty;
    defer nested.deinit(s.arena);
    while (true) {
        const token = tokens.next();
        const at = start + token.loc.start;
        const outer = nested.items.len == 0;
        switch (token.tag) {
            .l_paren, .l_bracket, .l_brace => try nested.append(s.arena, at),
            .r_paren, .r_bracket, .r_brace => close: {
                if (outer) {
                    if (token.tag != .r_brace) return s.fail(at, "unmatched '{c}' in expression", .{s.text[at]});
                    break :close;
                }
                const open = nested.pop().?;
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
        if (header) |list| {
            if (outer or nested.items.len == 0) try list.append(s.arena, .{
                .tag = token.tag,
                .loc = .{ .start = at, .end = start + token.loc.end },
            });
        }
        if (outer and token.tag == .r_brace) return .{ .start = start, .end = at };
    }
}
