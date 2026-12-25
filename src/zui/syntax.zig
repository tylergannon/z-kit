//! The integrator owns the spanned template vocabulary shared with the parser.
const Span = @import("source.zig").Span;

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
    },
};

pub const Tag = struct { name: Span, attrs: []const Attribute, children: Body };
pub const Attribute = struct {
    name: Span,
    directive: enum { plain, bind, class } = .plain,
    value: union(enum) { flag, literal: Span, expr: Span },
};
pub const Arm = struct { condition: ?Span, body: Body };
pub const Each = struct { items: Span, item: Span, index: ?Span, key: Span, body: Body, fallback: Body };
pub const Snippet = struct { name: Span, params: Span, body: Body };
