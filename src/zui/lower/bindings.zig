//! Resolves element attributes and listener targets independently of component props.
const std = @import("std");
const ui = @import("z_kit").native;
const src = @import("../source.zig");
const syntax = @import("../syntax.zig");
const plan = @import("../plan.zig");
const script = @import("../analyze/script.zig");

// The parser already rejects duplicate plain attributes. Pair the choice
// before lowering so only bind:group occupies a slot in listener order.
fn groupChoice(s: *src.Source, kind: ui.Element, attrs: []const syntax.Attribute) src.Error!?src.Span {
    var group: ?src.Span = null;
    var value: ?syntax.Attribute = null;
    var native: ?src.Span = null;
    for (attrs) |attr| {
        const name = attr.name.text(s);
        switch (attr.directive) {
            .bind => if (std.mem.eql(u8, name, "group")) {
                if (kind != .toggle and kind != .checkbox)
                    return s.fail(attr.name.start, "invalid binding 'bind:group' on <{s}>", .{@tagName(kind)});
                group = attr.name;
            },
            .plain => if (std.mem.eql(u8, name, "value")) {
                value = attr;
            } else if (std.mem.eql(u8, name, "group")) {
                native = attr.name;
            },
            .class => {},
        }
    }
    const binding = group orelse {
        if (value != null and (kind == .toggle or kind == .checkbox))
            return s.fail(value.?.name.start, "'value' on <{s}> requires bind:group", .{@tagName(kind)});
        return null;
    };
    if (native) |span| return s.fail(@max(binding.start, span.start), "'group' cannot be combined with 'bind:group'", .{});
    if (value) |v| if (v.value == .expr) return v.value.expr;
    return s.fail(if (value) |v| v.name.start else binding.start, "'bind:group' requires a braced value={{choice}}", .{});
}

pub fn lower(s: *src.Source, scope: plan.Scope, kind: ui.Element, attrs: []const syntax.Attribute) src.Error![]const plan.ElementArg {
    const choice = try groupChoice(s, kind, attrs);
    const args = try s.arena.alloc(plan.ElementArg, attrs.len);
    var seen = std.EnumSet(ui.Attribute).empty;
    var count: usize = 0;
    var toggles: std.ArrayList(plan.Binding) = .empty;
    var base: ?plan.Attribute = null;
    for (attrs) |attr| {
        const name = attr.name.text(s);
        const at = attr.name.start;
        if (attr.directive == .bind) {
            const target = std.meta.stringToEnum(enum { value, checked, group, open, position, selected_index, amount, this }, name) orelse
                return s.fail(at, "unknown element binding 'bind:{s}'", .{name});
            if (target != .this) {
                const key: ui.Attribute = if (target == .group) .checked else attr.key(s, kind).?;
                if (!ui.supports(kind, key)) return s.fail(at, "invalid binding 'bind:{s}' on <{s}>", .{ name, @tagName(kind) });
                if (seen.contains(key)) return s.fail(at, "duplicate attribute '{s}'", .{@tagName(key)});
                seen.insert(key);
            }
            if (attr.value != .expr) return s.fail(at, "'bind:{s}' requires a braced target", .{name});
            const binding: plan.Binding = .{
                .name = attr.name,
                // bind:this assigns immediately. Retained targets can borrow
                // from props, so resolve them against pinned component state.
                .target = if (target == .this)
                    try script.expression(s, scope, attr.value.expr)
                else
                    try script.initializer(s, scope, attr.value.expr),
                .choice = if (target == .group) try script.expression(s, scope, choice.?) else null,
            };
            args[count] = switch (target) {
                inline else => |tag| @unionInit(plan.ElementArg, "bind_" ++ @tagName(tag), binding),
            };
            count += 1;
            continue;
        }
        if (attr.directive == .class) {
            if (attr.value != .expr) return s.fail(at, "class directive requires a braced condition", .{});
            try toggles.append(s.arena, .{ .name = attr.name, .target = try script.expression(s, scope, attr.value.expr) });
            continue;
        }
        if (std.mem.startsWith(u8, name, "on")) {
            const event = std.meta.stringToEnum(enum {
                onclick,
                oninput,
                onchange,
                onkeydown,
                onfocus,
                onblur,
                ontoggle,
                onactivate,
                onreject,
                onpointerenter,
                onpointerleave,
                ondrop,
            }, name) orelse
                return s.fail(at, "unknown event '{s}'", .{name});
            const input: ui.events.Kind = switch (event) {
                .onclick => .click,
                .oninput => .edit,
                .onchange => switch (kind) {
                    .select, .number, .split, .list, .list_item => .change,
                    else => .toggle,
                },
                .ontoggle => .toggle,
                .onactivate => .activate,
                .onreject => .reject,
                .onkeydown => .keydown,
                .onfocus => .focus,
                .onblur => .blur,
                .onpointerenter => .pointerenter,
                .onpointerleave => .pointerleave,
                .ondrop => .drop,
            };
            // Only bubbling events can be delegated to an ancestor.
            const possible = switch (input) {
                .focus, .blur => switch (kind) {
                    .button, .field, .checkbox, .toggle, .@"switch", .select, .number, .search, .link, .list_item => true,
                    else => false,
                },
                .keydown, .pointerenter, .pointerleave, .drop => true,
                else => switch (kind) {
                    .field, .search => input == .edit or input == .activate or input == .reject,
                    .checkbox, .@"switch" => input == .toggle,
                    .select => input == .change,
                    .number => input == .change or input == .activate,
                    .separator, .spinner, .icon, .surface, .label, .heading, .progress => false,
                    else => true,
                },
            };
            if (!possible) return s.fail(at, "'{s}' cannot fire on <{s}>", .{ name, @tagName(kind) });
            if (attr.value != .expr) return s.fail(at, "expected a braced handler", .{});
            args[count] = .{ .event = .{
                .name = attr.name,
                .kind = input,
                .handler = try handler(s, scope, attr.value.expr),
            } };
            count += 1;
            continue;
        }
        const key = attr.key(s, kind) orelse return s.fail(at, "unknown attribute '{s}'", .{name});
        if (choice != null and key == .value) continue;
        if (!ui.supports(kind, key)) return s.fail(at, "invalid attribute '{s}' on <{s}>", .{ name, @tagName(kind) });
        if (seen.contains(key)) return s.fail(at, "duplicate attribute '{s}'", .{name});
        seen.insert(key);
        const prop: plan.Attribute = .{ .key = key, .name = attr.name, .value = switch (attr.value) {
            .expr => |span| .{ .expr = try script.expression(s, scope, span) },
            else => try literal(s, key, attr),
        } };
        if (key == .class) {
            base = prop;
            continue;
        }
        args[count] = property(prop);
        count += 1;
    }
    if (toggles.items.len != 0) {
        args[count] = .{ .class = .{ .base = if (base) |prop| prop.value else null, .toggles = toggles.items } };
        count += 1;
    } else if (base) |prop| {
        args[count] = property(prop);
        count += 1;
    }
    return args[0..count];
}

