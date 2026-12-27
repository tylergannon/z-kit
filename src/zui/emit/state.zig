//! Emits nominal component state separately from stateless template code.
const std = @import("std");
const src = @import("../source.zig");
const plan = @import("../plan.zig");
const output = @import("writer.zig");
const Writer = output.Writer;

pub fn declarations(w: *Writer, script: plan.Script) src.Error!void {
    try w.write(
        \\const zui_ui = @import("z_kit").native;
        \\const zui_rt = @import("zui_rt");
        \\const zui_g = @import("reactive_graph");
        \\
    );
    if (!script.has_props) try w.write("pub const Props = struct {};\n");
    var hook: ?src.Span = null;
    var has_self = false;
    for (script.symbols) |symbol| {
        const name = symbol.name.text(w.source);
        if (symbol.kind == .module and std.mem.eql(u8, name, "Self")) has_self = true;
        if (symbol.kind == .handler and std.mem.eql(u8, name, "init")) hook = symbol.name;
    }
    var has_fields = false;
    for (script.declarations) |decl| {
        if (decl.kind != .field) continue;
        if (!has_fields) try w.write("pub const State = struct {\n    props: Props,\n");
        has_fields = true;
        try w.write("    ");
        try w.copy(decl.span);
        try w.write("\n");
    }
    try w.write(if (has_fields) "};\n" else "pub const State = struct { props: Props };\n");
    if (!has_self and script.declarations.len > 0) {
        const end = script.declarations[script.declarations.len - 1].span.end;
        var tokens = std.zig.Tokenizer.init(w.source.text[script.declarations[0].span.start..]);
        while (true) {
            const tok = tokens.next();
            if (tok.tag == .eof or tok.loc.start + script.declarations[0].span.start >= end) break;
            if (tok.tag == .identifier and std.mem.eql(u8, tokens.buffer[tok.loc.start..tok.loc.end], "Self")) {
                try w.write("const Self = State;\n");
                break;
            }
        }
    }
    for (script.declarations) |decl| {
        switch (decl.kind) {
            .decl => try w.copy(decl.span),
            .field => continue,
            else => return w.source.unsupported(decl.span.start, "script declaration"),
        }
        if (w.pos.column != 1) try w.write("\n");
    }
    try w.write(
        \\const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
        \\fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
        \\
    );
    if (hook) |name| {
        const first = w.pos;
        try w.write(
            \\    const zui_slot = try zui_rt.pinState(zui_owner, State{ .props = zui_props });
            \\    const zui_pin = zui_slot.get().?.clone();
            \\    defer zui_pin.deinit();
            \\    try
        );
        try w.write(" ");
        try w.copy(name);
        try w.write("(zui_pin.get(), zui_owner);\n");
        try w.write("    if (!zui_owner.isActive()) return error.Disposed;\n    return zui_slot;\n");
        try w.mark(first, name.start, .start);
    } else try w.write("    return zui_rt.pinState(zui_owner, State{ .props = zui_props });\n");
    try w.write(
        \\}
        \\const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
        \\
    );
}

pub fn expression(w: *Writer, expr: plan.Expr) src.Error!void {
    return emitExpression(w, expr, .{});
}

pub const Reads = struct {
    captures: ?[]const plan.Reference = null,
    callback: bool = false,
    event_param: bool = false,
    locals: []const u8 = "zui_locals",
};

pub fn localIndex(refs: []const plan.Reference, ref: plan.Reference) ?usize {
    for (refs, 0..) |other, i| if (ref.symbol.name.start == other.symbol.name.start) return i;
    return null;
}

pub fn local(w: *Writer, symbol: plan.Symbol, locals: []const u8) src.Error!void {
    try w.write(locals);
    if (symbol.frame) |frame| try w.print(".enclosing({s})", .{frame});
    try w.print(".get(\"{f}\")", .{std.zig.fmtString(symbol.name.text(w.source))});
}

pub fn constants(w: *Writer, defs: []const plan.Symbol, indent: []const u8, reads: Reads) src.Error!void {
    for (defs) |sym| {
        const first = w.pos;
        try w.print("{s}const ", .{indent});
        if (sym.alias) |alias| try w.write(alias) else try w.copy(sym.name);
        try w.write(" = ");
        try emitExpression(w, sym.initializer.?.*, reads);
        try w.write(";\n");
        try w.mark(first, sym.name.start, .start);
    }
}

