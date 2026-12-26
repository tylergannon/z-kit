const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const g = @import("reactive_graph");
pub const Props = struct {
    page: g.ReadSignal(u8),
    title: g.ReadSignal([]const u8),
    runtime: *g.Runtime,
    branch: *?g.Owner,
};
fn captureTitle(self: *State) !g.ReadSignal([]const u8) {
    self.props.branch.* = g.Owner.current(self.props.runtime) orelse return error.NoBranch;
    return self.props.title;
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn zui_snippet_heading(comptime zui_Args_root_snippet_1: type) type {
    return struct {
const zui_Params_root_snippet_1 = struct {
    values: zui_Args_root_snippet_1,
    const zui_Values = @FieldType(@This(), "values");
    const zui_names = .{ .value = "0", };
    pub fn get(zui_self: @This(), comptime zui_name: []const u8) @FieldType(zui_Values, @field(zui_names, zui_name)) {
        return @field(zui_self.values, @field(zui_names, zui_name));
    }
    pub fn enclosing(zui_self: @This(), comptime zui_T: type) zui_T {
        return zui_self;
    }
};
const zui_Effect_text_root_snippet_1_heading_1_expr_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Params_root_snippet_1 };
fn effect_text_root_snippet_1_heading_1_expr_1(zui_ctx: zui_Effect_text_root_snippet_1_heading_1_expr_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, try zui_locals.get("value").get());
}
fn run(zui_state: zui_Slot, zui_at: zui_rt.Mount, zui_caller: anytype, zui_args: zui_Args_root_snippet_1) anyerror!void {
    if (zui_args.len != 1) @compileError("expected 1 snippet arguments");
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    _ = zui_caller;
    const zui_locals = zui_Params_root_snippet_1{ .values = zui_args };
    _ = &zui_locals;
    const zui_root_snippet_1_heading_1 = try zui_doc.createElement(.heading);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_snippet_1_heading_1);
    const zui_root_snippet_1_heading_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_snippet_1_heading_1, .before = null }).insert(zui_root_snippet_1_heading_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_text_root_snippet_1_heading_1_expr_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_snippet_1_heading_1_expr_1, .locals = zui_locals }, effect_text_root_snippet_1_heading_1_expr_1);
}
    };
}
fn zui_select_root_if_block_1(zui_ctx: zui_Slot) anyerror!?usize {
    const zui_state = zui_ctx;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    if (try props.page.get() < 2) return 0;
    if (try props.page.get() == 2) return 1;
    return 2;
}
fn zui_branch_root_if_block_1(zui_ctx: zui_Slot, zui_arm: usize, zui_at: zui_rt.Mount) anyerror!void {
    const zui_state = zui_ctx;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    switch (zui_arm) {
        0 => {
    {
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const zui_args_value = .{ try captureTitle(zui_pin.get()) };
    try zui_snippet_heading(@TypeOf(zui_args_value)).run(zui_state, .{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }, {}, zui_args_value);
    }
        },
        1 => {
    const zui_root_if_block_1_arm_1_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_if_block_1_arm_1_label_1);
    try zui_doc.setAttribute(zui_root_if_block_1_arm_1_label_1, .id, "loading");
    const zui_root_if_block_1_arm_1_label_1_text_1 = try zui_doc.createText("Loading");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_if_block_1_arm_1_label_1, .before = null }).insert(zui_root_if_block_1_arm_1_label_1_text_1);
        },
        2 => {
    const zui_root_if_block_1_arm_2_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_if_block_1_arm_2_label_1);
    try zui_doc.setAttribute(zui_root_if_block_1_arm_2_label_1, .id, "empty");
    const zui_root_if_block_1_arm_2_label_1_text_1 = try zui_doc.createText("Nothing here");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_if_block_1_arm_2_label_1, .before = null }).insert(zui_root_if_block_1_arm_2_label_1_text_1);
        },
        else => unreachable,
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
    try zui_rt.IfBlock.mount(.{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }, zui_state, zui_select_root_if_block_1, zui_branch_root_if_block_1);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
