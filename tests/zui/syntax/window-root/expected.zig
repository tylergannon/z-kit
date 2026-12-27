const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const g = @import("reactive_graph");
pub const Props = struct {
    title: g.ReadSignal([]const u8),
    open: g.RwSignal(bool),
};
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn zui_snippet_caption(comptime zui_Call_root_snippet_1: type) type {
    return struct {
const zui_Params_root_snippet_1 = struct {
    values: zui_Call.zui_Context,
    const zui_Call = zui_Call_root_snippet_1;
    const zui_names = .{ };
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
    try zui_ctx.doc.setText(zui_ctx.node, try zui_pin.get().props.title.get());
}
fn run(zui_ctx: zui_Call_root_snippet_1.zui_Context, zui_at: zui_rt.Mount) anyerror!void {
    if (@typeInfo(zui_Call_root_snippet_1.zui_Args).@"struct".field_types.len != 0) @compileError("expected 0 snippet arguments");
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
    const zui_root_snippet_1_label_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_snippet_1_label_1, .before = null }).insert(zui_root_snippet_1_label_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_text_root_snippet_1_label_1_expr_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_snippet_1_label_1_expr_1, .locals = zui_locals }, effect_text_root_snippet_1_label_1_expr_1);
}
    };
}
fn effect_title_root_window_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .title, try zui_pin.get().props.title.get());
}
fn effect_open_root_window_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .open, try zui_pin.get().props.open.get());
}
fn zui_ontoggle_root_window_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const event = zui_event;
    _ = &event;
    return try zui_pin.get().props.open.set(event.data.toggle);
}
fn zui_Thunk_root_window_1_header_1_render_1(comptime zui_Result: type) type {
    return struct {
    const zui_Args = zui_Result;
    const zui_Context = struct { state: zui_Slot };
    const zui_eval = zui_args_root_window_1_header_1_render_1;
    fn zui_args_root_window_1_header_1_render_1(zui_ctx: zui_Context) anyerror!zui_Args {
    const zui_state = zui_ctx.state;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    return .{  };
    }
    };
}
pub fn mountRoot(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_props: Props) anyerror!void {
    try zui_mountWindow(zui_owner, zui_doc, null, null, zui_props);
}
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    try zui_mountWindow(zui_owner, zui_doc, zui_parent, zui_before, zui_props);
}
fn zui_mountWindow(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: ?zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    var zui_stage: ?zui_ui.Node = null;
    errdefer if (zui_stage) |zui_node| zui_doc.discardTree(zui_node);
    errdefer zui_owner.deinit();
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    const zui_root_window_1 = try zui_doc.createElement(.window);
    zui_stage = zui_root_window_1;
    try zui_doc.setAttribute(zui_root_window_1, .id, "main");
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_window_1 }, effect_title_root_window_1);
    try zui_doc.setAttribute(zui_root_window_1, .width, 800);
    try zui_doc.setAttribute(zui_root_window_1, .height, 600);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_window_1 }, effect_open_root_window_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_window_1, .toggle, zui_state, zui_ontoggle_root_window_1);
    const zui_root_window_1_header_1 = try zui_doc.createElement(.header);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_window_1, .before = null }).insert(zui_root_window_1_header_1);
    try zui_doc.setAttribute(zui_root_window_1_header_1, .id, "bar");
    {
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    try zui_snippet_caption(zui_Thunk_root_window_1_header_1_render_1(@TypeOf(.{  }))).run(.{ .state = zui_state }, .{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_window_1_header_1, .before = null });
    }
    const zui_root_window_1_column_1 = try zui_doc.createElement(.column);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_window_1, .before = null }).insert(zui_root_window_1_column_1);
    try zui_doc.setAttribute(zui_root_window_1_column_1, .id, "content");
    const zui_root_window_1_column_1_button_1 = try zui_doc.createElement(.button);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_window_1_column_1, .before = null }).insert(zui_root_window_1_column_1_button_1);
    const zui_root_window_1_column_1_button_1_text_1 = try zui_doc.createText("Continue");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_window_1_column_1_button_1, .before = null }).insert(zui_root_window_1_column_1_button_1_text_1);
    if (zui_parent) |zui_into|
        try zui_doc.insert(zui_into, zui_root_window_1, zui_before)
    else
        try zui_doc.mount(zui_root_window_1);
}
