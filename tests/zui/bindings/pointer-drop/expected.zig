const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };
const Self = State;

const std = @import("std");
const ui = @import("z_kit").native;
const g = @import("reactive_graph");

pub const Trace = struct {
    hovered: ?ui.Node = null,
    transitions: usize = 0,
    dropped: ?u32 = null,
    receivers: [2]?ui.Node = .{ null, null },
    drops: usize = 0,
};
pub const Props = struct { payload: g.ReadSignal([]const u8), trace: *Trace };

fn hover(self: *Self, event: ui.Event) !void {
    if (event.target != event.currentTarget) return error.UnexpectedBubble;
    self.props.trace.hovered = switch (event.data) {
        .pointerenter => event.target,
        .pointerleave => null,
        else => return error.UnexpectedEvent,
    };
    self.props.trace.transitions += 1;
}

fn receive(self: *Self, node: ui.Node, text: []const u8) !void {
    const trace = self.props.trace;
    if (trace.drops == trace.receivers.len) return error.ExtraDrop;
    trace.dropped = try std.fmt.parseInt(u32, text, 10);
    trace.receivers[trace.drops] = node;
    trace.drops += 1;
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn effect_draggable_root_list_1_list_item_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .draggable, try zui_pin.get().props.payload.get());
}
fn zui_onpointerenter_root_list_1_list_item_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try hover(zui_pin.get(), zui_event);
}
fn zui_onpointerleave_root_list_1_list_item_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try hover(zui_pin.get(), zui_event);
}
fn zui_ondrop_root_list_1_list_item_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const event = zui_event;
    _ = &event;
    return try receive(zui_pin.get(), event.currentTarget, event.data.drop.payload);
}
fn zui_onpointerenter_root_list_1_list_item_1_field_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try hover(zui_pin.get(), zui_event);
}
fn zui_onpointerleave_root_list_1_list_item_1_field_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try hover(zui_pin.get(), zui_event);
}
fn zui_ondrop_root_list_1_list_item_1_field_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const event = zui_event;
    _ = &event;
    return try receive(zui_pin.get(), event.currentTarget, event.data.drop.payload);
}
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    var zui_stage: ?zui_ui.Node = null;
    defer if (zui_stage) |zui_node| zui_doc.discardTree(zui_node);
    errdefer zui_owner.deinit();
    const zui_fragment = try zui_doc.createFragment();
    zui_stage = zui_fragment;
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    const zui_root_list_1 = try zui_doc.createElement(.list);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_list_1);
    const zui_root_list_1_list_item_1 = try zui_doc.createElement(.list_item);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_list_1, .before = null }).insert(zui_root_list_1_list_item_1);
    try zui_doc.setAttribute(zui_root_list_1_list_item_1, .id, "item");
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_list_1_list_item_1 }, effect_draggable_root_list_1_list_item_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_list_1_list_item_1, .pointerenter, zui_state, zui_onpointerenter_root_list_1_list_item_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_list_1_list_item_1, .pointerleave, zui_state, zui_onpointerleave_root_list_1_list_item_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_list_1_list_item_1, .drop, zui_state, zui_ondrop_root_list_1_list_item_1);
    const zui_root_list_1_list_item_1_field_1 = try zui_doc.createElement(.field);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_list_1_list_item_1, .before = null }).insert(zui_root_list_1_list_item_1_field_1);
    try zui_doc.setAttribute(zui_root_list_1_list_item_1_field_1, .id, "editor");
    try zui_doc.setAttribute(zui_root_list_1_list_item_1_field_1, .draggable, "17");
    try zui_rt.listen(zui_owner, zui_doc, zui_root_list_1_list_item_1_field_1, .pointerenter, zui_state, zui_onpointerenter_root_list_1_list_item_1_field_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_list_1_list_item_1_field_1, .pointerleave, zui_state, zui_onpointerleave_root_list_1_list_item_1_field_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_list_1_list_item_1_field_1, .drop, zui_state, zui_ondrop_root_list_1_list_item_1_field_1);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
