const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const Panel = @import("Panel.zui");
const g = @import("reactive_graph");
pub const Props = struct { caption: g.ReadSignal([]const u8) };
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn zui_snippet_label(comptime zui_Call_root_snippet_1: type) type {
    return struct {
const zui_Params_root_snippet_1 = struct {
    values: zui_Call.zui_Context,
    const zui_Call = zui_Call_root_snippet_1;
    const zui_names = .{ .id = 0, .value = 1, };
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
const zui_Effect_id_root_snippet_1_label_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Params_root_snippet_1 };
fn effect_id_root_snippet_1_label_1(zui_ctx: zui_Effect_id_root_snippet_1_label_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .id, (try zui_locals.get("id").get()));
}
const zui_Effect_text_root_snippet_1_label_1_expr_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Params_root_snippet_1 };
fn effect_text_root_snippet_1_label_1_expr_1(zui_ctx: zui_Effect_text_root_snippet_1_label_1_expr_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, try (try zui_locals.get("value").get()).get());
}
fn run(zui_ctx: zui_Call_root_snippet_1.zui_Context, zui_at: zui_rt.Mount) anyerror!void {
    if (@typeInfo(zui_Call_root_snippet_1.zui_Args).@"struct".field_types.len != 2) @compileError("expected 2 snippet arguments");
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
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_id_root_snippet_1_label_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_snippet_1_label_1, .locals = zui_locals }, effect_id_root_snippet_1_label_1);
    const zui_root_snippet_1_label_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_snippet_1_label_1, .before = null }).insert(zui_root_snippet_1_label_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_text_root_snippet_1_label_1_expr_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_snippet_1_label_1_expr_1, .locals = zui_locals }, effect_text_root_snippet_1_label_1_expr_1);
}
    };
}
const zui_Capture_root_Panel_1 = struct { state: zui_Slot };
fn zui_Thunk_root_Panel_1_render_1(comptime zui_Result: type) type {
    return struct {
    const zui_Args = zui_Result;
    const zui_Context = struct { state: zui_Slot };
    const zui_eval = zui_args_root_Panel_1_render_1;
    fn zui_args_root_Panel_1_render_1(zui_ctx: zui_Context) anyerror!zui_Args {
    const zui_state = zui_ctx.state;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    return .{ "first", zui_pin.get().props.caption };
    }
    };
}
fn zui_Thunk_root_Panel_1_render_2(comptime zui_Result: type) type {
    return struct {
    const zui_Args = zui_Result;
    const zui_Context = struct { state: zui_Slot };
    const zui_eval = zui_args_root_Panel_1_render_2;
    fn zui_args_root_Panel_1_render_2(zui_ctx: zui_Context) anyerror!zui_Args {
    const zui_state = zui_ctx.state;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    return .{ "second", zui_pin.get().props.caption };
    }
    };
}
fn zui_children_root_Panel_1(zui_ctx: zui_Capture_root_Panel_1, zui_at: zui_rt.Mount) anyerror!void {
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    const zui_state = zui_ctx.state;
    if (zui_state.get() == null) return error.Disposed;
    {
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    try zui_snippet_label(zui_Thunk_root_Panel_1_render_1(@TypeOf(.{ "first", zui_pin.get().props.caption }))).run(.{ .state = zui_state }, .{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before });
    }
    {
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    try zui_snippet_label(zui_Thunk_root_Panel_1_render_2(@TypeOf(.{ "second", zui_pin.get().props.caption }))).run(.{ .state = zui_state }, .{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before });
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
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_child = try zui_owner.child();
        errdefer zui_child.deinit();
        const zui_args = Panel.Props{
            .children = try zui_rt.Snippet.init(zui_child, zui_Capture_root_Panel_1{ .state = zui_state }, zui_children_root_Panel_1),
        };
        try Panel.mount(zui_child, zui_doc, zui_fragment, null, zui_args);
    }
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_child = try zui_owner.child();
        errdefer zui_child.deinit();
        const zui_args = Panel.Props{
        };
        try Panel.mount(zui_child, zui_doc, zui_fragment, null, zui_args);
    }
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
