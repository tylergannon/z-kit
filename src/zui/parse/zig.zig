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

// The contract accepts simple braced expressions. Delimiter balancing is the parser trial.
pub fn expression(s: *src.Source, opener: usize) src.Error!src.Span {
    const end = std.mem.indexOfScalarPos(u8, s.text, opener + 1, '}') orelse return s.fail(opener, "unclosed expression", .{});
    const span: src.Span = .{ .start = opener + 1, .end = end };
    _ = try tree(s, span, .zon);
    return span;
}