fn handler(s: *src.Source, scope: plan.Scope, span: src.Span) src.Error!plan.Handler {
    // A single identifier names a handler even when surrounded by comments.
    var tokens = std.zig.Tokenizer.init(s.text[span.start..]);
    const token = tokens.next();
    if (token.tag != .identifier or tokens.next().loc.start < span.end - span.start) {
        var expr = try script.expression(s, scope, span);
        // The callback's event shadows any prop, field or outer row of that name.
        for (expr.refs, 0..) |ref, first| {
            if (!std.mem.eql(u8, ref.token.text(s), "event")) continue;
            var refs: std.ArrayList(plan.Reference) = .empty;
            try refs.appendSlice(s.arena, expr.refs[0..first]);
            for (expr.refs[first + 1 ..]) |other| {
                if (!std.mem.eql(u8, other.token.text(s), "event")) try refs.append(s.arena, other);
            }
            expr.refs = refs.items;
            break;
        }
        return .{ .deferred = expr };
    }
    const name: src.Span = .{ .start = span.start + token.loc.start, .end = span.start + token.loc.end };
    const ident = name.text(s);
    const sym = scope.lookup(s, ident) orelse return s.fail(name.start, "unknown handler '{s}'", .{ident});
    if (sym.kind != .handler) return s.fail(name.start, "expected a handler function", .{});
    return .{ .named = name };
}

fn property(prop: plan.Attribute) plan.ElementArg {
    return if (prop.value == .expr) .{ .effect_attr = prop } else .{ .attr = prop };
}

fn literal(s: *src.Source, key: ui.Attribute, attr: syntax.Attribute) src.Error!plan.Value {
    switch (key) {
        inline else => |k| {
            const T = ui.AttributeValue(k);
            if (attr.value == .flag) {
                if (T == bool) return .flag;
                return s.fail(attr.name.start, "'{s}' requires a value", .{@tagName(k)});
            }
            const span = attr.value.literal;
            const bytes = span.text(s);
            const valid = switch (T) {
                []const u8 => switch (k) {
                    .surface_kind, .id => bytes.len != 0,
                    else => true,
                },
                bool => std.mem.eql(u8, bytes, "true") or std.mem.eql(u8, bytes, "false"),
                u32 => number: {
                    for (bytes) |c| if (!std.ascii.isDigit(c)) break :number false;
                    const n = std.fmt.parseInt(u32, bytes, 10) catch break :number false;
                    break :number n <= std.math.maxInt(c_int) and (k != .columns or n != 0);
                },
                f64 => if (std.fmt.parseFloat(f64, bytes)) |n| std.math.isFinite(n) and (k != .step or n > 0) else |_| false,
                else => std.meta.stringToEnum(T, bytes) != null,
            };
            if (!valid) return s.fail(span.start, "invalid value for '{s}'", .{@tagName(k)});
            return .{ .literal = span };
        },
    }
}
