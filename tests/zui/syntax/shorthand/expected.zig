const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const g = @import("reactive_graph");
const stores = @import("reactive_stores");
pub const Props = struct {
    id: []const u8,
    checked: g.RwSignal(bool),
    value: stores.Store(stores.Vec(u8, 16)),
};
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn effect_id_root_checkbox_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .id, zui_pin.get().props.id);
}
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    var zui_stage: ?zui_ui.Node = null;
    defer if (zui_stage) |zui_node| zui_doc.discardTree(zui_node);
    errdefer zui_owner.deinit();
    const zui_fragment = try zui_doc.createFragment();
    zui_stage = zui_fragment;
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    const zui_root_checkbox_1 = try zui_doc.createElement(.checkbox);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_checkbox_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_checkbox_1 }, effect_id_root_checkbox_1);
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        try zui_rt.bindChecked(zui_owner, zui_doc, zui_root_checkbox_1, zui_pin.get().props.checked);
    }
    const zui_root_field_1 = try zui_doc.createElement(.field);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_field_1);
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        try zui_rt.bindValue(zui_owner, zui_doc, zui_root_field_1, zui_pin.get().props.value);
    }
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
