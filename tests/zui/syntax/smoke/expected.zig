const zui_ui = @import("z_kit").native;
const zui_g = @import("reactive_graph");
pub const Props = struct {};
pub const State = struct { props: Props };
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
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    const zui_root_column_1 = try zui_doc.createElement(.column);
    try zui_doc.insert(zui_parent, zui_root_column_1, zui_before);
    const zui_root_column_1_heading_1 = try zui_doc.createElement(.heading);
    try zui_doc.insert(zui_root_column_1, zui_root_column_1_heading_1, null);
    const zui_root_column_1_heading_1_text_1 = try zui_doc.createText("Places");
    try zui_doc.insert(zui_root_column_1_heading_1, zui_root_column_1_heading_1_text_1, null);
    const zui_root_column_1_row_1 = try zui_doc.createElement(.row);
    try zui_doc.insert(zui_root_column_1, zui_root_column_1_row_1, null);
    const zui_root_column_1_row_1_field_1 = try zui_doc.createElement(.field);
    try zui_doc.insert(zui_root_column_1_row_1, zui_root_column_1_row_1_field_1, null);
    try zui_doc.setAttribute(zui_root_column_1_row_1_field_1, .value, "Home");
    const zui_root_column_1_row_1_checkbox_1 = try zui_doc.createElement(.checkbox);
    try zui_doc.insert(zui_root_column_1_row_1, zui_root_column_1_row_1_checkbox_1, null);
    try zui_doc.setAttribute(zui_root_column_1_row_1_checkbox_1, .checked, true);
}
