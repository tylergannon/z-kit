const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const Props = struct {};
pub const State = struct { props: Props };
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
    const zui_root_column_1 = try zui_doc.createElement(.column);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_column_1);
    const zui_root_column_1_heading_1 = try zui_doc.createElement(.heading);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_heading_1);
    const zui_root_column_1_heading_1_text_1 = try zui_doc.createText("Places");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_heading_1, .before = null }).insert(zui_root_column_1_heading_1_text_1);
    const zui_root_column_1_row_1 = try zui_doc.createElement(.row);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_row_1);
    const zui_root_column_1_row_1_field_1 = try zui_doc.createElement(.field);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_row_1, .before = null }).insert(zui_root_column_1_row_1_field_1);
    try zui_doc.setAttribute(zui_root_column_1_row_1_field_1, .value, "Home");
    const zui_root_column_1_row_1_checkbox_1 = try zui_doc.createElement(.checkbox);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_row_1, .before = null }).insert(zui_root_column_1_row_1_checkbox_1);
    try zui_doc.setAttribute(zui_root_column_1_row_1_checkbox_1, .checked, true);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
