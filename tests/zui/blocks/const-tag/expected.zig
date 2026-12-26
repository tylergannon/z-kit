const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };
const Self = State;

const g = @import("reactive_graph");
pub const Status = struct { active: bool, text: []const u8 };
pub const Row = struct { id: []const u8, title: []const u8 };
pub const Selection = struct { title: []const u8, index: usize, active: bool };
pub const Props = struct {
    sig: g.ReadSignal(Status),
    rows: g.ReadSignal([]const Row),
    selected: *?Selection,
    reads: *usize,
};
fn count(self: *Self, text: []const u8) []const u8 {
    self.props.reads.* += 1;
    return text;
}
fn choose(self: *Self, selection: Selection) !void {
    self.props.selected.* = selection;
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn effect_disabled_root_column_1_button_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const v = try zui_pin.get().props.sig.get();
    const active = v.active;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .disabled, !active);
}
fn effect_tooltip_root_column_1_button_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const v = try zui_pin.get().props.sig.get();
    const title = v.text;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .tooltip, title);
}
fn effect_a11y_label_root_column_1_button_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const v = try zui_pin.get().props.sig.get();
    try zui_ctx.doc.setAttribute(zui_ctx.node, .a11y_label, v.text);
}
fn effect_class_root_column_1_button_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const v = try zui_pin.get().props.sig.get();
    const active = v.active;
    try zui_rt.setClasses(zui_ctx.doc, zui_ctx.node, "", &.{
        .{ .name = "ready", .enabled = active },
        .{ .name = "waiting", .enabled = !active },
    });
}
fn effect_text_root_column_1_button_1_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const v = try zui_pin.get().props.sig.get();
    const title = v.text;
    const caption = count(zui_pin.get(), title);
    try zui_rt.setCaption(zui_ctx.doc, zui_ctx.node, &.{ caption, " / ", caption });
}
fn zui_select_root_column_1_if_block_1(zui_ctx: zui_Slot) anyerror!?usize {
    const zui_state = zui_ctx;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const v = try zui_pin.get().props.sig.get();
    const active = v.active;
    if (active) return 0;
    return 1;
}
fn effect_text_root_column_1_if_block_1_arm_0_label_1_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const zui_const_root_column_1_if_block_1_arm_0_title = "Ready";
    try zui_ctx.doc.setText(zui_ctx.node, zui_const_root_column_1_if_block_1_arm_0_title);
}
fn effect_text_root_column_1_if_block_1_arm_1_label_1_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const v = try zui_pin.get().props.sig.get();
    const title = v.text;
    const note = title;
    try zui_ctx.doc.setText(zui_ctx.node, note);
}
fn zui_branch_root_column_1_if_block_1(zui_ctx: zui_Slot, zui_arm: usize, zui_at: zui_rt.Mount) anyerror!void {
    const zui_state = zui_ctx;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    switch (zui_arm) {
        0 => {
    const zui_root_column_1_if_block_1_arm_0_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_column_1_if_block_1_arm_0_label_1);
    try zui_doc.setAttribute(zui_root_column_1_if_block_1_arm_0_label_1, .id, "branch");
    const zui_root_column_1_if_block_1_arm_0_label_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_if_block_1_arm_0_label_1, .before = null }).insert(zui_root_column_1_if_block_1_arm_0_label_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_if_block_1_arm_0_label_1_expr_1 }, effect_text_root_column_1_if_block_1_arm_0_label_1_expr_1);
        },
        1 => {
    const zui_root_column_1_if_block_1_arm_1_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_column_1_if_block_1_arm_1_label_1);
    try zui_doc.setAttribute(zui_root_column_1_if_block_1_arm_1_label_1, .id, "branch");
    const zui_root_column_1_if_block_1_arm_1_label_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_if_block_1_arm_1_label_1, .before = null }).insert(zui_root_column_1_if_block_1_arm_1_label_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_if_block_1_arm_1_label_1_expr_1 }, effect_text_root_column_1_if_block_1_arm_1_label_1_expr_1);
        },
        else => unreachable,
    }
}
fn zui_snippet_note(comptime zui_Call_root_snippet_1: type) type {
    return struct {
const zui_Params_root_snippet_1 = struct {
    values: zui_Call.zui_Context,
    const zui_Call = zui_Call_root_snippet_1;
    const zui_names = .{ .value = 0, };
    fn zui_Arg(comptime zui_i: usize) type {
        const zui_fields = @typeInfo(zui_Call.zui_Args).@"struct";
        const zui_static = zui_fields.field_attrs[zui_i].@"comptime";
        const zui_Value = zui_fields.field_types[zui_i];
        return struct {
            ctx: if (zui_static) void else zui_Call.zui_Context,
            fn init(zui_ctx: zui_Call.zui_Context) @This() {
                return .{ .ctx = if (comptime zui_static) {} else zui_ctx };
            }
            pub fn get(zui_arg: @This()) anyerror!zui_Value {
                if (comptime zui_static) return @as(zui_Call.zui_Args, undefined)[zui_i];
                return (try zui_Call.zui_eval(zui_arg.ctx))[zui_i];
            }
            pub fn getUntracked(zui_arg: @This()) anyerror!zui_Value {
                if (comptime zui_static) return zui_arg.get();
                const zui_runtime = zui_arg.ctx.state.rt;
                const zui_observer = zui_runtime.observer;
                zui_runtime.observer = null;
                defer zui_runtime.observer = zui_observer;
                return zui_arg.get();
            }
        };
    }
    pub fn get(zui_self: @This(), comptime zui_name: []const u8) zui_Arg(@field(zui_names, zui_name)) {
        return zui_Arg(@field(zui_names, zui_name)).init(zui_self.values);
    }
    pub fn enclosing(zui_self: @This(), comptime zui_T: type) zui_T {
        return zui_self;
    }
};
const zui_Effect_text_root_snippet_1_label_1_expr_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Params_root_snippet_1 };
fn effect_text_root_snippet_1_label_1_expr_1(zui_ctx: zui_Effect_text_root_snippet_1_label_1_expr_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const caption = (try zui_locals.enclosing(zui_Params_root_snippet_1).get("value").get());
    try zui_ctx.doc.setText(zui_ctx.node, caption);
}
fn run(zui_ctx: zui_Call_root_snippet_1.zui_Context, zui_at: zui_rt.Mount) anyerror!void {
    if (@typeInfo(zui_Call_root_snippet_1.zui_Args).@"struct".field_types.len != 1) @compileError("expected 1 snippet arguments");
    const zui_state = zui_ctx.state;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    const zui_locals = zui_Params_root_snippet_1{ .values = zui_ctx };
    _ = &zui_locals;
    const zui_root_snippet_1_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_snippet_1_label_1);
    try zui_doc.setAttribute(zui_root_snippet_1_label_1, .id, "note");
    const zui_root_snippet_1_label_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_snippet_1_label_1, .before = null }).insert(zui_root_snippet_1_label_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_text_root_snippet_1_label_1_expr_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_snippet_1_label_1_expr_1, .locals = zui_locals }, effect_text_root_snippet_1_label_1_expr_1);
}
    };
}
fn zui_Thunk_root_render_1(comptime zui_Result: type) type {
    return struct {
    const zui_Args = zui_Result;
    const zui_Context = struct { state: zui_Slot };
    const zui_eval = zui_args_root_render_1;
    fn zui_args_root_render_1(zui_ctx: zui_Context) anyerror!zui_Args {
    const zui_state = zui_ctx.state;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    const v = try zui_pin.get().props.sig.get();
    const title = v.text;
    return .{ title };
    }
    };
}
fn zui_Items_root_each_block_1_type() anyerror!type {
    const zui_pin: zui_g.Arc(State) = undefined;
    _ = &zui_pin;
    const props: Props = undefined;
    _ = &props;
    return @TypeOf(zui_infer: {
        const entries = try zui_pin.get().props.rows.get();
        break :zui_infer entries ;
    });
}
const zui_Items_root_each_block_1 = zui_Items_root_each_block_1_type() catch unreachable;
const zui_vec_root_each_block_1 = @typeInfo(zui_Items_root_each_block_1) == .@"struct" and @hasDecl(zui_Items_root_each_block_1, "store_vec");
const zui_Value_root_each_block_1 = if (zui_vec_root_each_block_1) zui_Items_root_each_block_1.Element else @import("std").meta.Elem(zui_Items_root_each_block_1);
const zui_Inputs_root_each_block_1 = struct {
    values: struct { row: zui_Value_root_each_block_1, i: usize },
    const zui_Values = @FieldType(@This(), "values");
    pub fn get(zui_self: @This(), comptime zui_name: []const u8) @FieldType(zui_Values, zui_name) {
        return @field(zui_self.values, zui_name);
    }
    pub fn enclosing(zui_self: @This(), comptime zui_T: type) zui_T {
        return zui_self;
    }
};
fn zui_Key_root_each_block_1_type() anyerror!type {
    const zui_pin: zui_g.Arc(State) = undefined;
    _ = &zui_pin;
    const props: Props = undefined;
    _ = &props;
    const zui_locals: zui_Inputs_root_each_block_1 = undefined;
    _ = &zui_locals;
    return @TypeOf(zui_locals.get("row").id);
}
const zui_Key_root_each_block_1 = zui_Key_root_each_block_1_type() catch unreachable;
const zui_Each_root_each_block_1 = zui_rt.EachBlock(if (zui_Key_root_each_block_1 == []u8) []const u8 else zui_Key_root_each_block_1, zui_Value_root_each_block_1);
fn zui_collect_root_each_block_1(zui_ctx: zui_Slot, zui_scratch: @import("std").mem.Allocator) anyerror![]const zui_Each_root_each_block_1.Entry {
    const zui_state = zui_ctx;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const entries = try zui_pin.get().props.rows.get();
    const zui_items = zui_collection: {
        break :zui_collection entries ;
    };
    const zui_values = if (comptime zui_vec_root_each_block_1) zui_items.slice() else zui_items;
    const zui_entries = try zui_scratch.alloc(zui_Each_root_each_block_1.Entry, zui_values.len);
    for (zui_values, zui_entries, 0..) |zui_item, *zui_entry, zui_index| {
        const zui_locals = zui_Inputs_root_each_block_1{ .values = .{ .row = zui_item, .i = zui_index } };
        _ = &zui_locals;
        const zui_key = zui_locals.get("row").id;
        zui_entry.* = .{ .key = if (comptime zui_Key_root_each_block_1 == []const u8 or zui_Key_root_each_block_1 == []u8) try zui_scratch.dupe(u8, zui_key) else zui_key, .value = zui_item };
    }
    return zui_entries;
}
fn effect_text_root_each_block_1_empty_label_1_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const empty = "No entries";
    try zui_ctx.doc.setText(zui_ctx.node, empty);
}
fn zui_empty_root_each_block_1(zui_ctx: zui_Slot, zui_at: zui_rt.Mount) anyerror!void {
    const zui_state = zui_ctx;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    const zui_root_each_block_1_empty_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_each_block_1_empty_label_1);
    try zui_doc.setAttribute(zui_root_each_block_1_empty_label_1, .id, "empty");
    const zui_root_each_block_1_empty_label_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_each_block_1_empty_label_1, .before = null }).insert(zui_root_each_block_1_empty_label_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_each_block_1_empty_label_1_expr_1 }, effect_text_root_each_block_1_empty_label_1_expr_1);
}
const zui_Row_root_each_block_1 = struct {
    values: struct { row: zui_g.ReadSignal(zui_Value_root_each_block_1), i: zui_g.ReadSignal(usize) },
    const zui_Values = @FieldType(@This(), "values");
    pub fn get(zui_self: @This(), comptime zui_name: []const u8) @FieldType(zui_Values, zui_name) {
        return @field(zui_self.values, zui_name);
    }
    pub fn enclosing(zui_self: @This(), comptime zui_T: type) zui_T {
        return zui_self;
    }
};
fn zui_snippet_entry(comptime zui_Call_root_each_block_1_row_snippet_1: type) type {
    return struct {
const zui_Params_root_each_block_1_row_snippet_1 = struct {
    outer: zui_Row_root_each_block_1,
    values: zui_Call.zui_Context,
    const zui_Call = zui_Call_root_each_block_1_row_snippet_1;
    const zui_names = .{ .row = 0, };
    fn zui_Arg(comptime zui_i: usize) type {
        const zui_fields = @typeInfo(zui_Call.zui_Args).@"struct";
        const zui_static = zui_fields.field_attrs[zui_i].@"comptime";
        const zui_Value = zui_fields.field_types[zui_i];
        return struct {
            ctx: if (zui_static) void else zui_Call.zui_Context,
            fn init(zui_ctx: zui_Call.zui_Context) @This() {
                return .{ .ctx = if (comptime zui_static) {} else zui_ctx };
            }
            pub fn get(zui_arg: @This()) anyerror!zui_Value {
                if (comptime zui_static) return @as(zui_Call.zui_Args, undefined)[zui_i];
                return (try zui_Call.zui_eval(zui_arg.ctx))[zui_i];
            }
            pub fn getUntracked(zui_arg: @This()) anyerror!zui_Value {
                if (comptime zui_static) return zui_arg.get();
                const zui_runtime = zui_arg.ctx.state.rt;
                const zui_observer = zui_runtime.observer;
                zui_runtime.observer = null;
                defer zui_runtime.observer = zui_observer;
                return zui_arg.get();
            }
        };
    }
    pub fn get(zui_self: @This(), comptime zui_name: []const u8) if (@hasField(@TypeOf(zui_names), zui_name)) zui_Arg(@field(zui_names, zui_name)) else @TypeOf(@as(zui_Row_root_each_block_1, undefined).get(zui_name)) {
        if (comptime !@hasField(@TypeOf(zui_names), zui_name)) return zui_self.outer.get(zui_name);
        return zui_Arg(@field(zui_names, zui_name)).init(zui_self.values);
    }
    pub fn enclosing(zui_self: @This(), comptime zui_T: type) zui_T {
        if (comptime zui_T != @This()) return zui_self.outer.enclosing(zui_T);
        return zui_self;
    }
};
const zui_Effect_id_root_each_block_1_row_snippet_1_button_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Params_root_each_block_1_row_snippet_1 };
fn effect_id_root_each_block_1_row_snippet_1_button_1(zui_ctx: zui_Effect_id_root_each_block_1_row_snippet_1_button_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .id, (try zui_locals.get("row").get()));
}
fn zui_onclick_root_each_block_1_row_snippet_1_button_1(comptime zui_Context: type) type {
    return struct {
        fn call(zui_capture: zui_Context, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
            const zui_state = zui_capture.state;
            const zui_pin = (zui_state.get() orelse return).clone();
            defer zui_pin.deinit();
            const props = zui_pin.get().props;
            _ = &props;
            const event = zui_event;
            _ = &event;
            const zui_local_0 = zui_capture.v0.getUntracked() catch |zui_err| switch (@as(anyerror, zui_err)) { error.Absent, error.Disposed => return, else => return zui_err };
            const zui_local_1 = zui_capture.v1.getUntracked() catch |zui_err| switch (@as(anyerror, zui_err)) { error.Absent, error.Disposed => return, else => return zui_err };
            const name = zui_local_0.title;
            const v = try zui_pin.get().props.sig.get();
            const selection = Selection{ .title = name, .index = zui_local_1, .active = v.active };
            return try choose(zui_pin.get(), selection);
        }
    };
}
const zui_Effect_text_root_each_block_1_row_snippet_1_button_1_expr_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Params_root_each_block_1_row_snippet_1 };
fn effect_text_root_each_block_1_row_snippet_1_button_1_expr_1(zui_ctx: zui_Effect_text_root_each_block_1_row_snippet_1_button_1_expr_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const name = (try zui_locals.enclosing(zui_Row_root_each_block_1).get("row").get()).title;
    try zui_ctx.doc.setText(zui_ctx.node, name);
}
fn run(zui_ctx: zui_Call_root_each_block_1_row_snippet_1.zui_Context, zui_at: zui_rt.Mount) anyerror!void {
    if (@typeInfo(zui_Call_root_each_block_1_row_snippet_1.zui_Args).@"struct".field_types.len != 1) @compileError("expected 1 snippet arguments");
    const zui_state = zui_ctx.state;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    const zui_locals = zui_Params_root_each_block_1_row_snippet_1{ .outer = zui_ctx.locals.enclosing(zui_Row_root_each_block_1), .values = zui_ctx };
    _ = &zui_locals;
    const zui_root_each_block_1_row_snippet_1_button_1 = try zui_doc.createElement(.button);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_each_block_1_row_snippet_1_button_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_id_root_each_block_1_row_snippet_1_button_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_each_block_1_row_snippet_1_button_1, .locals = zui_locals }, effect_id_root_each_block_1_row_snippet_1_button_1);
    {
        const zui_capture = .{ .state = zui_state, .v0 = zui_locals.enclosing(zui_Row_root_each_block_1).get("row"), .v1 = zui_locals.enclosing(zui_Row_root_each_block_1).get("i") };
        try zui_rt.listen(zui_owner, zui_doc, zui_root_each_block_1_row_snippet_1_button_1, .click, zui_capture, zui_onclick_root_each_block_1_row_snippet_1_button_1(@TypeOf(zui_capture)).call);
    }
    const zui_root_each_block_1_row_snippet_1_button_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_each_block_1_row_snippet_1_button_1, .before = null }).insert(zui_root_each_block_1_row_snippet_1_button_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_text_root_each_block_1_row_snippet_1_button_1_expr_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_each_block_1_row_snippet_1_button_1_expr_1, .locals = zui_locals }, effect_text_root_each_block_1_row_snippet_1_button_1_expr_1);
}
    };
}
fn zui_Thunk_root_each_block_1_row_render_1(comptime zui_Result: type) type {
    return struct {
    const zui_Args = zui_Result;
    const zui_Context = struct { state: zui_Slot, locals: zui_Row_root_each_block_1 };
    const zui_eval = zui_args_root_each_block_1_row_render_1;
    fn zui_args_root_each_block_1_row_render_1(zui_ctx: zui_Context) anyerror!zui_Args {
    const zui_state = zui_ctx.state;
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    return .{ (try zui_locals.get("row").get()).id };
    }
    };
}
fn zui_row_root_each_block_1(zui_ctx: zui_Slot, zui_row: zui_Each_root_each_block_1.Row, zui_at: zui_rt.Mount) anyerror!void {
    const zui_state = zui_ctx;
    const zui_locals = zui_Row_root_each_block_1{ .values = .{ .row = zui_row.value, .i = zui_row.index } };
    _ = &zui_locals;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    {
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    try zui_snippet_entry(zui_Thunk_root_each_block_1_row_render_1(@TypeOf(.{ (try zui_locals.get("row").get()).id }))).run(.{ .state = zui_state, .locals = zui_locals }, .{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before });
    }
}
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    var zui_stage: ?zui_ui.Node = null;
    defer if (zui_stage) |zui_node| zui_doc.discardTree(zui_node);
    errdefer zui_owner.deinit();
    const zui_fragment = try zui_doc.createFragment();
    zui_stage = zui_fragment;
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    const zui_root_column_1 = try zui_doc.createElement(.column);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_column_1);
    const zui_root_column_1_button_1 = try zui_doc.createElement(.button);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_button_1);
    try zui_doc.setAttribute(zui_root_column_1_button_1, .id, "status");
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_button_1 }, effect_disabled_root_column_1_button_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_button_1 }, effect_tooltip_root_column_1_button_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_button_1 }, effect_a11y_label_root_column_1_button_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_button_1 }, effect_class_root_column_1_button_1);
    const zui_root_column_1_button_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_button_1, .before = null }).insert(zui_root_column_1_button_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_button_1_expr_1 }, effect_text_root_column_1_button_1_expr_1);
    try zui_rt.IfBlock.mount(.{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }, zui_state, zui_select_root_column_1_if_block_1, zui_branch_root_column_1_if_block_1);
    {
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    try zui_snippet_note(zui_Thunk_root_render_1(@TypeOf(zui_infer: {
        const v = try zui_pin.get().props.sig.get();
        const title = v.text;
        break :zui_infer .{ title };
    }))).run(.{ .state = zui_state }, .{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null });
    }
    try zui_Each_root_each_block_1.mount(.{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }, zui_state, zui_collect_root_each_block_1, zui_row_root_each_block_1, zui_empty_root_each_block_1);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