pub fn emitExpression(w: *Writer, expr: plan.Expr, reads: Reads) src.Error!void {
    var cursor = expr.span.start;
    for (expr.refs) |ref| {
        const token = ref.token;
        if (ref.symbol.kind == .module or (reads.event_param and std.mem.eql(u8, token.text(w.source), "event"))) continue;
        if (ref.symbol.kind == .constant and ref.symbol.alias == null) continue;
        if (ref.symbol.kind == .handler) {
            // A bare function is still a function. Insert a receiver only at
            // the opening paren of a direct call, preserving intervening trivia.
            var tokens = std.zig.Tokenizer.init(w.source.text[token.end..]);
            const paren = tokens.next();
            if (paren.tag != .l_paren or token.end + paren.loc.end > expr.span.end) continue;
            cursor = try copyUntil(w, cursor, token.end + paren.loc.end);
            const first = w.pos;
            try w.write("zui_pin.get()");
            if (tokens.next().tag != .r_paren) try w.write(", ");
            try w.mark(first, token.start, .start);
            continue;
        }
        cursor = try copyUntil(w, cursor, token.start);
        const first = w.pos;
        switch (ref.symbol.kind) {
            .field => try w.write("zui_pin.get()."),
            .props => try w.write("zui_pin.get().props."),
            .constant => {
                try w.write(ref.symbol.alias.?);
                cursor = token.end;
            },
            .item, .index, .parameter => {
                if (reads.captures) |captures| {
                    try w.print("zui_local_{d}", .{localIndex(captures, ref).?});
                } else {
                    const read = ref.symbol.kind != .parameter;
                    if (read) try w.write("(try ");
                    try local(w, ref.symbol, reads.locals);
                    if (read) try w.write(if (reads.callback) ".getUntracked())" else ".get())");
                }
                cursor = token.end;
            },
            .module, .handler => unreachable,
        }
        try w.mark(first, token.start, .start);
    }
    _ = try copyUntil(w, cursor, expr.span.end);
    // Keep synthetic punctuation out of an authored line comment or multiline string.
    if (std.mem.indexOf(u8, expr.span.text(w.source), "//") != null or
        std.mem.indexOf(u8, expr.span.text(w.source), "\\\\") != null) try w.write("\n    ");
}

fn copyUntil(w: *Writer, start: usize, end: usize) src.Error!usize {
    if (end > start) try w.copy(.{ .start = start, .end = end });
    return end;
}

pub fn component(w: *Writer, pass: output.Pass, site: plan.Site, child: plan.Component, parent: []const u8, before: []const u8, body: output.Body) src.Error!void {
    const first = w.pos;
    if (pass == .declarations) {
        var capture = child.children.len != 0;
        for (child.args) |arg| if (arg == .callback) {
            capture = true;
        };
        if (capture) {
            try w.print("const zui_Capture_{s} = struct {{ state: zui_Slot", .{site.name});
            if (w.locals) |frame| try w.print(", locals: {s}", .{frame});
            try w.write(" };\n");
        }
        for (child.args) |arg| {
            if (arg == .callback) try callback(w, site, child.tag, arg.callback);
        }
        if (child.children.len != 0) {
            try body(w, .declarations, child.children, "zui_at.parent", "zui_at.before");
            try w.print("fn zui_children_{s}(zui_ctx: zui_Capture_{s}, zui_at: zui_rt.Mount) anyerror!void {{\n", .{ site.name, site.name });
            try w.write(
                \\    const zui_owner = zui_at.owner;
                \\    const zui_doc = zui_at.doc;
                \\    const zui_state = zui_ctx.state;
                \\    if (zui_state.get() == null) return error.Disposed;
                \\
            );
            if (w.locals != null) try w.write("    const zui_locals = zui_ctx.locals;\n    _ = &zui_locals;\n");
            try body(w, .mount, child.children, "zui_at.parent", "zui_at.before");
            try w.write("}\n");
        }
    } else {
        // Evaluate authored props once with the parent's state pinned. The
        // child's mount stages its own fragment and owns all descendants.
        try w.write(
            \\    {
            \\        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
            \\        defer zui_pin.deinit();
            \\        const props = zui_pin.get().props;
            \\        _ = &props;
            \\        const zui_child = try zui_owner.child();
            \\        errdefer zui_child.deinit();
            \\
        );
        try arguments(w, site, child);
        for (child.args) |arg| if (arg == .bind_prop) {
            const at = w.pos;
            try w.write("        comptime {\n            const zui_T = @TypeOf(zui_args.");
            try fieldName(w, arg.bind_prop.name);
            try w.write(
                \\);
                \\            if (@typeInfo(zui_T) != .@"struct" or !@hasDecl(zui_T, "get") or !@hasDecl(zui_T, "set"))
                \\                @compileError("bind: requires a writable handle");
                \\            const zui_V = @typeInfo(@typeInfo(@TypeOf(zui_T.get)).@"fn".return_type.?).error_union.payload;
                \\            if (zui_T == zui_g.ReadSignal(zui_V) or zui_T == zui_g.Memo(zui_V) or
                \\                zui_T == zui_g.ArcReadSignal(zui_V) or zui_T == zui_g.ArcMemo(zui_V))
                \\                @compileError("bind: requires a writable handle");
                \\        }
                \\
            );
            try w.mark(at, arg.bind_prop.target.span.start, .start);
        };
        try w.write("        try ");
        try w.copy(child.tag);
        try w.print(".mount(zui_child, zui_doc, {s}, {s}, zui_args);\n    }}\n", .{ parent, before });
    }
    try w.mark(first, child.tag.start, .start);
}

