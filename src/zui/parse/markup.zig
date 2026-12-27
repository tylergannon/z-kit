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
    while (try p.comment()) p.space();
    var script: ?src.Span = null;
    const begin = p.i;
    if (p.take("<script lang=\"zig\">")) {
        script = try zig.script(s, begin, p.i);
        p.i = script.?.end + "</script>".len;
    }
    const nodes = try p.body(.root, 0);
    if (nodes.len == 0) return s.fail(p.i, "expected markup", .{});
    return .{ .script = script, .body = nodes };
}

const Parent = union(enum) { root, tag: src.Span, block: src.Span };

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

    fn comment(p: *Parser) src.Error!bool {
        const start = p.i;
        if (!p.take("<!--")) return false;
        const end = std.mem.indexOfPos(u8, p.bytes, p.i, "-->") orelse return p.s.fail(start, "unclosed comment", .{});
        p.i = end + 3;
        return true;
    }

    fn takeName(p: *Parser) ?src.Span {
        const start = p.i;
        if (!std.ascii.isAlphabetic(p.bytes[p.i]) and p.bytes[p.i] != '_') return null;
        while (std.ascii.isAlphanumeric(p.bytes[p.i]) or p.bytes[p.i] == '_' or p.bytes[p.i] == '-') p.i += 1;
        return .{ .start = start, .end = p.i };
    }

    fn name(p: *Parser) src.Error!src.Span {
        return p.takeName() orelse p.s.fail(p.i, "expected name", .{});
    }

    fn expr(p: *Parser, opener: usize) src.Error!src.Span {
        const span = try zig.braced(p.s, opener, p.i, null);
        _ = try zig.tree(p.s, span, .zon);
        p.i = span.end + 1;
        return span;
    }

    const invalid_shorthand = "shorthand attribute requires a plain identifier";

    fn shorthand(p: *Parser, ident: src.Span, directive: @FieldType(ast.Attribute, "directive")) src.Error!ast.Attribute {
        const text = ident.text(p.s);
        if (!std.zig.isValidId(text) or std.zig.primitives.isPrimitive(text) or std.mem.eql(u8, text, "_"))
            return p.s.fail(ident.start, invalid_shorthand, .{});
        return .{ .name = ident, .directive = directive, .value = .{ .expr = ident } };
    }

    fn attr(p: *Parser) src.Error!ast.Attribute {
        const braced = p.take("{");
        const key = if (braced) blk: {
            const opener = p.i - 1;
            p.space();
            if (p.take("...")) {
                const dots: src.Span = .{ .start = p.i - 3, .end = p.i };
                p.space();
                if (p.bytes[p.i] == '}') return p.s.fail(p.i, "expected expression after '...'", .{});
                return .{ .name = dots, .spread = true, .value = .{ .expr = try p.expr(opener) } };
            }
            const ident = p.takeName() orelse return p.s.fail(p.i, invalid_shorthand, .{});
            p.space();
            if (!p.take("}")) return p.s.fail(ident.start, invalid_shorthand, .{});
            break :blk ident;
        } else try p.name();
        if (std.mem.eql(u8, key.text(p.s), "style")) return p.s.fail(key.start, "inline styles are unsupported, use class", .{});
        if (braced) return p.shorthand(key, .plain);
        var a: ast.Attribute = .{ .name = key, .value = .flag };
        if (p.take(":")) {
            const prefix = key.text(p.s);
            if (std.mem.eql(u8, prefix, "bind")) {
                a.directive = .bind;
            } else if (std.mem.eql(u8, prefix, "class")) {
                a.directive = .class;
            } else return p.s.fail(key.start, "unknown directive '{s}:'", .{prefix});
            a.name = p.takeName() orelse return p.s.fail(p.i, "expected name after '{s}:'", .{prefix});
            if (p.bytes[p.i] == ':') return p.s.fail(p.i, "unexpected ':' in directive", .{});
        }
        p.space();
        if (!p.take("=")) {
            if (a.directive != .bind) return a;
            if (std.mem.eql(u8, a.name.text(p.s), "this")) return p.s.fail(a.name.start, "'bind:this' requires a braced target", .{});
            return p.shorthand(a.name, .bind);
        }
        p.space();
        if (p.take("\"")) {
            const end = std.mem.indexOfScalarPos(u8, p.bytes, p.i, '"') orelse return p.s.fail(p.i - 1, "unclosed attribute string", .{});
            a.value = .{ .literal = .{ .start = p.i, .end = end } };
            p.i = end + 1;
        } else if (p.take("{")) {
            a.value = .{ .expr = try p.expr(p.i - 1) };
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
            // Lowering resolves collisions across directives (e.g. value and bind:value).
            if (!a.spread) for (attrs.items) |prev| {
                if (!prev.spread and prev.directive == a.directive and std.mem.eql(u8, prev.name.text(p.s), a.name.text(p.s)))
                    return p.s.fail(a.name.start, "duplicate attribute '{s}'", .{a.name.text(p.s)});
            };
            try attrs.append(p.s.arena, a);
        }
        return .{ .name = key, .attrs = attrs.items, .children = try p.body(.{ .tag = key }, depth + 1) };
    }

    fn keyword(p: *Parser, word: []const u8) bool {
        if (!std.mem.startsWith(u8, p.bytes[p.i..], word)) return false;
        const next = p.bytes[p.i + word.len];
        if (!std.ascii.isWhitespace(next) and next != '}' and next != 0) return false;
        p.i += word.len;
        p.space();
        return true;
    }

    fn unclosed(p: *Parser, block: src.Span) src.Error {
        return p.s.fail(block.start - 2, "unclosed {{#{s}}} block", .{block.text(p.s)});
    }

    fn finish(p: *Parser, block: src.Span) src.Error!void {
        const start = p.i;
        if (!p.take("{/")) return p.s.fail(start, "expected {{/{s}}}, found unexpected branch", .{block.text(p.s)});
        const closing = try p.name();
        if (!std.mem.eql(u8, closing.text(p.s), block.text(p.s)))
            return p.s.fail(start, "expected {{/{s}}}, found {{/{s}}}", .{ block.text(p.s), closing.text(p.s) });
        p.space();
        if (!p.take("}")) return p.s.fail(p.i, "expected '}}' after block name", .{});
    }

    fn conditional(p: *Parser, block: src.Span, depth: usize) src.Error![]const ast.Arm {
        var arms: std.ArrayList(ast.Arm) = .empty;
        var condition: ?src.Span = try p.expr(block.start - 2);
        while (true) {
            const children = try p.body(.{ .block = block }, depth);
            try arms.append(p.s.arena, .{ .condition = condition, .body = children });
            const start = p.i;
            if (!p.take("{:")) break;
            if (condition == null) return p.s.fail(start, "unexpected branch after {{:else}}", .{});
            if (!p.keyword("else")) return p.s.fail(start, "expected {{:else if ...}} or {{:else}}", .{});
            if (p.take("}")) {
                condition = null;
            } else if (p.keyword("if")) {
                condition = try p.expr(start);
            } else return p.s.fail(p.i, "expected 'if' or '}}' after 'else'", .{});
        }
        try p.finish(block);
        return arms.items;
    }

    fn blockHeader(p: *Parser, opener: usize) src.Error!Header {
        var tokens: std.ArrayList(std.zig.Token) = .empty;
        const span = try zig.braced(p.s, opener, p.i, &tokens);
        p.i = span.end + 1;
        return .{ .s = p.s, .tokens = tokens.items, .start = span.start };
    }

    // Recognize a whole keyword, including malformed @const(...), while
    // leaving Zig builtins such as @constCast to expression parsing.
    fn isConstant(bytes: [:0]const u8) bool {
        if (!std.mem.startsWith(u8, bytes, "@const")) return false;
        const next = bytes["@const".len];
        return !std.ascii.isAlphanumeric(next) and next != '_';
    }

    fn constant(p: *Parser, opener: usize) src.Error!ast.Constant {
        p.i += "@const".len;
        var header = try p.blockHeader(opener);
        const ident = try header.expect(.identifier, "expected an identifier after @const");
        _ = try header.expect(.equal, "expected '=' after @const name");
        const value = src.Span{ .start = header.tokens[0].loc.start, .end = p.i - 1 };
        if (value.start == value.end) return p.s.fail(value.start, "expected an expression after '='", .{});
        return .{ .name = ident, .value = value };
    }

    fn each(p: *Parser, block: src.Span, depth: usize) src.Error!ast.Each {
        var header = try p.blockHeader(block.start - 2);
        const items = try header.collection();
        const item = try header.expect(.identifier, "expected item name after 'as'");
        const index = if (header.take(.comma) != null)
            try header.expect(.identifier, "expected index name after ','")
        else
            null;
        const key = try header.parentheses("keyed each requires '(key)' after the item or index");
        if (std.mem.trim(u8, key.text(p.s), white).len == 0) return p.s.fail(key.end, "expected each key expression", .{});
        _ = try zig.tree(p.s, key, .zon);
        const children = try p.body(.{ .block = block }, depth);
        var fallback: ast.Body = &.{};
        const start = p.i;
        if (p.take("{:")) {
            if (!p.keyword("else") or !p.take("}")) return p.s.fail(start, "expected {{:else}} or {{/each}}", .{});
            fallback = try p.body(.{ .block = block }, depth);
        }
        try p.finish(block);
        return .{ .items = items, .item = item, .index = index, .key = key, .body = children, .fallback = fallback };
    }

    fn snippet(p: *Parser, block: src.Span, depth: usize) src.Error!ast.Snippet {
        var header = try p.blockHeader(block.start - 2);
        const id = try header.expect(.identifier, "expected snippet name");
        const params = try header.parentheses("expected '(parameters)' after snippet name");
        const children = try p.body(.{ .block = block }, depth);
        try p.finish(block);
        return .{ .name = id, .params = params, .body = children };
    }

    // A leading Zig // comment is an expression, never a closing marker.
    fn boundary(p: *Parser) bool {
        if (p.bytes[p.i] != '{') return false;
        const marker = p.bytes[p.i + 1];
        return marker == ':' or (marker == '/' and p.bytes[p.i + 2] != '/');
    }

    fn body(p: *Parser, parent: Parent, depth: usize) src.Error!ast.Body {
        if (depth > 128) return p.s.fail(p.i, "markup nesting too deep", .{});
        var nodes: std.ArrayList(ast.Node) = .empty;
        while (p.i < p.bytes.len) {
            const start = p.i;
            if (try p.comment()) continue;
            if (p.take("</")) {
                const open = switch (parent) {
                    .root => return p.s.fail(start, "unexpected closing tag", .{}),
                    .block => |block| return p.unclosed(block),
                    .tag => |tag_name| tag_name,
                };
                const closing = try p.name();
                if (!std.mem.eql(u8, closing.text(p.s), open.text(p.s)))
                    return p.s.fail(start, "expected </{s}>, found </{s}>", .{ open.text(p.s), closing.text(p.s) });
                p.space();
                if (!p.take(">")) return p.s.fail(p.i, "expected '>'", .{});
                return nodes.items;
            }
            if (p.boundary()) switch (parent) {
                .root => return p.s.fail(start, "unexpected block branch or closing marker", .{}),
                .tag => |key| return p.s.fail(start, "expected </{s}> before block marker", .{key.text(p.s)}),
                .block => return nodes.items,
            };
            var node: ast.Node = undefined;
            if (p.take("<")) {
                node.data = .{ .tag = try p.tag(depth) };
            } else if (p.take("{")) {
                if (p.take("#")) {
                    const block = try p.name();
                    if (!std.ascii.isWhitespace(p.bytes[p.i]) and p.bytes[p.i] != '}')
                        return p.s.fail(p.i, "expected whitespace after block name", .{});
                    p.space();
                    const kind = std.meta.stringToEnum(enum { @"if", each, snippet }, block.text(p.s)) orelse
                        return p.s.fail(start, "unknown block '{{#{s}}}'", .{block.text(p.s)});
                    node.data = switch (kind) {
                        .@"if" => .{ .if_block = try p.conditional(block, depth + 1) },
                        .each => .{ .each_block = try p.each(block, depth + 1) },
                        .snippet => .{ .snippet = try p.snippet(block, depth + 1) },
                    };
                } else if (isConstant(p.bytes[p.i..])) {
                    node.data = .{ .constant = try p.constant(start) };
                } else if (p.keyword("@render")) {
                    node.data = .{ .render = try p.expr(start) };
                } else {
                    node.data = .{ .expr = try p.expr(start) };
                }
            } else {
                p.i = std.mem.findAnyPos(u8, p.bytes, p.i, "<{") orelse p.bytes.len;
                const raw = p.bytes[start..p.i];
                const multiline = std.mem.indexOfAny(u8, raw, "\r\n") != null;
                const text = if (multiline) std.mem.trim(u8, raw, white) else raw;
                if (std.mem.trim(u8, text, white).len == 0) {
                    // Only an inline space between expressions contributes text.
                    const prev = nodes.getLastOrNull() orelse continue;
                    if (multiline or prev.data != .expr or p.bytes[p.i] != '{') continue;
                    if (p.boundary() or p.bytes[p.i + 1] == '#' or isConstant(p.bytes[p.i + 1 ..])) continue;
                }
                const offset = if (multiline) start + raw.len - std.mem.trimStart(u8, raw, white).len else start;
                node.data = .{ .text = .{ .start = offset, .end = offset + text.len } };
            }
            node.span = .{ .start = start, .end = p.i };
            try nodes.append(p.s.arena, node);
        }
        return switch (parent) {
            .tag => |key| p.s.fail(key.start - 1, "unclosed <{s}>", .{key.text(p.s)}),
            .block => |block| p.unclosed(block),
            .root => nodes.items,
        };
    }
};

