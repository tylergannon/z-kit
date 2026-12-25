//! Parses markup structure without resolving tag names or interpreting Zig values.
const std = @import("std");
const src = @import("../source.zig");
const ast = @import("../syntax.zig");
const zig = @import("zig.zig");
const white = " \t\r\n";

pub fn parse(s: *src.Source) src.Error!ast.Component {
    var p: Parser = .{ .s = s, .bytes = s.text };
    _ = p.take("\xef\xbb\xbf");
    p.space();
    var script: ?src.Span = null;
    const begin = p.i;
    if (p.take("<script lang=\"zig\">")) {
        script = try zig.script(s, begin, p.i);
        p.i = script.?.end + "</script>".len;
    }
    const nodes = try p.body(null, 0);
    if (nodes.len == 0) return s.fail(p.i, "expected markup", .{});
    return .{ .script = script, .body = nodes };
}

const Parser = struct {
    s: *src.Source,
    bytes: [:0]const u8,
    i: usize = 0,

    fn take(p: *Parser, prefix: []const u8) bool {
        if (!std.mem.startsWith(u8, p.bytes[p.i..], prefix)) return false;
        p.i += prefix.len;
        return true;
    }

    fn space(p: *Parser) void {
        while (p.i < p.bytes.len and std.ascii.isWhitespace(p.bytes[p.i])) p.i += 1;
    }

    fn name(p: *Parser) src.Error!src.Span {
        const start = p.i;
        if (!std.ascii.isAlphabetic(p.bytes[p.i]) and p.bytes[p.i] != '_') return p.s.fail(p.i, "expected name", .{});
        while (std.ascii.isAlphanumeric(p.bytes[p.i]) or p.bytes[p.i] == '_' or p.bytes[p.i] == '-') p.i += 1;
        return .{ .start = start, .end = p.i };
    }

    fn expr(p: *Parser) src.Error!src.Span {
        const span = try zig.expression(p.s, p.i);
        p.i = span.end + 1;
        return span;
    }

    fn attr(p: *Parser) src.Error!ast.Attribute {
        const key = try p.name();
        var a: ast.Attribute = .{ .name = key, .value = .flag };
        if (std.mem.eql(u8, key.text(p.s), "style")) return p.s.fail(key.start, "inline styles are unsupported, use class", .{});
        if (p.take(":")) {
            if (std.mem.eql(u8, key.text(p.s), "bind")) a.directive = .bind else if (std.mem.eql(u8, key.text(p.s), "class")) a.directive = .class else return p.s.fail(key.start, "unknown directive", .{});
            a.name = try p.name();
        }
        p.space();
        if (!p.take("=")) return a;
        p.space();
        if (p.take("\"")) {
            const end = std.mem.indexOfScalarPos(u8, p.bytes, p.i, '"') orelse return p.s.fail(p.i - 1, "unclosed attribute string", .{});
            a.value = .{ .literal = .{ .start = p.i, .end = end } };
            p.i = end + 1;
        } else if (p.bytes[p.i] == '{') {
            a.value = .{ .expr = try p.expr() };
        } else return p.s.fail(p.i, "expected quoted value or expression", .{});
        return a;
    }

    fn tag(p: *Parser, depth: usize) src.Error!ast.Tag {
        const key = try p.name();
        if (std.mem.eql(u8, key.text(p.s), "style")) return p.s.fail(key.start, "<style> is unsupported, use host stylesheets", .{});
        if (std.mem.eql(u8, key.text(p.s), "script")) return p.s.fail(key.start, "expected one leading <script lang=\"zig\">", .{});
        var attrs: std.ArrayList(ast.Attribute) = .empty;
        while (true) {
            p.space();
            if (p.take("/>")) return .{ .name = key, .attrs = attrs.items, .children = &.{} };
            if (p.take(">")) break;
            const a = try p.attr();
            for (attrs.items) |prev| {
                if (prev.directive == a.directive and std.mem.eql(u8, prev.name.text(p.s), a.name.text(p.s)))
                    return p.s.fail(a.name.start, "duplicate attribute '{s}'", .{a.name.text(p.s)});
            }
            try attrs.append(p.s.arena, a);
        }
        return .{ .name = key, .attrs = attrs.items, .children = try p.body(key, depth + 1) };
    }

    fn body(p: *Parser, parent: ?src.Span, depth: usize) src.Error!ast.Body {
        if (depth > 128) return p.s.fail(p.i, "markup nesting too deep", .{});
        var nodes: std.ArrayList(ast.Node) = .empty;
        while (p.i < p.bytes.len) {
            const start = p.i;
            if (p.take("<!--")) {
                const end = std.mem.indexOfPos(u8, p.bytes, p.i, "-->") orelse return p.s.fail(start, "unclosed comment", .{});
                p.i = end + 3;
                continue;
            }
            if (p.take("</")) {
                const open = parent orelse return p.s.fail(start, "unexpected closing tag", .{});
                const closing = try p.name();
                if (!std.mem.eql(u8, closing.text(p.s), open.text(p.s)))
                    return p.s.fail(start, "expected </{s}>, found </{s}>", .{ open.text(p.s), closing.text(p.s) });
                p.space();
                if (!p.take(">")) return p.s.fail(p.i, "expected '>'", .{});
                return nodes.items;
            }
            var node: ast.Node = undefined;
            if (p.take("<")) {
                node.data = .{ .tag = try p.tag(depth) };
            } else if (p.bytes[p.i] == '{') {
                // A Zig expression can start with //, a builtin or a quoted identifier.
                const rest = p.bytes[p.i + 1 ..];
                const block = switch (rest[0]) {
                    '#', ':' => true,
                    '/' => rest[1] != '/',
                    '@' => std.mem.startsWith(u8, rest, "@render") and
                        (std.ascii.isWhitespace(rest["@render".len]) or rest["@render".len] == '}'),
                    else => false,
                };
                if (block) return p.s.unsupported(start, "template block");
                node.data = .{ .expr = try p.expr() };
            } else {
                p.i = std.mem.findAnyPos(u8, p.bytes, p.i, "<{") orelse p.bytes.len;
                const raw = p.bytes[start..p.i];
                const multiline = std.mem.indexOfAny(u8, raw, "\r\n") != null;
                const text = if (multiline) std.mem.trim(u8, raw, white) else raw;
                if (std.mem.trim(u8, text, white).len == 0 and
                    !(start > 0 and p.bytes[start - 1] == '}' and p.bytes[p.i] == '{' and !multiline)) continue;
                const offset = if (multiline) start + raw.len - std.mem.trimStart(u8, raw, white).len else start;
                node.data = .{ .text = .{ .start = offset, .end = offset + text.len } };
            }
            node.span = .{ .start = start, .end = p.i };
            try nodes.append(p.s.arena, node);
        }
        if (parent) |key| return p.s.fail(key.start - 1, "unclosed <{s}>", .{key.text(p.s)});
        return nodes.items;
    }
};
