//! The integrator owns the spanned template vocabulary shared with the parser.
const std = @import("std");
const ui = @import("z_kit").native;
const source = @import("source.zig");
const Span = source.Span;

pub const Component = struct { script: ?Span, body: Body };
pub const Body = []const Node;
pub const Node = struct {
    span: Span,
    data: union(enum) {
        tag: Tag,
        text: Span,
        expr: Span,
        if_block: []const Arm,
        each_block: Each,
        snippet: Snippet,
        render: Span,
        constant: Constant,
    },
};

pub const Tag = struct {
    name: Span,
    attrs: []const Attribute,
    children: Body,

    pub fn element(tag: Tag, s: *source.Source) ?ui.Element {
        return std.meta.stringToEnum(ui.Element, tag.name.text(s));
    }
};
pub const Attribute = struct {
    // Shorthand reuses the identifier span for both name and value.expr.
    name: Span,
    // A spread is plain with name spanning "..." and value.expr spanning the operand.
    spread: bool = false,
    directive: enum { plain, bind, class } = .plain,
    value: union(enum) { flag, literal: Span, expr: Span },

    pub fn key(a: Attribute, s: *source.Source, kind: ui.Element) ?ui.Attribute {
        const name = a.name.text(s);
        if (kind == .surface and std.mem.eql(u8, name, "kind")) return .surface_kind;
        return std.meta.stringToEnum(ui.Attribute, name);
    }
};
pub const Constant = struct { name: Span, value: Span };
pub const Arm = struct { condition: ?Span, body: Body };
pub const Each = struct { items: Span, item: Span, index: ?Span, key: Span, body: Body, fallback: Body };
pub const Snippet = struct { name: Span, params: Span, body: Body };
