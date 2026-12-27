const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const g = @import("reactive_graph");
const z = @import("zui_rt");
pub const Props = struct {
    position: g.RwSignal(u32),
    selected_index: g.RwSignal(u32),
    amount: z.Bound(f64),
};
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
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
    const zui_root_split_1 = try zui_doc.createElement(.split);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_split_1);
    try zui_doc.setAttribute(zui_root_split_1, .id, "split");
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_target = zui_pin.get().props.position;
        if (comptime zui_rt.scalarBindError(@TypeOf(zui_target), .position)) |zui_message| @compileError(zui_message);
        try zui_rt.bindPosition(zui_owner, zui_doc, zui_root_split_1, zui_target);
    }
    const zui_root_split_1_select_1 = try zui_doc.createElement(.select);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_split_1, .before = null }).insert(zui_root_split_1_select_1);
    try zui_doc.setAttribute(zui_root_split_1_select_1, .id, "select");
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_target = zui_pin.get().props.selected_index;
        if (comptime zui_rt.scalarBindError(@TypeOf(zui_target), .selected_index)) |zui_message| @compileError(zui_message);
        try zui_rt.bindSelectedIndex(zui_owner, zui_doc, zui_root_split_1_select_1, zui_target);
    }
    const zui_root_split_1_number_1 = try zui_doc.createElement(.number);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_split_1, .before = null }).insert(zui_root_split_1_number_1);
    try zui_doc.setAttribute(zui_root_split_1_number_1, .id, "number");
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_target = zui_pin.get().props.amount;
        if (comptime zui_rt.scalarBindError(@TypeOf(zui_target), .amount)) |zui_message| @compileError(zui_message);
        try zui_rt.bindAmount(zui_owner, zui_doc, zui_root_split_1_number_1, zui_target);
    }
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
