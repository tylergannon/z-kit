//! The integrator owns lowered operations, lexical scope and the stable site naming contract.
const std = @import("std");
const source = @import("source.zig");
const syntax = @import("syntax.zig");
const Span = source.Span;

pub const Module = struct { script: Script, body: Body };
pub const Script = struct {
    declarations: []const Declaration,
    symbols: []const Symbol,
    has_props: bool,
};
pub const Declaration = struct {
    span: Span,
    kind: enum { decl, field, prop, context_provide, context_use },
};
pub const Symbol = struct {
    name: Span,
    kind: enum { module, handler, field, props, item, index, parameter },
};
pub const Scope = struct {
    parent: ?*const Scope = null,
    symbols: []const Symbol,
    path: []const u8,

    pub fn lookup(scope: *const Scope, src: *const source.Source, name: []const u8) ?Symbol {
        var current: ?*const Scope = scope;
        while (current) |layer| : (current = layer.parent) {
            for (layer.symbols) |sym| if (std.mem.eql(u8, name, sym.name.text(src))) return sym;
        }
        return null;
    }
};
pub const Reference = struct { token: Span, symbol: Symbol };
pub const Expr = struct { span: Span, refs: []const Reference = &.{} };
pub const Value = union(enum) { flag, literal: Span, expr: Expr };
pub const Site = struct { span: Span, name: []const u8 };
pub const Body = []const Op;
pub const LowerBody = *const fn (*source.Source, Scope, syntax.Body) source.Error!Body;
pub const Op = struct {
    site: Site,
    data: union(enum) {
        element: Element,
        text: Span,
        effect_text: Expr,
        component: Component,
        if_block: []const Arm,
        each_block: Each,
        snippet: Snippet,
        render: Expr,
    },
};
pub const Element = struct { tag: Span, args: []const ElementArg, children: Body };
pub const Component = struct { tag: Span, args: []const ChildArg, children: Body };
pub const Property = struct { name: Span, value: Value };
pub const Binding = struct { name: Span, target: Expr };
pub const Handler = union(enum) { named: Span, deferred: Expr };
pub const Callback = struct { name: Span, handler: Handler };
pub const Event = struct {
    name: Span,
    kind: enum { click, edit, toggle, keydown, focus, blur },
    handler: Handler,
};
pub const ElementArg = union(enum) {
    attr: Property,
    effect_attr: Property,
    class: []const Property,
    event: Event,
    bind_value: Binding,
    bind_checked: Binding,
    bind_this: Binding,
};
pub const ChildArg = union(enum) { prop: Property, bind_prop: Binding, callback: Callback, bind_this: Binding };
pub const Arm = struct { condition: ?Expr, body: Body };
pub const Each = struct { items: Expr, item: Symbol, index: ?Symbol, key: Expr, body: Body, fallback: Body };
pub const Snippet = struct { name: Span, params: Span, body: Body };
