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
    var count: usize = 0;
    for (nodes) |node| if (node.data == .constant) {
        count += 1;
    };
    const ops = try s.arena.alloc(plan.Op, nodes.len - count);
    const declarations = try s.arena.alloc(plan.Symbol, count);
    var visible = plan.Scope{ .parent = &scope, .symbols = &.{}, .path = scope.path };
    var counts: std.StringHashMapUnmanaged(usize) = .empty;
    for (nodes, 0..) |node, i| {
        if (node.data == .constant) {
            const index = visible.symbols.len;
            declarations[index] = try blocks.constant(s, visible, node.data.constant);
            visible.symbols = declarations[0 .. index + 1];
            continue;
        }
        const op = &ops[i - visible.symbols.len];
        const stem = if (node.data == .tag) node.data.tag.name.text(s) else @tagName(node.data);
        const counter = try counts.getOrPut(s.arena, stem);
        if (!counter.found_existing) counter.value_ptr.* = 0;
        counter.value_ptr.* += 1;
        const site: plan.Site = .{
            .span = node.span,
            .name = try std.fmt.allocPrint(s.arena, "{s}_{s}_{d}", .{ scope.path, stem, counter.value_ptr.* }),
        };
        var nested = visible;
        nested.path = site.name;
        op.site = site;
        op.data = switch (node.data) {
            .constant => unreachable,
            .text => |span| .{ .text = span },
            .expr => |span| .{ .effect_text = try script.expression(s, visible, span) },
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
    for (tag.attrs) |attr| {
        if (attr.spread) return s.fail(attr.name.start, "prop spreads require a component", .{});
    }
    const limit: ?usize = switch (kind) {
        .field, .checkbox, .separator, .spinner, .icon, .surface, .@"switch", .select, .number, .search, .progress => 0,
        .heading, .button, .toggle, .link, .scroll, .popover, .window, .list_item => 1,
        .split => 2,
        .column, .row, .grid, .list, .overlay, .header, .label => null,
    };
    var count: usize = 0;
    var has_header = false;
    var excess: ?usize = null;
    var words_only = true;
    for (tag.children) |child| {
        if (child.data == .constant) continue;
        if (kind == .list and (child.data == .text or child.data == .expr))
            return s.fail(child.span.start, "<list> takes only <list_item> children", .{});
        if (child.data == .tag) {
            if (kind == .label or kind == .heading) return s.fail(child.span.start, "<{s}> takes only text", .{@tagName(kind)});
            // Component and block output is checked when Document inserts it.
            if (child.data.tag.element(s)) |item| {
                if (kind == .window and item == .header) {
                    if (has_header) return s.fail(child.span.start, "<window> takes at most one <header>", .{});
                    has_header = true;
                    continue;
                }
                if (kind == .list and item != .list_item)
                    return s.fail(child.span.start, "<list> takes only <list_item> children", .{});
                if (item == .list_item and kind != .list)
                    return s.fail(child.span.start, "<list_item> requires a <list> parent", .{});
                if (item == .popover or item == .window) switch (kind) {
                    .column, .row, .grid, .button, .toggle, .overlay => continue,
                    else => return s.fail(child.span.start, "invalid {s} parent <{s}>", .{ @tagName(item), @tagName(kind) }),
                };
            } else if (kind == .window) continue;
        } else if (kind == .window and child.data != .text and child.data != .expr) continue;
        if (child.data != .text and child.data != .expr) words_only = false;
        if (limit == count) excess = child.span.start;
        count += 1;
    }
    const merge = words_only and count > 1 and (kind == .button or kind == .heading or kind == .toggle or kind == .link);
    if (excess) |at| {
        if (kind == .window) return s.fail(at, "<window> takes at most one content child besides its <header>", .{});
        if (limit == 0) return s.fail(at, "<{s}> takes no children", .{@tagName(kind)});
        if (!merge) return s.fail(at, "<{s}> takes at most {d} children", .{ @tagName(kind), limit.? });
    }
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
