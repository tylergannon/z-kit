//! The integrator owns phase order, recursive syntax dispatch and site identity.
const std = @import("std");
const src = @import("source.zig");
const syntax = @import("syntax.zig");
const plan = @import("plan.zig");
const markup = @import("parse/markup.zig");
const script = @import("analyze/script.zig");
const props = @import("lower/props.zig");
const bindings = @import("lower/bindings.zig");
const blocks = @import("lower/blocks.zig");
const mount = @import("emit/mount.zig");
pub const Source = src.Source;
pub const Output = @import("emit/writer.zig").Output;

/// Source text and all returned slices share the caller's compilation arena.
pub fn compile(s: *Source) src.Error!Output {
    try s.index();
    const ast = try markup.parse(s);
    const declarations = try script.analyze(s, ast.script);
    const body = try lowerBody(s, .{ .symbols = declarations.symbols, .path = "root" }, ast.body);
    return mount.emit(s, .{ .script = declarations, .body = body });
}

fn lowerBody(s: *Source, scope: plan.Scope, nodes: syntax.Body) src.Error!plan.Body {
    const ops = try s.arena.alloc(plan.Op, nodes.len);
    var counts: std.StringHashMapUnmanaged(usize) = .empty;
    for (ops, nodes) |*op, node| {
        const stem = if (node.data == .tag) node.data.tag.name.text(s) else @tagName(node.data);
        const counter = try counts.getOrPut(s.arena, stem);
        if (!counter.found_existing) counter.value_ptr.* = 0;
        counter.value_ptr.* += 1;
        const site: plan.Site = .{
            .span = node.span,
            .name = try std.fmt.allocPrint(s.arena, "{s}_{s}_{d}", .{ scope.path, stem, counter.value_ptr.* }),
        };
        var nested = scope;
        nested.path = site.name;
        op.site = site;
        op.data = switch (node.data) {
            .text => |span| .{ .text = span },
            .expr => |span| .{ .effect_text = try script.expression(s, scope, span) },
            .tag => |tag| if (std.ascii.isUpper(tag.name.text(s)[0]))
                .{ .component = try props.lower(s, nested, tag, lowerBody) }
            else
                .{ .element = try element(s, nested, tag) },
            .if_block => |arms| .{ .if_block = try blocks.conditional(s, site, nested, arms, lowerBody) },
            .each_block => |each| .{ .each_block = try blocks.each(s, site, nested, each, lowerBody) },
            .snippet => |item| .{ .snippet = try blocks.snippet(s, site, nested, item, lowerBody) },
            .render => |span| .{ .render = try blocks.render(s, nested, span) },
        };
    }
    return ops;
}

fn element(s: *Source, scope: plan.Scope, tag: syntax.Tag) src.Error!plan.Element {
    const kind = tag.element(s) orelse return s.fail(tag.name.start, "unknown element <{s}>", .{tag.name.text(s)});
    const limit: ?usize = switch (kind) {
        .field, .checkbox, .separator, .spinner, .icon, .surface => 0,
        .heading, .button, .toggle, .scroll, .popover => 1,
        .split => 2,
        else => null,
    };
    var count: usize = 0;
    var words_only = true;
    for (tag.children) |child| {
        if (child.data == .tag) {
            if (kind == .label or kind == .heading) return s.fail(child.span.start, "<{s}> takes only text", .{@tagName(kind)});
            if (child.data.tag.element(s) == .popover) switch (kind) {
                .column, .row, .button, .toggle, .overlay => continue,
                else => return s.fail(child.span.start, "invalid popover parent <{s}>", .{@tagName(kind)}),
            };
        }
        if (child.data != .text and child.data != .expr) words_only = false;
        count += 1;
    }
    const merge = words_only and count > 1 and (kind == .button or kind == .heading or kind == .toggle);
    if (limit == 0 and count != 0) return s.fail(tag.children[0].span.start, "<{s}> takes no children", .{@tagName(kind)});
    if (limit) |n| if (count > n and !merge)
        return s.fail(tag.children[n].span.start, "<{s}> takes at most {d} children", .{ @tagName(kind), n });
    const args = try bindings.lower(s, scope, kind, tag.attrs);
    if (kind == .surface) {
        for (args) |arg| {
            if ((arg == .attr and arg.attr.key == .surface_kind) or (arg == .effect_attr and arg.effect_attr.key == .surface_kind)) break;
        } else return s.fail(tag.name.start, "<surface> requires kind", .{});
    }
    const children = try lowerBody(s, scope, tag.children);
    if (!merge) return .{ .kind = kind, .tag = tag.name, .args = args, .children = children };

    // Single-child controls need one text node even when the caption has several expressions.
    const parts = try s.arena.alloc(plan.Value, count);
    const joined = try s.arena.alloc(plan.Op, children.len - count + 1);
    var i: usize = 0;
    var j: usize = 0;
    for (children) |op| {
        if (op.data == .element) {
            joined[j] = op;
            j += 1;
            continue;
        }
        if (i == 0) {
            joined[j] = .{ .site = op.site, .data = .{ .text_run = parts } };
            j += 1;
        }
        parts[i] = switch (op.data) {
            .text => |span| .{ .literal = span },
            .effect_text => |expr| .{ .expr = expr },
            else => unreachable,
        };
        i += 1;
    }
    return .{ .kind = kind, .tag = tag.name, .args = args, .children = joined };
}
