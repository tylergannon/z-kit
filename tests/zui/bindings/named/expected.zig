const zui_ui = @import("z_kit").native;
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const ui = @import("z_kit").native;
pub const Props = struct { count: *usize, owner: @import("reactive_graph").Owner };
fn add(self: *State, _: ui.Event) !void {
    self.props.owner.deinit();
    self.props.count.* += 1;
}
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
const zui_Listener = struct { owner: zui_g.Owner, state: zui_Slot };
const zui_Detach = struct { doc: *zui_ui.Document, token: zui_ui.Listener, rt: *zui_g.Runtime };
fn zui_drop(raw: ?*anyopaque) void {
    const ctx: *zui_Listener = @ptrCast(@alignCast(raw.?));
    ctx.owner.rt.allocator.destroy(ctx);
}
fn zui_detach(ctx: zui_Detach) void {
    ctx.doc.removeEventListener(ctx.token) catch |err| {
        if (err != error.DocumentStopped) ctx.rt.recordImmediateFailure(err);
    };
}
fn zui_listen(owner: zui_g.Owner, state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, kind: zui_ui.events.Kind, call: zui_ui.Callback) !void {
    const ctx = try owner.rt.allocator.create(zui_Listener);
    ctx.* = .{ .owner = owner, .state = state };
    const token = doc.addEventListener(node, kind, call, ctx, zui_drop) catch |err| {
        zui_drop(ctx);
        return err;
    };
    const detach = zui_Detach{ .doc = doc, .token = token, .rt = owner.rt };
    errdefer zui_detach(detach);
    try owner.onCleanup(detach, zui_detach);
}
fn zui_onclick_root_button_1(raw: ?*anyopaque, _: *zui_ui.Document, event: zui_ui.Event) anyerror!void {
    const ctx = @as(*zui_Listener, @ptrCast(@alignCast(raw.?))).*;
    if (!ctx.owner.isActive()) return;
    const pin = (ctx.state.get() orelse return).clone();
    defer pin.deinit();
    try add(pin.get(), event);
}
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    const zui_root_button_1 = try zui_doc.createElement(.button);
    try zui_doc.insert(zui_parent, zui_root_button_1, zui_before);
    try zui_doc.setAttribute(zui_root_button_1, .id, "add");
    try zui_listen(zui_owner, zui_state, zui_doc, zui_root_button_1, .click, zui_onclick_root_button_1);
    const zui_root_button_1_text_1 = try zui_doc.createText("Add");
    try zui_doc.insert(zui_root_button_1, zui_root_button_1_text_1, null);
}
