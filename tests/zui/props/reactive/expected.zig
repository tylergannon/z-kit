const zui_ui = @import("z_kit").native;
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const g = @import("reactive_graph");
pub const Props = struct {
    title: g.ReadSignal([]const u8),
    locked: g.ReadSignal(bool),
};
const zui_Pin = zui_g.Arc(State);
const zui_Slot = zui_g.ArenaItem(zui_Pin);
fn zui_release(pin: *zui_Pin) void {
    pin.deinit();
}
fn zui_init(owner: zui_g.Owner, props: Props) !zui_Slot {
    const pin = try zui_Pin.new(owner.rt.allocator, .{ .props = props });
    errdefer pin.deinit();
    return zui_Slot.newWithDrop(owner, pin, zui_release);
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn effect_text_root_heading_1_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, try props.title.get());
}
fn effect_disabled_root_field_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .disabled, try props.locked.get());
}
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    const zui_root_heading_1 = try zui_doc.createElement(.heading);
    try zui_doc.insert(zui_parent, zui_root_heading_1, zui_before);
    const zui_root_heading_1_expr_1 = try zui_doc.createText("");
    try zui_doc.insert(zui_root_heading_1, zui_root_heading_1_expr_1, null);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_heading_1_expr_1 }, effect_text_root_heading_1_expr_1);
    const zui_root_field_1 = try zui_doc.createElement(.field);
    try zui_doc.insert(zui_parent, zui_root_field_1, zui_before);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_field_1 }, effect_disabled_root_field_1);
}