// braced() retains a final '}' token so missing header parts point at the delimiter.
const Header = struct {
    s: *src.Source,
    tokens: []const std.zig.Token,
    start: usize,

    fn take(h: *Header, tag: std.zig.Token.Tag) ?src.Span {
        const token = h.tokens[0];
        if (token.tag != tag) return null;
        h.tokens = h.tokens[1..];
        return .{ .start = token.loc.start, .end = token.loc.end };
    }

    fn expect(h: *Header, tag: std.zig.Token.Tag, comptime msg: []const u8) src.Error!src.Span {
        return h.take(tag) orelse h.s.fail(h.tokens[0].loc.start, msg, .{});
    }

    fn collection(h: *Header) src.Error!src.Span {
        // 'as' is also a Zig identifier. Prefer the separator followed by
        // the binding, even when the collection itself calls a function named as.
        var separator: ?usize = null;
        for (h.tokens, 0..) |token, i| {
            if (token.tag != .identifier or (i > 0 and h.tokens[i - 1].tag == .period)) continue;
            if (!std.mem.eql(u8, h.s.text[token.loc.start..token.loc.end], "as")) continue;
            separator = i;
            if (i > 0 and h.tokens[i + 1].tag == .identifier and h.tokens[i + 2].tag != .identifier) break;
        }
        const i = separator orelse return h.s.fail(h.tokens[h.tokens.len - 1].loc.start, "expected 'as item (key)' after each collection", .{});
        const items: src.Span = .{ .start = h.start, .end = h.tokens[i].loc.start };
        if (i == 0) return h.s.fail(items.start, "expected each collection before 'as'", .{});
        _ = try zig.tree(h.s, items, .zon);
        h.tokens = h.tokens[i + 1 ..];
        return items;
    }

    fn parentheses(h: *Header, comptime msg: []const u8) src.Error!src.Span {
        const open = try h.expect(.l_paren, msg);
        const close = try h.expect(.r_paren, "expected ')'");
        _ = try h.expect(.r_brace, "expected '}}' after ')'");
        return .{ .start = open.end, .end = close.start };
    }
};
