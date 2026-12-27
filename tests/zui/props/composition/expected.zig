const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct {
    props: Props,
    increment: usize = 2,
};
const Self = State;

const Child = @import("Child.zui");
const g = @import("reactive_graph");
pub const Props = struct {
    title: g.ReadSignal([]const u8),
    selected: g.RwSignal(bool),
    clicks: *usize,
};

fn clicked(self: *Self, value: bool) !void {
    if (value) self.props.clicks.* += self.increment;
}
fn changed(self: *Self, value: bool) !void {
    if (!value) self.props.clicks.* += 1;
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
const zui_Capture_root_Child_1 = struct { state: zui_Slot };
const zui_Field_root_Child_1_on_click = @FieldType(Child.Props, "on_click");
const zui_Callback_root_Child_1_on_click = switch (@typeInfo(zui_Field_root_Child_1_on_click)) { .optional => |zui_opt| zui_opt.child, else => zui_Field_root_Child_1_on_click };
fn zui_call_root_Child_1_on_click(zui_ctx: zui_Capture_root_Child_1, event: zui_Callback_root_Child_1_on_click.Payload) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    try clicked(zui_pin.get(), event);
}
const zui_Field_root_Child_1_on_change = @FieldType(Child.Props, "on_change");
const zui_Callback_root_Child_1_on_change = switch (@typeInfo(zui_Field_root_Child_1_on_change)) { .optional => |zui_opt| zui_opt.child, else => zui_Field_root_Child_1_on_change };
fn zui_call_root_Child_1_on_change(zui_ctx: zui_Capture_root_Child_1, event: zui_Callback_root_Child_1_on_change.Payload) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    _ = &event;
    return try changed(zui_pin.get(), event);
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
            .title = zui_pin.get().props.title,
            .selected = zui_pin.get().props.selected,
            .on_click = try zui_Callback_root_Child_1_on_click.init(zui_child, zui_Capture_root_Child_1{ .state = zui_state }, zui_call_root_Child_1_on_click),
            .on_change = try zui_Callback_root_Child_1_on_change.init(zui_child, zui_Capture_root_Child_1{ .state = zui_state }, zui_call_root_Child_1_on_change),
            .id = "save",
            .enabled = true,
        };
        comptime {
            const zui_T = @TypeOf(zui_args.selected);
            if (@typeInfo(zui_T) != .@"struct" or !@hasDecl(zui_T, "get") or !@hasDecl(zui_T, "set"))
                @compileError("bind: requires a writable handle");
            const zui_V = @typeInfo(@typeInfo(@TypeOf(zui_T.get)).@"fn".return_type.?).error_union.payload;
            if (zui_T == zui_g.ReadSignal(zui_V) or zui_T == zui_g.Memo(zui_V) or
                zui_T == zui_g.ArcReadSignal(zui_V) or zui_T == zui_g.ArcMemo(zui_V))
                @compileError("bind: requires a writable handle");
        }
        try Child.mount(zui_child, zui_doc, zui_fragment, null, zui_args);
    }
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
