const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const g = @import("reactive_graph");
const z = @import("zui_rt");
pub const Theme = enum { dark, light, system, sepia };
pub const Row = struct { id: []const u8, theme: Theme };
pub const Props = struct {
    theme: z.Bound(Theme),
    rows: g.ReadSignal([]const Row),
    override: g.ReadSignal(?Theme),
};
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
const zui_Choice_root_toggle_1 = struct { state: zui_Slot };
fn zui_choice_root_toggle_1(zui_ctx: zui_Choice_root_toggle_1, comptime zui_Value: type, comptime zui_tracked: bool) anyerror!zui_Value {
    const zui_pin = (zui_ctx.state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const zui_runtime = zui_ctx.state.rt;
    const zui_observer = zui_runtime.observer;
    if (!zui_tracked) zui_runtime.observer = null;
    defer if (!zui_tracked) { zui_runtime.observer = zui_observer; };
    return @as(zui_Value, .dark);
}
const zui_Choice_root_checkbox_1 = struct { state: zui_Slot };
fn zui_choice_root_checkbox_1(zui_ctx: zui_Choice_root_checkbox_1, comptime zui_Value: type, comptime zui_tracked: bool) anyerror!zui_Value {
    const zui_pin = (zui_ctx.state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const zui_runtime = zui_ctx.state.rt;
    const zui_observer = zui_runtime.observer;
    if (!zui_tracked) zui_runtime.observer = null;
    defer if (!zui_tracked) { zui_runtime.observer = zui_observer; };
    return @as(zui_Value, .light);
}
fn zui_Items_root_each_block_1_type() anyerror!type {
    const zui_pin: zui_g.Arc(State) = undefined;
    _ = &zui_pin;
    const props: Props = undefined;
    _ = &props;
    return @TypeOf(try zui_pin.get().props.rows.get() );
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
    const zui_items = zui_collection: {
        break :zui_collection try zui_pin.get().props.rows.get() ;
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
fn zui_snippet_option(comptime zui_Call_root_each_block_1_row_snippet_1: type) type {
    return struct {
const zui_Params_root_each_block_1_row_snippet_1 = struct {
    outer: zui_Row_root_each_block_1,
    values: zui_Call.zui_Context,
    const zui_Call = zui_Call_root_each_block_1_row_snippet_1;
    const zui_names = .{ .id = 0, .forced = 1, };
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
const zui_Effect_id_root_each_block_1_row_snippet_1_toggle_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Params_root_each_block_1_row_snippet_1 };
fn effect_id_root_each_block_1_row_snippet_1_toggle_1(zui_ctx: zui_Effect_id_root_each_block_1_row_snippet_1_toggle_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .id, (try zui_locals.get("id").get()));
}
const zui_Choice_root_each_block_1_row_snippet_1_toggle_1 = struct { state: zui_Slot, v0: @TypeOf(@as(zui_Row_root_each_block_1, undefined).get("row")), v1: @TypeOf(@as(zui_Row_root_each_block_1, undefined).get("i")), v2: @TypeOf(@as(zui_Params_root_each_block_1_row_snippet_1, undefined).get("forced")) };
fn zui_choice_root_each_block_1_row_snippet_1_toggle_1(zui_ctx: zui_Choice_root_each_block_1_row_snippet_1_toggle_1, comptime zui_Value: type, comptime zui_tracked: bool) anyerror!zui_Value {
    const zui_pin = (zui_ctx.state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const zui_runtime = zui_ctx.state.rt;
    const zui_observer = zui_runtime.observer;
    if (!zui_tracked) zui_runtime.observer = null;
    defer if (!zui_tracked) { zui_runtime.observer = zui_observer; };
    const zui_local_0 = try if (zui_tracked) zui_ctx.v0.get() else zui_ctx.v0.getUntracked();
    const zui_local_1 = try if (zui_tracked) zui_ctx.v1.get() else zui_ctx.v1.getUntracked();
    const zui_local_2 = try if (zui_tracked) zui_ctx.v2.get() else zui_ctx.v2.getUntracked();
    const themeChoice = zui_local_0.theme;
    const choice = if (zui_local_1 == 0) themeChoice else Theme.sepia;
    return @as(zui_Value, zui_local_2 orelse choice);
}
fn run(zui_ctx: zui_Call_root_each_block_1_row_snippet_1.zui_Context, zui_at: zui_rt.Mount) anyerror!void {
    if (@typeInfo(zui_Call_root_each_block_1_row_snippet_1.zui_Args).@"struct".field_types.len != 2) @compileError("expected 2 snippet arguments");
    const zui_state = zui_ctx.state;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    const zui_locals = zui_Params_root_each_block_1_row_snippet_1{ .outer = zui_ctx.locals.enclosing(zui_Row_root_each_block_1), .values = zui_ctx };
    _ = &zui_locals;
    const zui_root_each_block_1_row_snippet_1_toggle_1 = try zui_doc.createElement(.toggle);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_each_block_1_row_snippet_1_toggle_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_id_root_each_block_1_row_snippet_1_toggle_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_each_block_1_row_snippet_1_toggle_1, .locals = zui_locals }, effect_id_root_each_block_1_row_snippet_1_toggle_1);
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const model = zui_pin.get().props.theme;
        const group = model;
        const zui_target = group;
        if (comptime zui_rt.groupTargetHasPointers(@TypeOf(zui_target))) @compileError("bind:group requires a value type without pointers");
        const zui_choice_ctx = zui_Choice_root_each_block_1_row_snippet_1_toggle_1{ .state = zui_state, .v0 = zui_locals.enclosing(zui_Row_root_each_block_1).get("row"), .v1 = zui_locals.enclosing(zui_Row_root_each_block_1).get("i"), .v2 = zui_locals.get("forced") };
        try zui_rt.bindGroup(zui_owner, zui_doc, zui_root_each_block_1_row_snippet_1_toggle_1, zui_target, zui_choice_ctx, zui_choice_root_each_block_1_row_snippet_1_toggle_1);
    }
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
    return .{ (try zui_locals.get("row").get()).id, try zui_pin.get().props.override.get() };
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
    try zui_snippet_option(zui_Thunk_root_each_block_1_row_render_1(@TypeOf(.{ (try zui_locals.get("row").get()).id, try zui_pin.get().props.override.get() }))).run(.{ .state = zui_state, .locals = zui_locals }, .{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before });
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
    const zui_root_toggle_1 = try zui_doc.createElement(.toggle);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_toggle_1);
    try zui_doc.setAttribute(zui_root_toggle_1, .id, "dark");
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_target = zui_pin.get().props.theme;
        if (comptime zui_rt.groupTargetHasPointers(@TypeOf(zui_target))) @compileError("bind:group requires a value type without pointers");
        const zui_choice_ctx = zui_Choice_root_toggle_1{ .state = zui_state };
        try zui_rt.bindGroup(zui_owner, zui_doc, zui_root_toggle_1, zui_target, zui_choice_ctx, zui_choice_root_toggle_1);
    }
    const zui_root_checkbox_1 = try zui_doc.createElement(.checkbox);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_checkbox_1);
    try zui_doc.setAttribute(zui_root_checkbox_1, .id, "light");
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_target = zui_pin.get().props.theme;
        if (comptime zui_rt.groupTargetHasPointers(@TypeOf(zui_target))) @compileError("bind:group requires a value type without pointers");
        const zui_choice_ctx = zui_Choice_root_checkbox_1{ .state = zui_state };
        try zui_rt.bindGroup(zui_owner, zui_doc, zui_root_checkbox_1, zui_target, zui_choice_ctx, zui_choice_root_checkbox_1);
    }
    try zui_Each_root_each_block_1.mount(.{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }, zui_state, zui_collect_root_each_block_1, zui_row_root_each_block_1, null);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
