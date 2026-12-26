const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const ui = @import("z_kit").native;
const g = @import("reactive_graph");
pub const Props = struct {
    item_id: g.ReadSignal(u32),
    removed: *?u32,
    owner: g.Owner,
};
fn remove(id: u32, props: Props, e: ui.Event) !void {
    if (e.data != .click or e.target != e.currentTarget) return error.WrongEvent;
    props.owner.deinit();
    props.removed.* = id;
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn zui_onclick_root_button_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const event = zui_event;
    _ = &event;
    return try remove(try props.item_id.getUntracked(), props, event);
}
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    var zui_stage: ?zui_ui.Node = null;
    defer if (zui_stage) |zui_node| zui_doc.discardTree(zui_node);
    errdefer zui_owner.deinit();
    const zui_fragment = try zui_doc.createFragment();
    zui_stage = zui_fragment;
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    const zui_root_button_1 = try zui_doc.createElement(.button);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_button_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_button_1, .click, zui_state, zui_onclick_root_button_1);
    const zui_root_button_1_text_1 = try zui_doc.createText("Delete");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_button_1, .before = null }).insert(zui_root_button_1_text_1);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
