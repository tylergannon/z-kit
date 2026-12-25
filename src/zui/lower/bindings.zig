//! Resolves element attributes and listener targets independently of component props.
const std = @import("std");
const src = @import("../source.zig");
const syntax = @import("../syntax.zig");
const plan = @import("../plan.zig");
const script = @import("../analyze/script.zig");

pub fn lower(s: *src.Source, scope: plan.Scope, tag: src.Span, attrs: []const syntax.Attribute) src.Error![]const plan.ElementArg {
    const args = try s.arena.alloc(plan.ElementArg, attrs.len);
    for (args, attrs) |*arg, attr| {
        const name = attr.name.text(s);
        const at = attr.name.start;
        if (attr.directive == .bind) return s.unsupported(at, "element binding");
        if (attr.directive == .class or std.mem.eql(u8, name, "class")) return s.unsupported(at, "class");
        if (std.mem.startsWith(u8, name, "on")) {
            const event = std.meta.stringToEnum(enum { onclick, oninput, onchange, onkeydown, onfocus, onblur }, name) orelse
                return s.fail(at, "unknown event '{s}'", .{name});
            if (attr.value != .expr) return s.fail(at, "expected a braced handler", .{});
            const span = attr.value.expr;
            const ident = std.mem.trim(u8, span.text(s), " \t\r\n");
            if (!std.zig.isValidId(ident)) return s.unsupported(span.start, "deferred event statement");
            const sym = scope.lookup(s, ident) orelse return s.fail(span.start, "unknown handler '{s}'", .{ident});
            if (sym.kind != .handler) return s.fail(span.start, "expected a handler function", .{});
            arg.* = .{ .event = .{ .name = attr.name, .kind = switch (event) {
                .onclick => .click,
                .oninput => .edit,
                .onchange => .toggle,
                .onkeydown => .keydown,
                .onfocus, .onblur => return s.unsupported(at, name),
            }, .handler = .{ .named = span } } };
            continue;
        }
        const key = std.meta.stringToEnum(enum { id, value, checked, disabled }, name) orelse
            return s.fail(at, "unknown attribute '{s}'", .{name});
        if ((key == .value and !std.mem.eql(u8, tag.text(s), "field")) or (key == .checked and !std.mem.eql(u8, tag.text(s), "checkbox")))
            return s.fail(at, "invalid attribute '{s}' on <{s}>", .{ name, tag.text(s) });
        const prop: plan.Property = .{ .name = attr.name, .value = switch (attr.value) {
            .flag => .flag,
            .literal => |span| .{ .literal = span },
            .expr => |span| .{ .expr = try script.expression(s, scope, span) },
        } };
        arg.* = if (prop.value == .expr) .{ .effect_attr = prop } else .{ .attr = prop };
    }
    return args;
}
