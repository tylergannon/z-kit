const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const ui = @import("z_kit").native;
const g = @import("reactive_graph");
pub const Props = struct {
    checked: g.RwSignal(bool),
    changed: *?bool,
    open: g.RwSignal(bool),
};
fn recordChange(self: *State, e: ui.Event) !void {
    self.props.changed.* = e.data.toggle;
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn zui_onchange_root_toggle_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try recordChange(zui_pin.get(), zui_event);
}
fn zui_ontoggle_root_popover_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const event = zui_event;
    _ = &event;
    return try props.open.set(event.data.toggle);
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
    try zui_doc.setAttribute(zui_root_toggle_1, .id, "tools");
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        try zui_rt.bindChecked(zui_owner, zui_doc, zui_root_toggle_1, zui_pin.get().props.checked);
    }
    try zui_rt.listen(zui_owner, zui_doc, zui_root_toggle_1, .toggle, zui_state, zui_onchange_root_toggle_1);
    const zui_root_toggle_1_text_1 = try zui_doc.createText("Tools");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_toggle_1, .before = null }).insert(zui_root_toggle_1_text_1);
    const zui_root_popover_1 = try zui_doc.createElement(.popover);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_popover_1);
    try zui_doc.setAttribute(zui_root_popover_1, .id, "menu");
    try zui_rt.listen(zui_owner, zui_doc, zui_root_popover_1, .toggle, zui_state, zui_ontoggle_root_popover_1);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
