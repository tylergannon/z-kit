const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct {
    props: Props,
    label: []const u8 = "from parent",
};

const Child = @import("Child.zui");
pub const Props = struct { content: *?@import("zui_rt").Snippet };

const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
const zui_Capture_root_Child_1 = struct { state: zui_Slot };
fn effect_text_root_Child_1_label_1_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, zui_pin.get().label);
}
fn zui_children_root_Child_1(zui_ctx: zui_Capture_root_Child_1, zui_at: zui_rt.Mount) anyerror!void {
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    const zui_state = zui_ctx.state;
    if (zui_state.get() == null) return error.Disposed;
    const zui_root_Child_1_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_Child_1_label_1);
    const zui_root_Child_1_label_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_Child_1_label_1, .before = null }).insert(zui_root_Child_1_label_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_Child_1_label_1_expr_1 }, effect_text_root_Child_1_label_1_expr_1);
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
        const zui_args = Child.Props{
            .content = zui_pin.get().props.content,
            .children = try zui_rt.Snippet.init(zui_child, zui_Capture_root_Child_1{ .state = zui_state }, zui_children_root_Child_1),
        };
        try Child.mount(zui_child, zui_doc, zui_fragment, null, zui_args);
    }
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
