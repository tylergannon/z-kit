//! Resolves component arguments in source order, including prop spreads.
const std = @import("std");
const src = @import("../source.zig");
const syntax = @import("../syntax.zig");
const plan = @import("../plan.zig");
const script = @import("../analyze/script.zig");

pub fn lower(s: *src.Source, scope: plan.Scope, tag: syntax.Tag, body: plan.LowerBody) src.Error!plan.Component {
    const name = tag.name.text(s);
    const symbol = scope.lookup(s, name);
    if (symbol == null or symbol.?.kind != .module)
        return s.fail(tag.name.start, "expected a script declaration for component <{s}>", .{name});

    // Children may retain slices or handles that borrow from props. Resolve
    // the implicit props name against pinned State in every argument.
    const args = try s.arena.alloc(plan.ChildArg, tag.attrs.len);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (tag.attrs, args) |attr, *arg| {
        if (attr.spread) {
            arg.* = .{ .prop = .{
                .name = attr.name,
                .value = .{ .expr = try script.initializer(s, scope, attr.value.expr) },
                .spread = true,
            } };
            continue;
        }
        const key = attr.name.text(s);
        const at = attr.name.start;
        if ((try seen.getOrPut(s.arena, key)).found_existing)
            return s.fail(at, "duplicate component prop '{s}'", .{key});
        if (std.mem.eql(u8, key, "children") and tag.children.len != 0)
            return s.fail(at, "cannot pass both children and a component body", .{});
        switch (attr.directive) {
            .class => return s.fail(at, "class directives require an element", .{}),
            .bind => {
                if (std.mem.eql(u8, key, "this")) return s.fail(at, "bind:this requires a Document element", .{});
                if (attr.value != .expr) return s.fail(at, "bind:{s} requires a braced writable handle", .{key});
                arg.* = .{ .bind_prop = .{ .name = attr.name, .target = try script.initializer(s, scope, attr.value.expr) } };
            },
            .plain => {
                const value: plan.Value = switch (attr.value) {
                    .flag => .flag,
                    .literal => |span| .{ .literal = span },
                    .expr => |span| .{ .expr = try script.initializer(s, scope, span) },
                };
                if (std.mem.startsWith(u8, key, "on_")) {
                    if (value != .expr) return s.fail(at, "callback prop '{s}' requires a braced expression", .{key});
                    if (try callback(s, value.expr)) |handler| {
                        arg.* = .{ .callback = .{ .name = attr.name, .handler = handler } };
                        continue;
                    }
                }
                arg.* = .{ .prop = .{ .name = attr.name, .value = value } };
            },
        }
    }
    return .{ .tag = tag.name, .args = args, .children = try body(s, scope, tag.children) };
}

// Forward already-typed callbacks (including props.on_click) unchanged.
// A component method or a call expression needs an event-time thunk.
fn callback(s: *src.Source, expr: plan.Expr) src.Error!?plan.Handler {
    const ast = try @import("../parse/zig.zig").tree(s, expr.span, .zon);
    const root = ast.rootDecls()[0];
    switch (ast.nodeTag(root)) {
        .identifier => {
            if (expr.refs.len == 1 and expr.refs[0].symbol.kind == .handler)
                return .{ .named = expr.refs[0].token };
            return null;
        },
        .field_access, .unwrap_optional => return null,
        else => return .{ .deferred = expr },
    }
}
