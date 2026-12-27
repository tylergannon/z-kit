//! The integrator owns lowered operations, lexical scope and the stable site naming contract.
const std = @import("std");
const ui = @import("z_kit").native;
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
    kind: enum { module, handler, field, props, item, index, parameter, constant },
    initializer: ?*const Expr = null,
    // A constant can outlive the visibility of a row's name in a nested scope.
    frame: ?[]const u8 = null,
    alias: ?[]const u8 = null,
};
pub const Scope = struct {
    parent: ?*const Scope = null,
    frame: ?[]const u8 = null,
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
/// Per generated function, collect transitive definitions in dependency order.
/// Only the compiler's arena holds the list. No binding survives a function call.
pub const Constants = struct {
    ordered: std.ArrayList(Symbol) = .empty,

    pub fn add(list: *Constants, arena: std.mem.Allocator, expr: Expr) source.Error!void {
        for (expr.refs) |ref| try list.addReference(arena, ref);
    }

    pub fn addReference(list: *Constants, arena: std.mem.Allocator, ref: Reference) source.Error!void {
        const value = ref.symbol.initializer orelse return;
        for (list.ordered.items) |prev| if (prev.initializer == value) return;
        try list.add(arena, value.*);
        try list.ordered.append(arena, ref.symbol);
    }
};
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
        text_run: []const Value,
        component: Component,
        if_block: []const Arm,
        each_block: Each,
        snippet: Snippet,
        render: Expr,
    },
};
pub const Element = struct { kind: ui.Element, tag: Span, args: []const ElementArg, children: Body };
pub const Component = struct { tag: Span, args: []const ChildArg, children: Body };
// Spreads stay in source order among ChildArg entries. The name marks the
// ellipsis for diagnostics and value.expr holds the resolved operand.
pub const Property = struct { name: Span, value: Value, spread: bool = false };
// Only bind_group consumes a choice from the element's value expression.
pub const Binding = struct { name: Span, target: Expr, choice: ?Expr = null };
pub const Handler = union(enum) { named: Span, deferred: Expr };
pub const Callback = struct { name: Span, handler: Handler };
pub const Event = struct {
    name: Span,
    kind: ui.events.Kind,
    handler: Handler,
};
pub const Attribute = struct { key: ui.Attribute, name: Span, value: Value };
pub const Classes = struct { base: ?Value, toggles: []const Binding };
pub const ElementArg = union(enum) {
    attr: Attribute,
    effect_attr: Attribute,
    class: Classes,
    event: Event,
    bind_value: Binding,
    bind_checked: Binding,
    bind_group: Binding,
    bind_open: Binding,
    bind_position: Binding,
    bind_selected_index: Binding,
    bind_amount: Binding,
    bind_this: Binding,
};
pub const ChildArg = union(enum) { prop: Property, bind_prop: Binding, callback: Callback, bind_this: Binding };
pub const Arm = struct { condition: ?Expr, body: Body };
pub const Each = struct { items: Expr, item: Symbol, index: ?Symbol, key: Expr, body: Body, fallback: Body };
pub const Snippet = struct { name: Span, params: Span, body: Body };
