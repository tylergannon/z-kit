const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const g = @import("reactive_graph");
const ui = @import("z_kit").native;
pub const Props = struct { active: g.RwSignal(bool) };
fn activate(self: *State, _: ui.Event) !void {
    try self.props.active.set(true);
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn effect_class_root_column_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_rt.setClasses(zui_ctx.doc, zui_ctx.node, "editor", &.{
        .{ .name = "active", .enabled = try props.active.get() },
    });
}
fn effect_gap_root_column_1_header_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .gap, 4);
}
fn zui_onclick_root_column_1_header_1_button_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try activate(zui_pin.get(), zui_event);
}
fn effect_text_root_column_1_header_1_button_1_text_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_rt.setCaption(zui_ctx.doc, zui_ctx.node, &.{ "Add ", if (try props.active.get()) "more" else "one" });
}
fn effect_checked_root_column_1_header_1_toggle_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .checked, try props.active.get());
}
fn effect_justify_root_column_1_split_1_row_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .justify, .center);
}
fn effect_hidden_root_column_1_split_1_row_1_spinner_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .hidden, try props.active.get());
}
fn effect_focusable_root_column_1_split_1_overlay_1_label_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .focusable, false);
}
fn effect_text_root_column_1_split_1_overlay_1_label_1_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, if (try props.active.get()) "ready" else "pending");
}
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
    try zui_doc.setAttribute(zui_root_column_1, .gap, 2);
    try zui_doc.setAttribute(zui_root_column_1, .min_width, 300);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1 }, effect_class_root_column_1);
    const zui_root_column_1_header_1 = try zui_doc.createElement(.header);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_header_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_header_1 }, effect_gap_root_column_1_header_1);
    const zui_root_column_1_header_1_button_1 = try zui_doc.createElement(.button);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_header_1, .before = null }).insert(zui_root_column_1_header_1_button_1);
    try zui_doc.setAttribute(zui_root_column_1_header_1_button_1, .id, "add");
    try zui_doc.setAttribute(zui_root_column_1_header_1_button_1, .tooltip, "Add a row");
    try zui_doc.setAttribute(zui_root_column_1_header_1_button_1, .a11y_label, "Add");
    try zui_rt.listen(zui_owner, zui_doc, zui_root_column_1_header_1_button_1, .click, zui_state, zui_onclick_root_column_1_header_1_button_1);
    const zui_root_column_1_header_1_button_1_text_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_header_1_button_1, .before = null }).insert(zui_root_column_1_header_1_button_1_text_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_header_1_button_1_text_1 }, effect_text_root_column_1_header_1_button_1_text_1);
    const zui_root_column_1_header_1_toggle_1 = try zui_doc.createElement(.toggle);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_header_1, .before = null }).insert(zui_root_column_1_header_1_toggle_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_header_1_toggle_1 }, effect_checked_root_column_1_header_1_toggle_1);
    const zui_root_column_1_header_1_toggle_1_icon_1 = try zui_doc.createElement(.icon);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_header_1_toggle_1, .before = null }).insert(zui_root_column_1_header_1_toggle_1_icon_1);
    try zui_doc.setAttribute(zui_root_column_1_header_1_toggle_1_icon_1, .name, "edit-symbolic");
    const zui_root_column_1_separator_1 = try zui_doc.createElement(.separator);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_separator_1);
    const zui_root_column_1_split_1 = try zui_doc.createElement(.split);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_split_1);
    try zui_doc.setAttribute(zui_root_column_1_split_1, .min_height, 240);
    const zui_root_column_1_split_1_row_1 = try zui_doc.createElement(.row);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_split_1, .before = null }).insert(zui_root_column_1_split_1_row_1);
    try zui_doc.setAttribute(zui_root_column_1_split_1_row_1, .@"align", .start);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_split_1_row_1 }, effect_justify_root_column_1_split_1_row_1);
    try zui_doc.setAttribute(zui_root_column_1_split_1_row_1, .grow, true);
    const zui_root_column_1_split_1_row_1_field_1 = try zui_doc.createElement(.field);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_split_1_row_1, .before = null }).insert(zui_root_column_1_split_1_row_1_field_1);
    try zui_doc.setAttribute(zui_root_column_1_split_1_row_1_field_1, .placeholder, "Find");
    try zui_doc.setAttribute(zui_root_column_1_split_1_row_1_field_1, .focusable, true);
    const zui_root_column_1_split_1_row_1_spinner_1 = try zui_doc.createElement(.spinner);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_split_1_row_1, .before = null }).insert(zui_root_column_1_split_1_row_1_spinner_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_split_1_row_1_spinner_1 }, effect_hidden_root_column_1_split_1_row_1_spinner_1);
    const zui_root_column_1_split_1_row_1_popover_1 = try zui_doc.createElement(.popover);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_split_1_row_1, .before = null }).insert(zui_root_column_1_split_1_row_1_popover_1);
    try zui_doc.setAttribute(zui_root_column_1_split_1_row_1_popover_1, .open, false);
    const zui_root_column_1_split_1_row_1_popover_1_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_split_1_row_1_popover_1, .before = null }).insert(zui_root_column_1_split_1_row_1_popover_1_label_1);
    const zui_root_column_1_split_1_row_1_popover_1_label_1_text_1 = try zui_doc.createText("Options");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_split_1_row_1_popover_1_label_1, .before = null }).insert(zui_root_column_1_split_1_row_1_popover_1_label_1_text_1);
    const zui_root_column_1_split_1_overlay_1 = try zui_doc.createElement(.overlay);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_split_1, .before = null }).insert(zui_root_column_1_split_1_overlay_1);
    const zui_root_column_1_split_1_overlay_1_surface_1 = try zui_doc.createElement(.surface);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_split_1_overlay_1, .before = null }).insert(zui_root_column_1_split_1_overlay_1_surface_1);
    try zui_doc.setAttribute(zui_root_column_1_split_1_overlay_1_surface_1, .surface_kind, "canvas");
    const zui_root_column_1_split_1_overlay_1_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_split_1_overlay_1, .before = null }).insert(zui_root_column_1_split_1_overlay_1_label_1);
    try zui_doc.setAttribute(zui_root_column_1_split_1_overlay_1_label_1, .selectable, true);
    try zui_doc.setAttribute(zui_root_column_1_split_1_overlay_1_label_1, .wrap, .word_char);
    try zui_doc.setAttribute(zui_root_column_1_split_1_overlay_1_label_1, .ellipsize, .end);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_split_1_overlay_1_label_1 }, effect_focusable_root_column_1_split_1_overlay_1_label_1);
    const zui_root_column_1_split_1_overlay_1_label_1_text_1 = try zui_doc.createText("Cells ");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_split_1_overlay_1_label_1, .before = null }).insert(zui_root_column_1_split_1_overlay_1_label_1_text_1);
    const zui_root_column_1_split_1_overlay_1_label_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_split_1_overlay_1_label_1, .before = null }).insert(zui_root_column_1_split_1_overlay_1_label_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_split_1_overlay_1_label_1_expr_1 }, effect_text_root_column_1_split_1_overlay_1_label_1_expr_1);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
