const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const g = @import("reactive_graph");
pub const Props = struct { open: g.RwSignal(bool), menu: g.RwSignal(bool) };
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn zui_select_root_window_1_column_1_if_block_1(zui_ctx: zui_Slot) anyerror!?usize {
    const zui_state = zui_ctx;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    if (try zui_pin.get().props.menu.get()) return 0;
    return null;
}
fn zui_branch_root_window_1_column_1_if_block_1(zui_ctx: zui_Slot, zui_arm: usize, zui_at: zui_rt.Mount) anyerror!void {
    const zui_state = zui_ctx;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    switch (zui_arm) {
        0 => {
    const zui_root_window_1_column_1_if_block_1_arm_0_popover_1 = try zui_doc.createElement(.popover);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_window_1_column_1_if_block_1_arm_0_popover_1);
    try zui_doc.setAttribute(zui_root_window_1_column_1_if_block_1_arm_0_popover_1, .id, "menu");
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const visible = zui_pin.get().props.menu;
        const zui_target = visible;
        if (comptime zui_rt.scalarBindError(@TypeOf(zui_target), .open)) |zui_message| @compileError(zui_message);
        try zui_rt.bindOpen(zui_owner, zui_doc, zui_root_window_1_column_1_if_block_1_arm_0_popover_1, zui_target);
    }
        },
        else => unreachable,
    }
}
pub fn mountRoot(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_props: Props) anyerror!void {
    try zui_mountWindow(zui_owner, zui_doc, null, null, zui_props);
}
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    try zui_mountWindow(zui_owner, zui_doc, zui_parent, zui_before, zui_props);
}
fn zui_mountWindow(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: ?zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    var zui_stage: ?zui_ui.Node = null;
    errdefer if (zui_stage) |zui_node| zui_doc.discardTree(zui_node);
    errdefer zui_owner.deinit();
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    const zui_root_window_1 = try zui_doc.createElement(.window);
    zui_stage = zui_root_window_1;
    try zui_doc.setAttribute(zui_root_window_1, .id, "window");
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_target = zui_pin.get().props.open;
        if (comptime zui_rt.scalarBindError(@TypeOf(zui_target), .open)) |zui_message| @compileError(zui_message);
        try zui_rt.bindOpen(zui_owner, zui_doc, zui_root_window_1, zui_target);
    }
    const zui_root_window_1_column_1 = try zui_doc.createElement(.column);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_window_1, .before = null }).insert(zui_root_window_1_column_1);
    const zui_root_window_1_column_1_toggle_1 = try zui_doc.createElement(.toggle);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_window_1_column_1, .before = null }).insert(zui_root_window_1_column_1_toggle_1);
    try zui_doc.setAttribute(zui_root_window_1_column_1_toggle_1, .id, "button");
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        try zui_rt.bindChecked(zui_owner, zui_doc, zui_root_window_1_column_1_toggle_1, zui_pin.get().props.menu);
    }
    try zui_rt.IfBlock.mount(.{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_window_1_column_1, .before = null }, zui_state, zui_select_root_window_1_column_1_if_block_1, zui_branch_root_window_1_column_1_if_block_1);
    if (zui_parent) |zui_into|
        try zui_doc.insert(zui_into, zui_root_window_1, zui_before)
    else
        try zui_doc.mount(zui_root_window_1);
}
