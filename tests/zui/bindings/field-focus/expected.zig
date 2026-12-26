const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const ui = @import("z_kit").native;
pub const Props = struct { focused: *?ui.Node, changes: *usize };
fn enter(self: *State, event: ui.Event) !void {
    if (event.data != .focus or event.currentTarget != event.target) return error.WrongFocus;
    self.props.focused.* = event.target;
    self.props.changes.* += 1;
}
fn leave(self: *State, event: ui.Event) !void {
    if (event.data != .blur or event.currentTarget != event.target) return error.WrongBlur;
    if (self.props.focused.* != event.target) return error.WrongTarget;
    self.props.focused.* = null;
    self.props.changes.* += 1;
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn zui_onfocus_root_field_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try enter(zui_pin.get(), zui_event);
}
fn zui_onblur_root_field_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try leave(zui_pin.get(), zui_event);
}
fn zui_onfocus_root_button_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try enter(zui_pin.get(), zui_event);
}
fn zui_onblur_root_button_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try leave(zui_pin.get(), zui_event);
}
fn zui_onfocus_root_checkbox_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try enter(zui_pin.get(), zui_event);
}
fn zui_onblur_root_checkbox_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try leave(zui_pin.get(), zui_event);
}
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    var zui_stage: ?zui_ui.Node = null;
    defer if (zui_stage) |zui_node| zui_doc.discardTree(zui_node);
    errdefer zui_owner.deinit();
    const zui_fragment = try zui_doc.createFragment();
    zui_stage = zui_fragment;
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    const zui_root_field_1 = try zui_doc.createElement(.field);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_field_1);
    try zui_doc.setAttribute(zui_root_field_1, .id, "search");
    try zui_rt.listen(zui_owner, zui_doc, zui_root_field_1, .focus, zui_state, zui_onfocus_root_field_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_field_1, .blur, zui_state, zui_onblur_root_field_1);
    const zui_root_button_1 = try zui_doc.createElement(.button);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_button_1);
    try zui_doc.setAttribute(zui_root_button_1, .id, "save");
    try zui_rt.listen(zui_owner, zui_doc, zui_root_button_1, .focus, zui_state, zui_onfocus_root_button_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_button_1, .blur, zui_state, zui_onblur_root_button_1);
    const zui_root_button_1_text_1 = try zui_doc.createText("Save");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_button_1, .before = null }).insert(zui_root_button_1_text_1);
    const zui_root_checkbox_1 = try zui_doc.createElement(.checkbox);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_checkbox_1);
    try zui_doc.setAttribute(zui_root_checkbox_1, .id, "remember");
    try zui_rt.listen(zui_owner, zui_doc, zui_root_checkbox_1, .focus, zui_state, zui_onfocus_root_checkbox_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_checkbox_1, .blur, zui_state, zui_onblur_root_checkbox_1);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