fn fieldName(w: *Writer, name: src.Span) src.Error!void {
    const bytes = name.text(w.source);
    if (std.zig.isValidId(bytes)) return w.copy(name);
    const first = w.pos;
    try w.print("{f}", .{std.zig.fmtId(bytes)});
    try w.mark(first, name.start, .start);
}

fn context(w: *Writer, site: plan.Site) src.Error!void {
    try w.print("zui_Capture_{s}{{ .state = zui_state", .{site.name});
    if (w.locals != null) try w.write(", .locals = zui_locals");
    try w.write(" }");
}

fn arguments(w: *Writer, site: plan.Site, child: plan.Component) src.Error!void {
    var defs: plan.Constants = .{};
    var has_spreads = false;
    for (child.args) |arg| switch (arg) {
        .prop => |prop| {
            has_spreads = has_spreads or prop.spread;
            if (prop.value == .expr) try defs.add(w.source.arena, prop.value.expr);
        },
        .bind_prop => |bind| try defs.add(w.source.arena, bind.target),
        .callback, .bind_this => {},
    };
    try constants(w, defs.ordered.items, "        ", .{});
    try w.write(if (has_spreads) "        const zui_Props = " else "        const zui_args = ");
    try w.copy(child.tag);
    try w.write(if (has_spreads) ".Props;\n        var zui_args: zui_Props = undefined;\n" else ".Props{\n");
    const prefix = if (has_spreads) "        zui_args." else "            .";
    const suffix = if (has_spreads) ";\n" else ",\n";
    var spreads: usize = 0;
    for (child.args, 0..) |arg, i| {
        if (arg == .prop and arg.prop.spread) {
            try spread(w, child.tag, arg.prop.value.expr, spreads, child.args[0..i]);
            spreads += 1;
            continue;
        }
        const first = w.pos;
        try w.write(prefix);
        try argument(w, site, arg);
        try w.write(suffix);
        try w.mark(first, argumentName(arg).start, .start);
    }
    if (child.children.len != 0) {
        try w.write(prefix);
        try w.write("children = try zui_rt.Snippet.init(zui_child, ");
        try context(w, site);
        try w.print(", zui_children_{s})", .{site.name});
        try w.write(suffix);
    }
    if (has_spreads) try finishProps(w, child, spreads) else try w.write("        };\n");
}

fn spread(w: *Writer, tag: src.Span, expr: plan.Expr, index: usize, earlier: []const plan.ChildArg) src.Error!void {
    const first = w.pos;
    try w.print("        const zui_spread_{d} = ", .{index});
    try expression(w, expr);
    try w.print(";\n        if (comptime @typeInfo(@TypeOf(zui_spread_{d})) != .@\"struct\") @compileError(\"spread requires a struct\");\n", .{index});
    for (earlier) |arg| if (arg == .bind_prop) {
        const name = std.zig.fmtString(arg.bind_prop.name.text(w.source));
        try w.print("        if (comptime @hasField(@TypeOf(zui_spread_{d}), \"{f}\")) @compileError(\"spread overrides 'bind:{f}'\");\n", .{ index, name, name });
    };
    try w.print(
        \\        inline for (@typeInfo(@TypeOf(zui_spread_{d})).@"struct".field_names) |zui_field| {{
        \\            if (!@hasField(zui_Props, zui_field)) @compileError("spread field '" ++ zui_field ++ "' is not a prop of <{f}>");
        \\            @field(zui_args, zui_field) = @field(zui_spread_{d}, zui_field);
        \\        }}
        \\
    , .{ index, std.zig.fmtString(tag.text(w.source)), index });
    try w.mark(first, expr.span.start, .start);
}

