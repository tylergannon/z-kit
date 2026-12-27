const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct {
    props: Props,
    label: []const u8 = "shared",
};
const Self = State;

const Reader = @import("Reader.zui");
pub const Props = struct { fail: bool = false };

pub fn init(self: *Self, owner: zui_g.Owner) !void {
    try owner.provideContext(Reader.Theme{ .name = self.label });
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    const zui_slot = try zui_rt.pinState(zui_owner, State{ .props = zui_props });
    const zui_pin = zui_slot.get().?.clone();
    defer zui_pin.deinit();
    try init(zui_pin.get(), zui_owner);
    if (!zui_owner.isActive()) return error.Disposed;
    return zui_slot;
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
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
        const zui_args = Reader.Props{
            .fail = zui_pin.get().props.fail,
        };
        try Reader.mount(zui_child, zui_doc, zui_fragment, null, zui_args);
    }
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_child = try zui_owner.child();
        errdefer zui_child.deinit();
        const zui_args = Reader.Props{
        };
        try Reader.mount(zui_child, zui_doc, zui_fragment, null, zui_args);
    }
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
