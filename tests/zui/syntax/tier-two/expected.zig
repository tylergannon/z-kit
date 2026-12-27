const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };

const ui = @import("z_kit").native;
pub const Trace = struct {
    calls: usize = 0,
    kind: ui.events.Kind = undefined,
    target: ui.Node = undefined,
    listener: ui.Node = undefined,
    change: ui.events.Change = undefined,
    checked: bool = false,
};
pub const Props = struct { trace: *Trace };
fn record(self: *State, event: ui.Event) !void {
    const seen = self.props.trace;
    event.stopPropagation();
    seen.calls += 1;
    seen.kind = event.data;
    seen.target = event.target;
    seen.listener = event.currentTarget;
    switch (event.data) {
        .change => |value| seen.change = value,
        .toggle => |value| seen.checked = value,
        else => {},
    }
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn zui_onchange_root_grid_1_switch_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try record(zui_pin.get(), zui_event);
}
fn zui_onfocus_root_grid_1_switch_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try record(zui_pin.get(), zui_event);
}
fn effect_choices_root_grid_1_select_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .choices, "Miles\nKilometres");
}
fn zui_onchange_root_grid_1_select_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try record(zui_pin.get(), zui_event);
}
fn zui_onchange_root_grid_1_number_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try record(zui_pin.get(), zui_event);
}
fn zui_onactivate_root_grid_1_number_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try record(zui_pin.get(), zui_event);
}
fn zui_onreject_root_grid_1_search_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try record(zui_pin.get(), zui_event);
}
fn zui_onactivate_root_grid_1_search_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try record(zui_pin.get(), zui_event);
}
fn zui_onkeydown_root_grid_1_search_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const event = zui_event;
    _ = &event;
    return if (event.data.keydown.key == .escape) event.preventDefault();
}
fn zui_onclick_root_grid_1_link_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const event = zui_event;
    _ = &event;
    return event.preventDefault();
}
fn effect_text_root_grid_1_link_1_text_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_rt.setCaption(zui_ctx.doc, zui_ctx.node, &.{ "Read ", "more" });
}
fn zui_onchange_root_grid_1_split_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try record(zui_pin.get(), zui_event);
}
fn zui_onchange_root_grid_1_split_1_scroll_1_list_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try record(zui_pin.get(), zui_event);
}
fn zui_onactivate_root_grid_1_split_1_scroll_1_list_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try record(zui_pin.get(), zui_event);
}
fn zui_ontoggle_root_grid_1_button_1_window_1(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
    const zui_pin = (zui_state.get() orelse return).clone();
    defer zui_pin.deinit();
    try record(zui_pin.get(), zui_event);
}
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    var zui_stage: ?zui_ui.Node = null;
    defer if (zui_stage) |zui_node| zui_doc.discardTree(zui_node);
    errdefer zui_owner.deinit();
    const zui_fragment = try zui_doc.createFragment();
    zui_stage = zui_fragment;
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    const zui_root_grid_1 = try zui_doc.createElement(.grid);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_grid_1);
    try zui_doc.setAttribute(zui_root_grid_1, .id, "layout");
    try zui_doc.setAttribute(zui_root_grid_1, .columns, 2);
    try zui_doc.setAttribute(zui_root_grid_1, .gap, 6);
    try zui_doc.setAttribute(zui_root_grid_1, .equal, true);
    const zui_root_grid_1_switch_1 = try zui_doc.createElement(.@"switch");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1, .before = null }).insert(zui_root_grid_1_switch_1);
    try zui_doc.setAttribute(zui_root_grid_1_switch_1, .id, "enabled");
    try zui_doc.setAttribute(zui_root_grid_1_switch_1, .checked, true);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_switch_1, .toggle, zui_state, zui_onchange_root_grid_1_switch_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_switch_1, .focus, zui_state, zui_onfocus_root_grid_1_switch_1);
    const zui_root_grid_1_select_1 = try zui_doc.createElement(.select);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1, .before = null }).insert(zui_root_grid_1_select_1);
    try zui_doc.setAttribute(zui_root_grid_1_select_1, .id, "units");
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_grid_1_select_1 }, effect_choices_root_grid_1_select_1);
    try zui_doc.setAttribute(zui_root_grid_1_select_1, .selected_index, 0);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_select_1, .change, zui_state, zui_onchange_root_grid_1_select_1);
    const zui_root_grid_1_number_1 = try zui_doc.createElement(.number);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1, .before = null }).insert(zui_root_grid_1_number_1);
    try zui_doc.setAttribute(zui_root_grid_1_number_1, .id, "level");
    try zui_doc.setAttribute(zui_root_grid_1_number_1, .min, -2.5);
    try zui_doc.setAttribute(zui_root_grid_1_number_1, .max, 2.5);
    try zui_doc.setAttribute(zui_root_grid_1_number_1, .step, 0.25);
    try zui_doc.setAttribute(zui_root_grid_1_number_1, .amount, -0.5);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_number_1, .change, zui_state, zui_onchange_root_grid_1_number_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_number_1, .activate, zui_state, zui_onactivate_root_grid_1_number_1);
    const zui_root_grid_1_search_1 = try zui_doc.createElement(.search);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1, .before = null }).insert(zui_root_grid_1_search_1);
    try zui_doc.setAttribute(zui_root_grid_1_search_1, .id, "query");
    try zui_doc.setAttribute(zui_root_grid_1_search_1, .max_bytes, 8);
    try zui_doc.setAttribute(zui_root_grid_1_search_1, .placeholder, "Find");
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_search_1, .reject, zui_state, zui_onreject_root_grid_1_search_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_search_1, .activate, zui_state, zui_onactivate_root_grid_1_search_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_search_1, .keydown, zui_state, zui_onkeydown_root_grid_1_search_1);
    const zui_root_grid_1_progress_1 = try zui_doc.createElement(.progress);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1, .before = null }).insert(zui_root_grid_1_progress_1);
    try zui_doc.setAttribute(zui_root_grid_1_progress_1, .id, "done");
    try zui_doc.setAttribute(zui_root_grid_1_progress_1, .fraction, 0.625);
    try zui_doc.setAttribute(zui_root_grid_1_progress_1, .passthrough, true);
    const zui_root_grid_1_link_1 = try zui_doc.createElement(.link);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1, .before = null }).insert(zui_root_grid_1_link_1);
    try zui_doc.setAttribute(zui_root_grid_1_link_1, .id, "help");
    try zui_doc.setAttribute(zui_root_grid_1_link_1, .uri, "https://example.org/");
    try zui_doc.setAttribute(zui_root_grid_1_link_1, .cursor, .pointer);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_link_1, .click, zui_state, zui_onclick_root_grid_1_link_1);
    const zui_root_grid_1_link_1_text_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_link_1, .before = null }).insert(zui_root_grid_1_link_1_text_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_grid_1_link_1_text_1 }, effect_text_root_grid_1_link_1_text_1);
    const zui_root_grid_1_split_1 = try zui_doc.createElement(.split);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1, .before = null }).insert(zui_root_grid_1_split_1);
    try zui_doc.setAttribute(zui_root_grid_1_split_1, .id, "panes");
    try zui_doc.setAttribute(zui_root_grid_1_split_1, .position, 100);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_split_1, .change, zui_state, zui_onchange_root_grid_1_split_1);
    const zui_root_grid_1_split_1_scroll_1 = try zui_doc.createElement(.scroll);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_split_1, .before = null }).insert(zui_root_grid_1_split_1_scroll_1);
    try zui_doc.setAttribute(zui_root_grid_1_split_1_scroll_1, .max_height, 300);
    const zui_root_grid_1_split_1_scroll_1_list_1 = try zui_doc.createElement(.list);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_split_1_scroll_1, .before = null }).insert(zui_root_grid_1_split_1_scroll_1_list_1);
    try zui_doc.setAttribute(zui_root_grid_1_split_1_scroll_1_list_1, .id, "results");
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_split_1_scroll_1_list_1, .change, zui_state, zui_onchange_root_grid_1_split_1_scroll_1_list_1);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_split_1_scroll_1_list_1, .activate, zui_state, zui_onactivate_root_grid_1_split_1_scroll_1_list_1);
    const zui_root_grid_1_split_1_scroll_1_list_1_list_item_1 = try zui_doc.createElement(.list_item);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_split_1_scroll_1_list_1, .before = null }).insert(zui_root_grid_1_split_1_scroll_1_list_1_list_item_1);
    try zui_doc.setAttribute(zui_root_grid_1_split_1_scroll_1_list_1_list_item_1, .id, "one");
    try zui_doc.setAttribute(zui_root_grid_1_split_1_scroll_1_list_1_list_item_1, .selected, true);
    const zui_root_grid_1_split_1_scroll_1_list_1_list_item_1_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_split_1_scroll_1_list_1_list_item_1, .before = null }).insert(zui_root_grid_1_split_1_scroll_1_list_1_list_item_1_label_1);
    try zui_doc.setAttribute(zui_root_grid_1_split_1_scroll_1_list_1_list_item_1_label_1, .max_width, 120);
    const zui_root_grid_1_split_1_scroll_1_list_1_list_item_1_label_1_text_1 = try zui_doc.createText("First");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_split_1_scroll_1_list_1_list_item_1_label_1, .before = null }).insert(zui_root_grid_1_split_1_scroll_1_list_1_list_item_1_label_1_text_1);
    const zui_root_grid_1_split_1_scroll_1_list_1_list_item_2 = try zui_doc.createElement(.list_item);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_split_1_scroll_1_list_1, .before = null }).insert(zui_root_grid_1_split_1_scroll_1_list_1_list_item_2);
    try zui_doc.setAttribute(zui_root_grid_1_split_1_scroll_1_list_1_list_item_2, .id, "two");
    const zui_root_grid_1_split_1_scroll_1_list_1_list_item_2_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_split_1_scroll_1_list_1_list_item_2, .before = null }).insert(zui_root_grid_1_split_1_scroll_1_list_1_list_item_2_label_1);
    const zui_root_grid_1_split_1_scroll_1_list_1_list_item_2_label_1_text_1 = try zui_doc.createText("Second");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_split_1_scroll_1_list_1_list_item_2_label_1, .before = null }).insert(zui_root_grid_1_split_1_scroll_1_list_1_list_item_2_label_1_text_1);
    const zui_root_grid_1_split_1_row_1 = try zui_doc.createElement(.row);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_split_1, .before = null }).insert(zui_root_grid_1_split_1_row_1);
    const zui_root_grid_1_split_1_row_1_checkbox_1 = try zui_doc.createElement(.checkbox);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_split_1_row_1, .before = null }).insert(zui_root_grid_1_split_1_row_1_checkbox_1);
    try zui_doc.setAttribute(zui_root_grid_1_split_1_row_1_checkbox_1, .group, "mode");
    const zui_root_grid_1_split_1_row_1_checkbox_2 = try zui_doc.createElement(.checkbox);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_split_1_row_1, .before = null }).insert(zui_root_grid_1_split_1_row_1_checkbox_2);
    try zui_doc.setAttribute(zui_root_grid_1_split_1_row_1_checkbox_2, .group, "mode");
    try zui_doc.setAttribute(zui_root_grid_1_split_1_row_1_checkbox_2, .checked, true);
    const zui_root_grid_1_button_1 = try zui_doc.createElement(.button);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1, .before = null }).insert(zui_root_grid_1_button_1);
    const zui_root_grid_1_button_1_text_1 = try zui_doc.createText("Options");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_button_1, .before = null }).insert(zui_root_grid_1_button_1_text_1);
    const zui_root_grid_1_button_1_window_1 = try zui_doc.createElement(.window);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_button_1, .before = null }).insert(zui_root_grid_1_button_1_window_1);
    try zui_doc.setAttribute(zui_root_grid_1_button_1_window_1, .id, "dialog");
    try zui_doc.setAttribute(zui_root_grid_1_button_1_window_1, .title, "Options");
    try zui_doc.setAttribute(zui_root_grid_1_button_1_window_1, .width, 320);
    try zui_doc.setAttribute(zui_root_grid_1_button_1_window_1, .height, 200);
    try zui_doc.setAttribute(zui_root_grid_1_button_1_window_1, .open, false);
    try zui_rt.listen(zui_owner, zui_doc, zui_root_grid_1_button_1_window_1, .toggle, zui_state, zui_ontoggle_root_grid_1_button_1_window_1);
    const zui_root_grid_1_button_1_window_1_icon_1 = try zui_doc.createElement(.icon);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_button_1_window_1, .before = null }).insert(zui_root_grid_1_button_1_window_1_icon_1);
    try zui_doc.setAttribute(zui_root_grid_1_button_1_window_1_icon_1, .name, "help-about-symbolic");
    try zui_doc.setAttribute(zui_root_grid_1_button_1_window_1_icon_1, .icon_fallback, "?");
    const zui_root_grid_1_popover_1 = try zui_doc.createElement(.popover);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1, .before = null }).insert(zui_root_grid_1_popover_1);
    try zui_doc.setAttribute(zui_root_grid_1_popover_1, .anchor_x, 4);
    try zui_doc.setAttribute(zui_root_grid_1_popover_1, .anchor_y, 5);
    try zui_doc.setAttribute(zui_root_grid_1_popover_1, .anchor_w, 6);
    try zui_doc.setAttribute(zui_root_grid_1_popover_1, .anchor_h, 7);
    const zui_root_grid_1_popover_1_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_popover_1, .before = null }).insert(zui_root_grid_1_popover_1_label_1);
    const zui_root_grid_1_popover_1_label_1_text_1 = try zui_doc.createText("Hint");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_grid_1_popover_1_label_1, .before = null }).insert(zui_root_grid_1_popover_1_label_1_text_1);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
