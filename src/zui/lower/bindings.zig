//! Resolves element attributes and listener targets independently of component props.
const std = @import("std");
const ui = @import("z_kit").native;
const src = @import("../source.zig");
const syntax = @import("../syntax.zig");
const plan = @import("../plan.zig");
const script = @import("../analyze/script.zig");

pub fn lower(s: *src.Source, scope: plan.Scope, kind: ui.Element, attrs: []const syntax.Attribute) src.Error![]const plan.ElementArg {
    const args = try s.arena.alloc(plan.ElementArg, attrs.len);
    var seen = std.EnumSet(ui.Attribute).empty;
    var count: usize = 0;
    var toggles: std.ArrayList(plan.Binding) = .empty;
    var base: ?plan.Attribute = null;
    for (attrs) |attr| {
        const name = attr.name.text(s);
        const at = attr.name.start;
        if (attr.directive == .bind) return s.unsupported(at, "element binding");
        if (attr.directive == .class) {
            if (attr.value != .expr) return s.fail(at, "class directive requires a braced condition", .{});
            try toggles.append(s.arena, .{ .name = attr.name, .target = try script.expression(s, scope, attr.value.expr) });
            continue;
        }
        if (std.mem.startsWith(u8, name, "on")) {
            const event = std.meta.stringToEnum(enum { onclick, oninput, onchange, onkeydown, onfocus, onblur }, name) orelse
                return s.fail(at, "unknown event '{s}'", .{name});
            // Containers may delegate bubbling events, but focus and blur are target-only.
            if (event == .onfocus or event == .onblur) {
                if (kind != .button and kind != .field and kind != .checkbox)
                    return s.fail(at, "'{s}' is only supported on <button>, <field> or <checkbox>, found <{s}>", .{ name, @tagName(kind) });
            } else {
                const possible = switch (kind) {
                    .field => event == .oninput or event == .onkeydown,
                    .checkbox => event == .onchange,
                    .separator, .spinner, .icon, .surface, .label, .heading => false,
                    else => true,
                };
                if (!possible) return s.fail(at, "'{s}' cannot fire on <{s}>", .{ name, @tagName(kind) });
            }
            if (attr.value != .expr) return s.fail(at, "expected a braced handler", .{});
            const span = attr.value.expr;
            const ident = std.mem.trim(u8, span.text(s), " \t\r\n");
            if (!std.zig.isValidId(ident)) return s.unsupported(span.start, "deferred event statement");
            const sym = scope.lookup(s, ident) orelse return s.fail(span.start, "unknown handler '{s}'", .{ident});
            if (sym.kind != .handler) return s.fail(span.start, "expected a handler function", .{});
            args[count] = .{ .event = .{ .name = attr.name, .kind = switch (event) {
                .onclick => .click,
                .oninput => .edit,
                .onchange => .toggle,
                .onkeydown => .keydown,
                .onfocus => .focus,
                .onblur => .blur,
            }, .handler = .{ .named = span } } };
            count += 1;
            continue;
        }
        const key = attr.key(s, kind) orelse return s.fail(at, "unknown attribute '{s}'", .{name});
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
                    break :number n <= std.math.maxInt(c_int);
                },
                else => std.meta.stringToEnum(T, bytes) != null,
            };
            if (!valid) return s.fail(span.start, "invalid value for '{s}'", .{@tagName(k)});
            return .{ .literal = span };
        },
    }
}