// The marker records only names. Values were already evaluated once, in
// order, with the destination field supplying their result type.
fn finishProps(w: *Writer, child: plan.Component, spreads: usize) src.Error!void {
    const first = w.pos;
    try w.write("        if (zui_rt.finishProps(zui_Props, &zui_args, &.{ ");
    for (0..spreads) |i| try w.print("@TypeOf(zui_spread_{d}), ", .{i});
    try w.write("@TypeOf(.{");
    for (child.args) |arg| {
        if (arg == .prop and arg.prop.spread) continue;
        try w.write(" .");
        try fieldName(w, argumentName(arg));
        try w.write(" = {},");
    }
    if (child.children.len != 0) try w.write(" .children = {},");
    try w.write(" }) })) |zui_missing|\n");
    try w.print("            @compileError(\"missing props on <{f}> '\" ++ zui_missing ++ \"'\");\n", .{std.zig.fmtString(child.tag.text(w.source))});
    try w.mark(first, child.tag.start, .start);
}

fn argumentName(arg: plan.ChildArg) src.Span {
    return switch (arg) {
        inline else => |a| a.name,
    };
}

fn argument(w: *Writer, site: plan.Site, arg: plan.ChildArg) src.Error!void {
    const name = argumentName(arg);
    try fieldName(w, name);
    try w.write(" = ");
    switch (arg) {
        .prop => |prop| switch (prop.value) {
            .flag => try w.write("true"),
            .literal => |span| {
                const start = w.pos;
                try w.print("\"{f}\"", .{std.zig.fmtString(span.text(w.source))});
                try w.mark(start, span.start, .start);
            },
            .expr => |expr| try expression(w, expr),
        },
        .bind_prop => |bind| try expression(w, bind.target),
        .callback => {
            const id = try callbackId(w, site, name);
            try w.print("try zui_Callback_{s}.init(zui_child, ", .{id});
            try context(w, site);
            try w.print(", zui_call_{s})", .{id});
        },
        .bind_this => unreachable, // The component contract returns no Document node.
    }
}

fn callbackId(w: *Writer, site: plan.Site, name: src.Span) src.Error![]const u8 {
    const key = name.text(w.source);
    if (std.zig.isValidId(key)) return std.fmt.allocPrint(w.source.arena, "{s}_{s}", .{ site.name, key });
    return std.fmt.allocPrint(w.source.arena, "{s}_escaped_{x}", .{ site.name, key });
}

fn callback(w: *Writer, site: plan.Site, tag: src.Span, cb: plan.Callback) src.Error!void {
    const first = w.pos;
    const id = try callbackId(w, site, cb.name);
    try w.print("const zui_Field_{s} = @FieldType(", .{id});
    try w.copy(tag);
    try w.print(".Props, \"{f}\");\n", .{std.zig.fmtString(cb.name.text(w.source))});
    try w.print("const zui_Callback_{s} = switch (@typeInfo(zui_Field_{s})) {{ .optional => |zui_opt| zui_opt.child, else => zui_Field_{s} }};\n", .{ id, id, id });
    try w.print("fn zui_call_{s}(zui_ctx: zui_Capture_{s}, event: zui_Callback_{s}.Payload) anyerror!void {{\n", .{ id, site.name, id });
    try w.write("    const zui_pin = (zui_ctx.state.get() orelse return error.Disposed).clone();\n    defer zui_pin.deinit();\n");
    switch (cb.handler) {
        .named => |name| {
            try w.write("    try ");
            try w.copy(name);
            try w.write("(zui_pin.get(), event);\n");
        },
        .deferred => |expr| {
            if (w.locals != null) try w.write("    const zui_locals = zui_ctx.locals;\n    _ = &zui_locals;\n");
            try w.write("    const props = zui_pin.get().props;\n    _ = &props;\n    _ = &event;\n");
            var defs: plan.Constants = .{};
            // The callback parameter shadows any template binding named event.
            for (expr.refs) |ref| {
                if (!std.mem.eql(u8, ref.token.text(w.source), "event"))
                    try defs.addReference(w.source.arena, ref);
            }
            try constants(w, defs.ordered.items, "    ", .{ .callback = true });
            try w.write("    return ");
            try emitExpression(w, expr, .{ .callback = true, .event_param = true });
            try w.write(";\n");
        },
    }
    try w.write("}\n");
    try w.mark(first, cb.name.start, .start);
}
