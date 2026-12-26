//! The GTK host by itself: focus, echoes, embedding and each kind of element.
//! Changes made through GTK's own calls, outside a batch, stand for the user's.
const std = @import("std");
const ui = @import("z_kit").native;
const desktop = @import("desktop");
const gtk = @import("inspect.zig");
const Document = ui.Document;
const Node = ui.Node;
const Widget = gtk.Widget;
const Host = desktop.Host;
const expect = std.testing.expect;
const equal = std.testing.expectEqual;
const strings = std.testing.expectEqualStrings;

extern fn zv_gtk_new_embedded(u32, *const fn (?*anyopaque, u32, *const ui.sdk.Input) callconv(.c) c_int, ?*anyopaque) ?*Host;
extern fn zv_gtk_root(*Host) ?*Widget;
const Surface = extern struct {
    create: *const fn (?*anyopaque, ui.sdk.Ref, [*:0]const u8, *?*anyopaque) callconv(.c) ?*Widget,
    destroy: ?*const fn (?*anyopaque, ?*anyopaque) callconv(.c) void,
    context: ?*anyopaque,
};
extern fn zv_gtk_register_surface(*Host, [*:0]const u8, Surface) void;

extern fn gtk_window_new() *Widget;
extern fn gtk_window_set_child(*Widget, ?*Widget) void;
extern fn gtk_window_get_child(*Widget) ?*Widget;
extern fn gtk_window_present(*Widget) void;
extern fn gtk_window_destroy(*Widget) void;
extern fn gtk_window_get_focus(*Widget) ?*Widget;
extern fn gtk_box_new(c_int, c_int) *Widget;
extern fn gtk_box_append(*Widget, *Widget) void;
extern fn gtk_drawing_area_new() *Widget;
extern fn gtk_editable_set_text(*Widget, [*:0]const u8) void;
extern fn gtk_toggle_button_set_active(*Widget, c_int) void;
extern fn gtk_toggle_button_set_group(*Widget, ?*Widget) void;
extern fn gtk_widget_activate(*Widget) c_int;
extern fn gtk_widget_get_parent(*Widget) ?*Widget;
extern fn gtk_widget_get_visible(*Widget) c_int;
extern fn gtk_widget_set_visible(*Widget, c_int) void;
extern fn gtk_widget_get_prev_sibling(*Widget) ?*Widget;
extern fn gtk_widget_get_ancestor(*Widget, usize) ?*Widget;
extern fn gtk_viewport_get_type() usize;
extern fn gtk_scrollable_get_vadjustment(*Widget) *anyopaque;
extern fn gtk_adjustment_get_value(*anyopaque) f64;
extern fn gtk_widget_grab_focus(*Widget) c_int;
extern fn gtk_widget_has_css_class(*Widget, [*:0]const u8) c_int;
extern fn gtk_widget_get_width(*Widget) c_int;
extern fn gtk_widget_measure(*Widget, c_int, c_int, ?*c_int, ?*c_int, ?*c_int, ?*c_int) void;
extern fn gtk_orientable_get_orientation(*Widget) c_int;
extern fn gtk_popover_popdown(*Widget) void;
extern fn gtk_overlay_get_measure_overlay(*Widget, *Widget) c_int;
extern fn gtk_paned_get_start_child(*Widget) ?*Widget;
extern fn gtk_paned_get_end_child(*Widget) ?*Widget;
extern fn gtk_header_bar_get_title_widget(*Widget) ?*Widget;
extern fn gtk_switch_set_active(*Widget, c_int) void;
extern fn gtk_drop_down_set_selected(*Widget, c_uint) void;
extern fn gtk_drop_down_get_selected(*Widget) c_uint;
extern fn gtk_editable_get_text(*Widget) [*:0]const u8;
extern fn gtk_spin_button_set_value(*Widget, f64) void;
extern fn gtk_editable_get_width_chars(*Widget) c_int;
extern fn gtk_label_get_xalign(*Widget) f32;
extern fn gtk_spin_button_get_value(*Widget) f64;
extern fn gtk_progress_bar_get_fraction(*Widget) f64;
extern fn gtk_paned_set_position(*Widget, c_int) void;
extern fn gtk_paned_get_position(*Widget) c_int;
extern fn gtk_editable_get_delegate(*Widget) *Widget;
extern fn gtk_editable_insert_text(*Widget, [*:0]const u8, c_int, *c_int) void;
extern fn gtk_list_box_select_row(*Widget, ?*Widget) void;
extern fn gtk_list_box_get_selected_row(*Widget) ?*Widget;
extern fn gtk_list_box_get_row_at_index(*Widget, c_int) ?*Widget;
extern fn gtk_window_close(*Widget) void;
extern fn gtk_window_get_transient_for(*Widget) ?*Widget;
extern fn gtk_window_get_title(*Widget) ?[*:0]const u8;
extern fn gtk_widget_get_root(*Widget) ?*Widget;
extern fn gtk_widget_get_focusable(*Widget) c_int;
extern fn gtk_widget_get_can_target(*Widget) c_int;
extern fn gtk_widget_get_cursor(*Widget) ?*anyopaque;
extern fn gtk_center_box_get_center_widget(*Widget) *Widget;
extern fn gtk_popover_get_has_arrow(*Widget) c_int;
extern fn gtk_popover_get_pointing_to(*Widget, *[4]c_int) c_int;
extern fn g_signal_emit_by_name(*Widget, [*:0]const u8, ...) void;
extern fn g_find_program_in_path([*:0]const u8) ?[*:0]u8;
extern fn g_spawn_command_line_async([*:0]const u8, ?*?*anyopaque) c_int;
extern fn g_free(?*anyopaque) void;
extern fn g_file_set_contents([*:0]const u8, [*:0]const u8, isize, ?*?*anyopaque) c_int;
extern fn g_file_test([*:0]const u8, c_int) c_int;
extern fn g_signal_connect_data(*Widget, [*:0]const u8, *const fn (*Widget, ?*anyopaque) callconv(.c) void, ?*anyopaque, ?*anyopaque, c_int) c_ulong;
extern fn g_signal_handler_disconnect(*Widget, c_ulong) void;
extern fn gtk_widget_observe_controllers(*Widget) *anyopaque;
extern fn g_list_model_get_n_items(*anyopaque) c_uint;
extern fn g_object_unref(*anyopaque) void;
extern fn g_getenv([*:0]const u8) ?[*:0]const u8;
extern fn gtk_widget_compute_bounds(*Widget, *Widget, *[4]f32) c_int;
extern fn gtk_window_get_titlebar(*Widget) ?*Widget;
extern fn gtk_window_set_titlebar(*Widget, ?*Widget) void;
extern fn gtk_window_get_default_size(*Widget, *c_int, *c_int) void;

const Act = enum { none, destroy_self, remove_self, destroy_other, disable_other };

/// A document in a host, logging what it hears: one letter each, capitals for
/// the first field and small letters for the second.
const Stage = struct {
    doc: Document,
    host: *Host = undefined,
    root: Node = undefined,
    first: Node = undefined,
    second: Node = undefined,
    log: [64]u8 = undefined,
    len: usize = 0,
    on_blur: Act = .none,
    on_focus: Act = .none,

    fn input(context: ?*anyopaque, _: u32, event: *const ui.sdk.Input) callconv(.c) c_int {
        const self: *Stage = @ptrCast(@alignCast(context.?));
        const answer = self.doc.answer(event);
        if (answer == .stop) std.log.err("{?t}", .{self.doc.failure});
        return @backingInt(answer);
    }

    fn open(self: *Stage, embedded: bool) !void {
        try self.begin(embedded);
        if (!embedded) try self.show();
    }

    fn begin(self: *Stage, embedded: bool) !void {
        self.* = .{ .doc = .init(std.testing.allocator) };
        self.host = (if (embedded)
            zv_gtk_new_embedded(ui.sdk.version, input, self)
        else
            desktop.zv_gtk_new(ui.sdk.version, input, self, "Host test", 400, 300)) orelse return error.NoGtkDisplay;
        try self.doc.bind(.{ .context = self.host, .apply = desktop.zv_gtk_apply });
        self.root = try self.doc.createElement(.column);
        self.first = try self.add(self.root, .field);
        self.second = try self.add(self.root, .field);
        for ([_]Node{ self.first, self.second }) |field| {
            for ([_]ui.events.Kind{ .focus, .blur, .edit, .keydown }) |kind| _ = try self.doc.addEventListener(field, kind, heard, self, null);
        }
        try self.doc.mount(self.root);
        try self.doc.commit();
    }

    fn show(self: *Stage) !void {
        desktop.zv_gtk_present(self.host);
        try settle(self.widget(self.first));
        // GTK puts the keyboard somewhere of its own choosing.
        _ = gtk_widget_grab_focus(self.widget(self.second));
        _ = self.take();
    }

    fn close(self: *Stage) void {
        desktop.zv_gtk_free(self.host);
        self.doc.deinit();
    }

    fn add(self: *Stage, parent: Node, element: ui.Element) !Node {
        const node = try self.doc.createElement(element);
        try self.doc.insert(parent, node, null);
        return node;
    }

    fn words(self: *Stage, parent: Node, text: []const u8) !Node {
        const node = try self.doc.createText(text);
        try self.doc.insert(parent, node, null);
        return node;
    }

    fn widget(self: *Stage, node: Node) *Widget {
        return gtk.zv_gtk_widget(self.host, node.nativeRef()).?;
    }

    fn note(self: *Stage, letter: u8) void {
        self.log[self.len] = letter;
        self.len += 1;
    }

    fn take(self: *Stage) []const u8 {
        turn();
        defer self.len = 0;
        return self.log[0..self.len];
    }

    fn heard(context: ?*anyopaque, doc: *Document, event: ui.Event) !void {
        const self: *Stage = @ptrCast(@alignCast(context.?));
        const is_first = event.target == self.first;
        const letter: u8 = switch (event.data) {
            .focus => 'f',
            .blur => 'b',
            .edit => 'e',
            .keydown => 'k',
            else => '?',
        };
        self.note(if (is_first) std.ascii.toUpper(letter) else letter);
        if (!is_first) return;
        const other = self.second;
        switch (if (event.data == .blur) self.on_blur else if (event.data == .focus) self.on_focus else .none) {
            .none => {},
            .destroy_self => try doc.destroyTree(event.target),
            .remove_self => try doc.remove(event.target),
            .destroy_other => try doc.destroyTree(other),
            .disable_other => try doc.setAttribute(other, .disabled, true),
        }
    }

    fn count(context: ?*anyopaque, _: *Document, event: ui.Event) !void {
        const self: *Stage = @ptrCast(@alignCast(context.?));
        self.note(switch (event.data) {
            .click => 'c',
            .toggle => |on| if (on) '1' else '0',
            else => '?',
        });
    }
};

fn turn() void {
    for (0..20) |_| gtk.zv_gtk_tick();
}

fn settle(widget: *Widget) !void {
    for (0..1000) |_| {
        gtk.zv_gtk_tick();
        if (gtk.zv_gtk_mapped(widget)) return turn();
    }
    return error.Unmapped;
}

test "Focus: a handler may destroy, detach or disable either side of the move" {
    for ([_]Act{ .destroy_self, .remove_self, .destroy_other, .disable_other }) |act| {
        var stage: Stage = undefined;
        try stage.open(false);
        defer stage.close();
        try stage.doc.perform(stage.first, .focus);
        try stage.doc.commit();
        try strings("bF", stage.take());
        stage.on_blur = act;
        _ = gtk_widget_grab_focus(stage.widget(stage.second));
        const heard = stage.take();
        try expect(std.mem.startsWith(u8, heard, "B"));
    }
    for ([_]Act{ .destroy_self, .remove_self, .destroy_other }) |act| {
        var stage: Stage = undefined;
        try stage.open(false);
        defer stage.close();
        stage.on_focus = act;
        _ = gtk_widget_grab_focus(stage.widget(stage.first));
        try expect(std.mem.indexOfScalar(u8, stage.take(), 'F') != null);
    }
}

test "Focus: disabling the focused field blurs it once, and it can be focused again" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    for ([_]Node{ stage.first, stage.root }) |disabled| {
        _ = gtk_widget_grab_focus(stage.widget(stage.second));
        _ = stage.take();
        try stage.doc.perform(stage.first, .focus);
        try stage.doc.commit();
        try strings("bF", stage.take());
        try stage.doc.setAttribute(disabled, .disabled, true);
        try stage.doc.commit();
        try strings("B", std.mem.trimEnd(u8, stage.take(), "f"));
        try stage.doc.setAttribute(disabled, .disabled, false);
        try stage.doc.commit();
        _ = stage.take();
    }
}

test "Focus: it is heard before the first edit, never from inside a batch, and not after the host has gone" {
    var stage: Stage = undefined;
    try stage.open(false);
    _ = gtk_widget_grab_focus(stage.widget(stage.first));
    try equal(0, stage.len);
    gtk_editable_set_text(stage.widget(stage.first), "typed");
    try strings("bFE", stage.take());
    // Left waiting when everything is taken down.
    _ = gtk_widget_grab_focus(stage.widget(stage.second));
    stage.close();
    turn();
    try equal(0, stage.len);
}

test "Echo: writing one radio button is not heard as the user clearing another" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const a = try stage.add(stage.root, .toggle);
    const b = try stage.add(stage.root, .toggle);
    for ([_]Node{ a, b }) |node| _ = try stage.doc.addEventListener(node, .toggle, Stage.count, &stage, null);
    try stage.doc.setAttribute(a, .checked, true);
    try stage.doc.commit();
    gtk_toggle_button_set_group(stage.widget(b), stage.widget(a));
    try stage.doc.setAttribute(b, .checked, true);
    try stage.doc.commit();
    try expect(!gtk.zv_gtk_checked(stage.widget(a)));
    try strings("", stage.take());
    gtk_toggle_button_set_active(stage.widget(a), 1);
    try strings("01", stage.take());
    try equal(@as(?bool, true), try stage.doc.getAttribute(a, .checked));
    try equal(@as(?bool, false), try stage.doc.getAttribute(b, .checked));
}

test "Echo: a refused edit is put back on screen" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const refuse = struct {
        fn edit(_: ?*anyopaque, doc: *Document, event: ui.Event) !void {
            try doc.setAttribute(event.target, .value, "old");
        }
    };
    try stage.doc.setAttribute(stage.first, .value, "old");
    _ = try stage.doc.addEventListener(stage.first, .edit, refuse.edit, null, null);
    try stage.doc.commit();
    gtk_editable_set_text(stage.widget(stage.first), "new");
    try strings("old", std.mem.span(gtk.zv_gtk_text(stage.widget(stage.first))));
    try expect(std.mem.indexOfScalar(u8, stage.take(), 'E') != null);
}

test "Embedding: two documents in windows of the caller's both answer, and come out cleanly" {
    var stages: [2]Stage = undefined;
    var windows: [2]*Widget = undefined;
    var boxes: [2]*Widget = undefined;
    var buttons: [2]Node = undefined;
    for (&stages, &windows, &boxes, &buttons) |*stage, *window, *box, *button| {
        try stage.open(true);
        window.* = gtk_window_new();
        box.* = gtk_box_new(1, 0);
        gtk_window_set_child(window.*, box.*);
        gtk_box_append(box.*, zv_gtk_root(stage.host).?);
        button.* = try stage.add(stage.root, .button);
        _ = try stage.doc.addEventListener(button.*, .click, Stage.count, stage, null);
        try stage.doc.commit();
        gtk_window_present(window.*);
        try settle(stage.widget(button.*));
    }
    for (&stages, buttons) |*stage, button| {
        _ = stage.take();
        _ = gtk_widget_activate(stage.widget(button));
        for (0..60) |_| turn();
        try strings("c", stage.take());
        _ = gtk_widget_grab_focus(stage.widget(stage.second));
        _ = gtk_widget_grab_focus(stage.widget(stage.first));
        try expect(std.mem.endsWith(u8, stage.take(), "F"));
    }
    // Once while its container stands, and once after its window has gone.
    stages[0].close();
    try equal(@as(?*Widget, null), gtk.zv_gtk_first(boxes[0]));
    gtk_window_destroy(windows[0]);
    gtk_window_destroy(windows[1]);
    turn();
    stages[1].close();
}

test "Elements: label, separator, style names, sizes and a toggle" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const row = try stage.add(stage.root, .row);
    const label = try stage.add(row, .label);
    const count = try stage.words(label, "3");
    _ = try stage.words(label, " left");
    const line = try stage.add(row, .separator);
    const flat = try stage.add(stage.root, .separator);
    _ = try stage.add(row, .spinner);
    const icon = try stage.add(row, .icon);
    try doc.setAttribute(icon, .name, "open-menu-symbolic");
    const button = try stage.add(row, .button);
    const caption = try stage.words(button, "Save");
    const outside = try stage.words(row, "beside it");
    try doc.setAttribute(button, .class, " primary  text-button wide");
    try doc.setAttribute(button, .tooltip, "Keep it");
    try doc.setAttribute(button, .a11y_label, "Save the place");
    try doc.setAttribute(label, .grow, true);
    try doc.setAttribute(label, .wrap, .word_char);
    try doc.setAttribute(label, .selectable, true);
    try doc.setAttribute(label, .focusable, false);
    try doc.setAttribute(label, .justify, .end);
    try doc.setAttribute(label, .@"align", .center);
    try doc.setAttribute(button, .min_width, 90);
    // A caption that is an element stands in the middle as well, until told where to.
    const named = try stage.add(row, .button);
    const name = try stage.add(named, .label);
    try doc.commit();
    try equal(0.5, gtk_label_get_xalign(stage.widget(name)));
    try doc.setAttribute(name, .justify, .fill);
    try doc.commit();
    try equal(0, gtk_label_get_xalign(stage.widget(name)));
    try doc.removeAttribute(name, .justify);
    try doc.commit();
    try equal(0.5, gtk_label_get_xalign(stage.widget(name)));
    try doc.insert(row, name, null);
    try doc.commit();
    try equal(0, gtk_label_get_xalign(stage.widget(name)));
    const shown = stage.widget(label);
    try settle(shown);
    try strings("3 left", std.mem.span(gtk.zv_gtk_text(shown)));
    // The document's text nodes make no widgets of their own there.
    try equal(@as(?*Widget, null), gtk.zv_gtk_widget(stage.host, count.nativeRef()));
    try equal(@as(?*Widget, stage.widget(line)), gtk.zv_gtk_next(shown));
    try doc.setText(count, "2");
    try doc.setText(caption, "Saved");
    try doc.setAttribute(button, .class, "wide");
    try doc.commit();
    try strings("2 left", std.mem.span(gtk.zv_gtk_text(shown)));
    try equal(1, gtk_orientable_get_orientation(stage.widget(line)));
    try equal(0, gtk_orientable_get_orientation(stage.widget(flat)));
    try equal(0.5, gtk_label_get_xalign(stage.widget(caption)));
    try equal(0, gtk_label_get_xalign(stage.widget(outside)));
    const face = stage.widget(button);
    var least: c_int = 0;
    gtk_widget_measure(face, 0, -1, &least, null, null, null);
    try equal(90, least);
    try expect(gtk_widget_has_css_class(face, "wide") != 0);
    try expect(gtk_widget_has_css_class(face, "primary") == 0);
    // GTK's own name for it, though the document once asked for the same.
    try expect(gtk_widget_has_css_class(face, "text-button") != 0);
    try doc.setAttribute(row, .hidden, true);
    try doc.commit();
    try expect(gtk_widget_get_visible(stage.widget(row)) == 0);
}

test "Elements: overlay, split and header keep the document's order through changes" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const overlay = try stage.add(stage.root, .overlay);
    const base = try stage.add(overlay, .column);
    const card = try stage.add(overlay, .field);
    const split = try stage.add(stage.root, .split);
    const right = try stage.add(split, .column);
    const header = try stage.add(stage.root, .header);
    var parts: [4]Node = undefined;
    for (&parts, [_]ui.Align{ .start, .center, .end, .end }) |*part, side| {
        part.* = try stage.add(header, .button);
        try doc.setAttribute(part.*, .justify, side);
    }
    try doc.commit();
    try settle(stage.widget(card));
    const over = stage.widget(overlay);
    try expect(gtk_overlay_get_measure_overlay(over, stage.widget(base)) != 0);
    try expect(gtk_overlay_get_measure_overlay(over, stage.widget(card)) == 0);

    // The field holds the keyboard while what stands before it changes.
    try doc.perform(card, .focus);
    try doc.commit();
    const under = try doc.createElement(.column);
    try doc.insert(overlay, under, base);
    try doc.commit();
    try equal(@as(?*Widget, stage.widget(under)), gtk.zv_gtk_first(over));
    try expect(gtk_overlay_get_measure_overlay(over, stage.widget(under)) != 0);
    try expect(gtk_overlay_get_measure_overlay(over, stage.widget(base)) == 0);
    try doc.destroyTree(under);
    try doc.insert(overlay, card, base);
    try doc.commit();
    try equal(@as(?*Widget, stage.widget(card)), gtk.zv_gtk_first(over));
    try expect(gtk.zv_gtk_focused(stage.host, stage.widget(card)));

    const paned = stage.widget(split);
    try equal(@as(?*Widget, stage.widget(right)), gtk_paned_get_start_child(paned));
    const left = try doc.createElement(.column);
    try doc.insert(split, left, right);
    try doc.commit();
    try equal(@as(?*Widget, stage.widget(left)), gtk_paned_get_start_child(paned));
    try equal(@as(?*Widget, stage.widget(right)), gtk_paned_get_end_child(paned));
    try doc.insert(split, right, left);
    try doc.commit();
    try equal(@as(?*Widget, stage.widget(right)), gtk_paned_get_start_child(paned));
    try equal(@as(?*Widget, stage.widget(left)), gtk_paned_get_end_child(paned));

    const bar = stage.widget(header);
    const title = gtk_header_bar_get_title_widget(bar).?;
    try equal(@as(?*Widget, stage.widget(parts[1])), gtk.zv_gtk_first(title));
    const end = gtk_widget_get_parent(stage.widget(parts[2])).?;
    try equal(@as(?*Widget, stage.widget(parts[2])), gtk.zv_gtk_first(end));
    try equal(@as(?*Widget, stage.widget(parts[3])), gtk.zv_gtk_next(stage.widget(parts[2])));
    try doc.setAttribute(parts[1], .justify, .end);
    try doc.insert(header, parts[3], parts[0]);
    try doc.commit();
    try equal(@as(?*Widget, null), gtk_header_bar_get_title_widget(bar));
    try equal(@as(?*Widget, stage.widget(parts[3])), gtk.zv_gtk_first(end));
    try equal(@as(?*Widget, stage.widget(parts[1])), gtk.zv_gtk_next(stage.widget(parts[3])));
    try equal(@as(?*Widget, stage.widget(parts[2])), gtk.zv_gtk_next(stage.widget(parts[1])));
}

/// What a popover reported, among whatever the focus did meanwhile.
fn toggles(heard: []const u8) []const u8 {
    const from = std.mem.indexOfAny(u8, heard, "01") orelse return "";
    return heard[from .. std.mem.lastIndexOfAny(u8, heard, "01").? + 1];
}

test "Elements: a popover opens with its button and tells the document when the user closes it" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    // Asked to open before there is anything on screen to hang from.
    const button = try doc.createElement(.button);
    const popover = try stage.add(button, .popover);
    try doc.setAttribute(popover, .open, true);
    _ = try stage.words(popover, "Inside");
    _ = try stage.words(button, "More");
    _ = try doc.addEventListener(popover, .toggle, Stage.count, &stage, null);
    try doc.insert(stage.root, button, null);
    try doc.commit();
    const shown = stage.widget(popover);
    try settle(shown);
    gtk_popover_popdown(shown);
    try strings("0", toggles(stage.take()));
    try equal(@as(?bool, false), try doc.getAttribute(popover, .open));
    try doc.setAttribute(popover, .open, true);
    try doc.commit();
    try settle(shown);
    try doc.setAttribute(popover, .open, false);
    try doc.commit();
    try strings("", toggles(stage.take()));
    try expect(!gtk.zv_gtk_mapped(shown));
    try doc.setAttribute(popover, .open, true);
    try doc.commit();
    try settle(shown);
    try doc.destroyTree(button);
    try doc.commit();
    try strings("", toggles(stage.take()));
}

/// A button with a popover on it, and a field in that.
const Menu = struct {
    button: Node,
    popover: Node,
    field: Node,

    fn add(stage: *Stage, parent: Node, is_open: bool) !Menu {
        const button = try stage.add(parent, .button);
        const popover = try stage.add(button, .popover);
        const field = try stage.add(popover, .field);
        _ = try stage.words(button, "Menu");
        try stage.doc.setAttribute(popover, .open, is_open);
        return .{ .button = button, .popover = popover, .field = field };
    }
};

test "Popover: one that is open from the start opens with its window, inside another too" {
    var stage: Stage = undefined;
    try stage.begin(false);
    defer stage.close();
    const doc = &stage.doc;
    const outer = try Menu.add(&stage, stage.root, false);
    const body = try doc.createElement(.column);
    try doc.destroyTree(outer.field);
    try doc.insert(outer.popover, body, null);
    const inner = try Menu.add(&stage, body, true);
    const plain = try Menu.add(&stage, stage.root, true);
    _ = try doc.addEventListener(plain.popover, .toggle, Stage.count, &stage, null);
    try doc.commit();
    desktop.zv_gtk_present(stage.host);
    try settle(stage.widget(plain.popover));
    try strings("", toggles(stage.take()));
    try doc.setAttribute(plain.popover, .open, false);
    try doc.setAttribute(outer.popover, .open, true);
    try doc.commit();
    try settle(stage.widget(inner.popover));
}

test "Popover: it opens again with a window that was hidden, and at once in one already drawn" {
    var stage: Stage = undefined;
    try stage.begin(true);
    defer stage.close();
    const window = gtk_window_new();
    defer gtk_window_destroy(window);
    gtk_window_set_child(window, zv_gtk_root(stage.host));
    const menu = try Menu.add(&stage, stage.root, false);
    try stage.doc.commit();
    gtk_window_present(window);
    try settle(stage.widget(menu.button));
    const shown = stage.widget(menu.popover);
    try stage.doc.setAttribute(menu.popover, .open, true);
    try stage.doc.perform(menu.field, .focus);
    try stage.doc.commit();
    try expect(gtk.zv_gtk_mapped(shown));
    try expect(gtk.zv_gtk_focused(stage.host, stage.widget(menu.field)));
    try stage.doc.setAttribute(menu.popover, .open, false);
    try stage.doc.commit();
    turn();
    gtk_widget_set_visible(window, 0);
    turn();
    // Asked for while there is no window to show it in.
    try stage.doc.setAttribute(menu.popover, .open, true);
    try stage.doc.commit();
    turn();
    try expect(!gtk.zv_gtk_mapped(shown));
    gtk_window_present(window);
    try settle(shown);
}

test "Popover: waiting to open ends with the popover, its anchor, its wish to open or the host" {
    for (0..5) |way| {
        // At each point on the way to being open.
        for (0..8) |ticks| {
            var stage: Stage = undefined;
            try stage.begin(false);
            const menu = try Menu.add(&stage, stage.root, true);
            try stage.doc.commit();
            desktop.zv_gtk_present(stage.host);
            for (0..ticks) |_| gtk.zv_gtk_tick();
            switch (way) {
                0 => try stage.doc.destroyTree(menu.popover),
                1 => try stage.doc.destroyTree(menu.button),
                2 => try stage.doc.remove(menu.button),
                3 => try stage.doc.setAttribute(menu.popover, .open, false),
                else => {},
            }
            try stage.doc.commit();
            if (way != 4) turn();
            if (way == 3) try expect(!gtk.zv_gtk_mapped(stage.widget(menu.popover)));
            stage.close();
            turn();
        }
    }
}

test "Popover: the host comes down with popovers still in place, wherever they are" {
    for ([_]bool{ false, true }) |is_open| {
        for ([_]bool{ false, true }) |shown| {
            var stage: Stage = undefined;
            try stage.begin(false);
            const outer = try Menu.add(&stage, stage.root, is_open);
            const body = try stage.doc.createElement(.column);
            try stage.doc.destroyTree(outer.field);
            try stage.doc.insert(outer.popover, body, null);
            const inner = try Menu.add(&stage, body, is_open);
            // One whose tree is in no window.
            const loose = try Menu.add(&stage, stage.root, is_open);
            try stage.doc.commit();
            try stage.doc.remove(loose.button);
            try stage.doc.commit();
            if (shown) {
                desktop.zv_gtk_present(stage.host);
                try settle(stage.widget(if (is_open) inner.popover else outer.button));
            }
            stage.close();
            turn();
        }
    }
    // An embedder's window that goes first, with the popover open in it.
    var stage: Stage = undefined;
    try stage.begin(true);
    const window = gtk_window_new();
    gtk_window_set_child(window, zv_gtk_root(stage.host));
    const menu = try Menu.add(&stage, stage.root, true);
    try stage.doc.commit();
    gtk_window_present(window);
    try settle(stage.widget(menu.popover));
    gtk_window_destroy(window);
    turn();
    stage.close();
}

/// Destroys what its context names when the popover says it has closed.
const Closer = struct {
    stage: *Stage,
    doomed: Node,

    fn closed(context: ?*anyopaque, doc: *Document, event: ui.Event) !void {
        const self: *Closer = @ptrCast(@alignCast(context.?));
        self.stage.note(if (event.data.toggle) '1' else '0');
        try doc.destroyTree(self.doomed);
    }
};

test "Popover: closing is heard after GTK is done, so the handler may destroy it or what it hangs from" {
    for (0..3) |which| {
        var stage: Stage = undefined;
        try stage.open(false);
        defer stage.close();
        const row = try stage.add(stage.root, .row);
        const menu = try Menu.add(&stage, row, true);
        var closer: Closer = .{ .stage = &stage, .doomed = ([_]Node{ menu.popover, menu.button, row })[which] };
        _ = try stage.doc.addEventListener(menu.popover, .toggle, Closer.closed, &closer, null);
        try stage.doc.commit();
        const shown = stage.widget(menu.popover);
        try settle(shown);
        _ = stage.take();
        gtk_popover_popdown(shown);
        try strings("", toggles(stage.log[0..stage.len]));
        try strings("0", toggles(stage.take()));
        try equal(@as(?*Widget, null), gtk.zv_gtk_widget(stage.host, menu.popover.nativeRef()));
    }
}

test "Popover: a close still waiting to be heard gives way to what the document does next" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const menu = try Menu.add(&stage, stage.root, true);
    _ = try stage.doc.addEventListener(menu.popover, .toggle, Stage.count, &stage, null);
    try stage.doc.commit();
    const shown = stage.widget(menu.popover);
    try settle(shown);
    _ = stage.take();
    gtk_popover_popdown(shown);
    try stage.doc.setAttribute(menu.popover, .open, false);
    try stage.doc.setAttribute(menu.popover, .open, true);
    try stage.doc.commit();
    try strings("", toggles(stage.take()));
    try expect(gtk.zv_gtk_mapped(shown));
    try equal(@as(?bool, true), try stage.doc.getAttribute(menu.popover, .open));
    // And nothing is heard from one that has been destroyed meanwhile.
    gtk_popover_popdown(shown);
    try stage.doc.destroyTree(menu.popover);
    try stage.doc.commit();
    try strings("", toggles(stage.take()));
}

const Guest = struct {
    targets: [3]ui.sdk.Ref = undefined,
    made: usize = 0,
    gone: usize = 0,
    kind: [16]u8 = undefined,
    kind_len: usize = 0,

    fn create(context: ?*anyopaque, target: ui.sdk.Ref, kind: [*:0]const u8, guest: *?*anyopaque) callconv(.c) ?*Widget {
        const self: *Guest = @ptrCast(@alignCast(context.?));
        const name = std.mem.span(kind);
        @memcpy(self.kind[0..name.len], name);
        self.kind_len = name.len;
        self.targets[self.made] = target;
        self.made += 1;
        guest.* = &self.made;
        return gtk_drawing_area_new();
    }

    fn destroy(context: ?*anyopaque, guest: ?*anyopaque) callconv(.c) void {
        const self: *Guest = @ptrCast(@alignCast(context.?));
        expect(guest == @as(?*anyopaque, &self.made)) catch @panic("another guest's data");
        self.gone += 1;
    }
};

test "Elements: a surface shows a registered guest, takes the keyboard and gives the guest back" {
    var stage: Stage = undefined;
    try stage.open(false);
    var guest: Guest = .{};
    zv_gtk_register_surface(stage.host, "chart", .{ .create = Guest.create, .destroy = Guest.destroy, .context = &guest });
    const surface = try stage.add(stage.root, .surface);
    try stage.doc.setAttribute(surface, .focusable, true);
    try stage.doc.setAttribute(surface, .grow, true);
    try stage.doc.setAttribute(surface, .surface_kind, "chart");
    try stage.doc.setAttribute(surface, .a11y_label, "Chart");
    try stage.doc.perform(surface, .focus);
    try stage.doc.perform(surface, .invalidate);
    try stage.doc.commit();
    const canvas = gtk.zv_gtk_first(stage.widget(surface)).?;
    try settle(canvas);
    try strings("chart", guest.kind[0..guest.kind_len]);
    try expect(gtk_widget_get_width(canvas) > 300);
    try expect(gtk.zv_gtk_focused(stage.host, canvas));
    try stage.doc.removeAttribute(surface, .surface_kind);
    try stage.doc.commit();
    try equal(1, guest.gone);
    try stage.doc.setAttribute(surface, .surface_kind, "chart");
    try stage.doc.commit();
    stage.close();
    try equal(2, guest.made);
    try equal(2, guest.gone);
}

test "Elements: surfaces of one kind are each told which element they are for" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    var guest: Guest = .{};
    zv_gtk_register_surface(stage.host, "chart", .{ .create = Guest.create, .destroy = null, .context = &guest });
    var surfaces: [3]Node = undefined;
    for (&surfaces) |*surface| surface.* = try stage.add(stage.root, .surface);
    // Not in the order they were made.
    for ([_]usize{ 2, 0, 1 }) |i| try stage.doc.setAttribute(surfaces[i], .surface_kind, "chart");
    try stage.doc.commit();
    try equal(3, guest.made);
    for (guest.targets, [_]usize{ 2, 0, 1 }) |target, i| try equal(surfaces[i].nativeRef(), target);
}

test "Commands: focus keeps the caret, select_all selects, and a row scrolls into view" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    try doc.setAttribute(stage.first, .value, "hello");
    try doc.perform(stage.first, .focus);
    try doc.commit();
    var start: c_int = -1;
    var end: c_int = -1;
    const field = stage.widget(stage.first);
    try expect(gtk.zv_gtk_focused(stage.host, field));
    try expect(!gtk.zv_gtk_selection(field, &start, &end));
    try doc.perform(stage.first, .select_all);
    try doc.commit();
    try expect(gtk.zv_gtk_selection(field, &start, &end));
    try expect(start == 0 and end == 5);

    const scroll = try stage.add(stage.root, .scroll);
    try doc.setAttribute(scroll, .grow, true);
    const list = try stage.add(scroll, .column);
    var last: Node = undefined;
    for (0..60) |_| last = try stage.add(list, .checkbox);
    try doc.perform(last, .scroll_into_view);
    try doc.commit();
    const viewport = gtk_widget_get_ancestor(stage.widget(last), gtk_viewport_get_type()).?;
    for (0..1000) |_| {
        gtk.zv_gtk_tick();
        if (gtk_adjustment_get_value(gtk_scrollable_get_vadjustment(viewport)) > 100) return;
    }
    return error.DidNotScroll;
}

/// Writes down each event as a word and the slot-free facts that came with it.
const Diary = struct {
    text: [512]u8 = undefined,
    len: usize = 0,
    prevent: bool = false,

    fn call(context: ?*anyopaque, _: *Document, event: ui.Event) !void {
        const self: *Diary = @ptrCast(@alignCast(context.?));
        const rest = self.text[self.len..];
        const line = try switch (event.data) {
            .change => |change| switch (change) {
                .index => |n| std.fmt.bufPrint(rest, "change {d};", .{n}),
                .amount => |n| std.fmt.bufPrint(rest, "change {d};", .{n}),
                .selected => |on| std.fmt.bufPrint(rest, "selected {};", .{on}),
            },
            .keydown => |key| if (key.key == .character)
                std.fmt.bufPrint(rest, "key {u}{s};", .{ key.character, if (key.modifiers.ctrl) " ctrl" else "" })
            else
                std.fmt.bufPrint(rest, "key {t};", .{key.key}),
            .toggle => |on| std.fmt.bufPrint(rest, "toggle {};", .{on}),
            .drop => |drop| std.fmt.bufPrint(rest, "drop {s};", .{drop.payload}),
            else => std.fmt.bufPrint(rest, "{t};", .{event.data}),
        };
        self.len += line.len;
        if (self.prevent) event.preventDefault();
    }

    fn listen(self: *Diary, stage: *Stage, node: Node, kinds: []const ui.events.Kind) !void {
        for (kinds) |kind| _ = try stage.doc.addEventListener(node, kind, call, self, null);
    }

    fn take(self: *Diary) []const u8 {
        turn();
        defer self.len = 0;
        return self.text[0..self.len];
    }
};

test "Choices: switch, select, number and split tell of the user's change and not of the document's" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const toggle = try stage.add(stage.root, .@"switch");
    const select = try stage.add(stage.root, .select);
    const number = try stage.add(stage.root, .number);
    const split = try stage.add(stage.root, .split);
    const progress = try stage.add(stage.root, .progress);
    for (0..2) |_| _ = try stage.add(split, .column);
    var diary: Diary = .{};
    try diary.listen(&stage, stage.root, &.{ .change, .toggle });
    try doc.setAttribute(toggle, .checked, true);
    // The choice before the choices, and the amount before its range.
    try doc.setAttribute(select, .selected_index, 2);
    try doc.setAttribute(select, .choices, "One\nTwo\nThree");
    try doc.setAttribute(number, .amount, -7.25);
    try doc.setAttribute(number, .step, 0.25);
    try doc.setAttribute(number, .max, -1);
    try doc.setAttribute(number, .min, -100);
    try doc.setAttribute(progress, .fraction, 0.375);
    try doc.commit();
    try settle(stage.widget(number));
    // Finding a first place for a divider no one has set is not a change.
    try strings("", diary.take());
    try equal(2, gtk_drop_down_get_selected(stage.widget(select)));
    try equal(-7.25, gtk_spin_button_get_value(stage.widget(number)));
    try equal("-100.00".len, @as(usize, @intCast(gtk_editable_get_width_chars(stage.widget(number)))));
    try equal(0.375, gtk_progress_bar_get_fraction(stage.widget(progress)));

    gtk_switch_set_active(stage.widget(toggle), 0);
    try strings("toggle false;", diary.take());
    gtk_drop_down_set_selected(stage.widget(select), 1);
    try strings("change 1;", diary.take());
    gtk_spin_button_set_value(stage.widget(number), -7.5);
    try strings("change -7.5;", diary.take());
    try equal(@as(?f64, -7.5), try doc.getAttribute(number, .amount));
    // Only where a drag ends up is worth telling.
    gtk_paned_set_position(stage.widget(split), 40);
    gtk_paned_set_position(stage.widget(split), 60);
    try strings("change 60;", diary.take());
    try equal(@as(?u32, 60), try doc.getAttribute(split, .position));
    // The document has the last word over a change not yet heard.
    gtk_drop_down_set_selected(stage.widget(select), 0);
    try doc.setAttribute(select, .selected_index, 2);
    try doc.setAttribute(split, .position, 80);
    try doc.commit();
    try strings("", diary.take());
    try equal(2, gtk_drop_down_get_selected(stage.widget(select)));
    try equal(80, gtk_paned_get_position(stage.widget(split)));
}

test "Choices: a pick still to be heard outlives new choices, unless its place is gone" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const select = try stage.add(stage.root, .select);
    var diary: Diary = .{};
    try diary.listen(&stage, select, &.{.change});
    try doc.setAttribute(select, .choices, "One\nTwo\nThree");
    try doc.setAttribute(select, .selected_index, 0);
    try doc.commit();
    const shown = stage.widget(select);
    try settle(shown);

    gtk_drop_down_set_selected(shown, 1);
    gtk_drop_down_set_selected(shown, 2);
    try doc.setAttribute(select, .choices, "Uno\nDos\nTres");
    try doc.commit();
    try strings("change 2;", diary.take());
    try equal(2, gtk_drop_down_get_selected(shown));
    try equal(@as(?u32, 2), try doc.getAttribute(select, .selected_index));
    // Both go back to what the document last knew of.
    gtk_drop_down_set_selected(shown, 1);
    try strings("change 1;", diary.take());
    gtk_drop_down_set_selected(shown, 0);
    gtk_drop_down_set_selected(shown, 2);
    try doc.setAttribute(select, .choices, "A\nB");
    try doc.commit();
    try strings("", diary.take());
    try equal(1, gtk_drop_down_get_selected(shown));
    try equal(@as(?u32, 1), try doc.getAttribute(select, .selected_index));
}

test "Choices: a group named in the document holds one, and the mirror agrees" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    for ([_]ui.Element{ .toggle, .checkbox }) |element| {
        var radios: [3]Node = undefined;
        for (&radios) |*radio| {
            radio.* = try stage.add(stage.root, element);
            try stage.doc.setAttribute(radio.*, .checked, true);
            try stage.doc.setAttribute(radio.*, .group, "g");
        }
        for (0..3) |on| {
            try stage.doc.setAttribute(radios[on], .checked, true);
            try stage.doc.commit();
            for (radios, 0..) |radio, i| {
                try equal(i == on, gtk.zv_gtk_checked(stage.widget(radio)));
                try equal(@as(?bool, i == on), try stage.doc.getAttribute(radio, .checked));
            }
        }
        // The one the rest had joined goes, and the group stands.
        try stage.doc.destroyTree(radios[0]);
        try stage.doc.setAttribute(radios[1], .checked, true);
        try stage.doc.commit();
        try expect(!gtk.zv_gtk_checked(stage.widget(radios[2])));
        for (radios[1..]) |radio| try stage.doc.destroyTree(radio);
        try stage.doc.commit();
    }
}

test "List: rows keep order, choice and keyboard through a reorder, and may go while they are opened" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const list = try stage.add(stage.root, .list);
    var items: [4]Node = undefined;
    for (&items) |*item| {
        item.* = try stage.add(list, .list_item);
        _ = try stage.words(try stage.add(item.*, .label), "row");
    }
    var diary: Diary = .{};
    try diary.listen(&stage, list, &.{ .change, .activate });
    try doc.commit();
    const box = stage.widget(list);
    try settle(stage.widget(items[3]));
    gtk_list_box_select_row(box, stage.widget(items[1]));
    try strings("selected true;", diary.take());
    _ = gtk_widget_grab_focus(stage.widget(items[1]));
    try doc.insert(list, items[3], items[0]);
    try doc.insert(list, items[1], null);
    try doc.commit();
    for ([_]usize{ 3, 0, 2, 1 }, 0..) |item, at|
        try equal(@as(?*Widget, stage.widget(items[item])), gtk_list_box_get_row_at_index(box, @intCast(at)));
    try equal(@as(?*Widget, stage.widget(items[1])), gtk_list_box_get_selected_row(box));
    try expect(gtk.zv_gtk_focused(stage.host, stage.widget(items[1])));
    try doc.setAttribute(items[2], .selected, true);
    try doc.commit();
    try strings("", diary.take());
    try equal(@as(?*Widget, stage.widget(items[2])), gtk_list_box_get_selected_row(box));
    gtk_list_box_select_row(box, null);
    try strings("selected false;", diary.take());

    // Letting go of one row is no answer to the user's having just picked another.
    try doc.setAttribute(items[2], .selected, true);
    try doc.commit();
    gtk_list_box_select_row(box, stage.widget(items[1]));
    try doc.setAttribute(items[2], .selected, false);
    try doc.commit();
    try strings("selected true;", diary.take());
    try equal(@as(?*Widget, stage.widget(items[1])), gtk_list_box_get_selected_row(box));
    try equal(@as(?bool, true), try doc.getAttribute(items[1], .selected));
    // Choosing one is.
    gtk_list_box_select_row(box, stage.widget(items[0]));
    try doc.setAttribute(items[2], .selected, true);
    try doc.commit();
    try strings("", diary.take());
    try equal(@as(?*Widget, stage.widget(items[2])), gtk_list_box_get_selected_row(box));

    var closer: Closer = .{ .stage = &stage, .doomed = list };
    const destroy = struct {
        fn call(context: ?*anyopaque, d: *Document, _: ui.Event) !void {
            const self: *Closer = @ptrCast(@alignCast(context.?));
            try d.destroyTree(self.doomed);
        }
    };
    _ = try doc.addEventListener(items[0], .activate, destroy.call, &closer, null);
    g_signal_emit_by_name(box, "row-activated", stage.widget(items[0]));
    try strings("", diary.text[0..diary.len]);
    turn();
    try equal(@as(?*Widget, null), gtk.zv_gtk_widget(stage.host, list.nativeRef()));
}

test "Grid, icon and sizes: cells fill in turn, a missing icon has its words, a scroll grows to its limit" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const grid = try stage.add(stage.root, .grid);
    try doc.setAttribute(grid, .columns, 2);
    try doc.setAttribute(grid, .equal, true);
    var cells: [3]Node = undefined;
    for (&cells) |*cell| {
        cell.* = try stage.add(grid, .column);
        try doc.setAttribute(cell.*, .min_width, 30);
        try doc.setAttribute(cell.*, .min_height, 10);
    }
    var least: c_int = 0;
    try doc.commit();
    gtk_widget_measure(stage.widget(grid), 1, -1, &least, null, null, null);
    try equal(20, least);
    try doc.destroyTree(cells[0]);
    try doc.commit();
    gtk_widget_measure(stage.widget(grid), 1, -1, &least, null, null, null);
    try equal(10, least);

    const icon = try stage.add(stage.root, .icon);
    try doc.setAttribute(icon, .name, "no-such-icon-anywhere");
    try doc.setAttribute(icon, .icon_fallback, "Menu");
    try doc.commit();
    try strings("Menu", std.mem.span(gtk.zv_gtk_text(gtk_center_box_get_center_widget(stage.widget(icon)))));

    const label = try stage.add(stage.root, .label);
    _ = try stage.words(label, "Many words that would run on for a good deal longer than there is any need for here");
    try doc.setAttribute(label, .wrap, .word);
    try doc.setAttribute(label, .max_width, 120);
    try doc.commit();
    try settle(stage.widget(label));
    var natural: c_int = 0;
    gtk_widget_measure(stage.widget(label), 0, -1, null, &natural, null, null);
    try expect(natural > 60 and natural <= 120);

    const scroll = try stage.add(stage.root, .scroll);
    const tall = try stage.add(scroll, .column);
    try doc.setAttribute(scroll, .max_height, 90);
    for ([_]u32{ 50, 500 }, [_]c_int{ 50, 90 }) |height, want| {
        try doc.setAttribute(tall, .min_height, height);
        try doc.commit();
        gtk_widget_measure(stage.widget(scroll), 1, -1, null, &natural, null, null);
        try equal(want, natural);
    }
}

test "Small things: focus as it was, the pointer let through, a popover pointed, and a link kept shut" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const label = try stage.add(stage.root, .label);
    const button = try stage.add(stage.root, .button);
    const face = stage.root;
    for ([_]Node{ label, button }, [_]c_int{ 0, 1 }) |node, default| {
        for ([_]bool{ true, false }) |on| {
            try doc.setAttribute(node, .focusable, on);
            try doc.commit();
            try doc.removeAttribute(node, .focusable);
            try doc.commit();
            try equal(default, gtk_widget_get_focusable(stage.widget(node)));
        }
    }
    try doc.setAttribute(label, .selectable, true);
    try doc.setAttribute(face, .passthrough, true);
    try doc.setAttribute(face, .cursor, .col_resize);
    const popover = try stage.add(button, .popover);
    try doc.setAttribute(popover, .anchor_x, 5);
    try doc.setAttribute(popover, .anchor_y, 6);
    try doc.commit();
    try equal(1, gtk_widget_get_focusable(stage.widget(label)));
    try equal(0, gtk_widget_get_can_target(stage.widget(face)));
    try expect(gtk_widget_get_cursor(stage.widget(face)) != null);
    var rect: [4]c_int = undefined;
    try expect(gtk_popover_get_pointing_to(stage.widget(popover), &rect) != 0);
    try equal([4]c_int{ 5, 6, 1, 1 }, rect);
    try doc.removeAttribute(popover, .anchor_x);
    try doc.removeAttribute(popover, .anchor_y);
    try doc.commit();
    try expect(gtk_popover_get_pointing_to(stage.widget(popover), &rect) == 0);

    const link = try stage.add(stage.root, .link);
    _ = try stage.words(link, "Site");
    try doc.setAttribute(link, .uri, "zkit-test://never-opened");
    var diary: Diary = .{ .prevent = true };
    try diary.listen(&stage, link, &.{.click});
    try doc.commit();
    var handled: c_int = 0;
    g_signal_emit_by_name(stage.widget(link), "activate-link", &handled);
    try equal(1, handled);
    try strings("click;", diary.take());
}

test "Limit: text that would not fit is refused whole, and the author hears of it" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const search = try stage.add(stage.root, .search);
    try stage.doc.setAttribute(search, .max_bytes, 6);
    try stage.doc.setAttribute(search, .value, "\u{6771}");
    var diary: Diary = .{};
    try diary.listen(&stage, search, &.{ .edit, .reject });
    try stage.doc.commit();
    const inner = gtk_editable_get_delegate(stage.widget(search));
    var at: c_int = 1;
    gtk_editable_insert_text(inner, "\u{4EAC}!", -1, &at);
    try strings("reject;", diary.take());
    gtk_editable_insert_text(inner, "\u{4EAC}", -1, &at);
    try strings("edit;", diary.take());
    try strings("\u{6771}\u{4EAC}", (try stage.doc.getAttribute(search, .value)).?);
    try expect(gtk_widget_has_css_class(stage.widget(search), "error") == 0);
}

test "Window: opens over its owner, takes input of its own, and can be closed, reopened and destroyed" {
    var stage: Stage = undefined;
    try stage.begin(false);
    defer stage.close();
    const doc = &stage.doc;
    const window = try stage.add(stage.root, .window);
    try doc.setAttribute(window, .title, "Preferences");
    try doc.setAttribute(window, .width, 300);
    try doc.setAttribute(window, .height, 200);
    try doc.setAttribute(window, .open, true);
    const body = try stage.add(window, .column);
    const field = try stage.add(body, .field);
    const button = try stage.add(body, .button);
    var diary: Diary = .{};
    try diary.listen(&stage, window, &.{ .toggle, .click });
    try diary.listen(&stage, field, &.{ .focus, .blur, .edit });
    try doc.commit();
    // Open from the start, as a popover may be.
    desktop.zv_gtk_present(stage.host);
    const shown = stage.widget(window);
    try settle(shown);
    try equal(gtk_widget_get_root(stage.widget(stage.root)), gtk_window_get_transient_for(shown));
    try strings("Preferences", std.mem.span(gtk_window_get_title(shown).?));
    _ = gtk_widget_grab_focus(stage.widget(button));
    _ = diary.take();
    _ = gtk_widget_grab_focus(stage.widget(field));
    gtk_editable_set_text(stage.widget(field), "x");
    try expect(std.mem.startsWith(u8, diary.take(), "focus;edit;"));
    gtk_window_close(shown);
    turn();
    try expect(std.mem.indexOf(u8, diary.take(), "toggle false;") != null);
    try expect(!gtk.zv_gtk_mapped(shown));
    try equal(@as(?bool, false), try doc.getAttribute(window, .open));
    try doc.setAttribute(window, .open, true);
    try doc.commit();
    try settle(shown);
    try doc.destroyTree(window);
    try doc.commit();
    turn();
    // One more is left open for the host to take down.
    const last = try stage.add(stage.root, .window);
    try doc.setAttribute(last, .open, true);
    try doc.commit();
    try settle(stage.widget(last));
}

fn press(args: [*:0]const u8) !void {
    if (g_spawn_command_line_async(args, null) == 0) return error.NoKeys;
    // The first key is lost unless the program waits for its keymap to be taken up.
    for (0..600) |_| gtk.zv_gtk_tick();
}

test "Keys: real ones reach the document first, wherever the keyboard is, and stop there if asked to" {
    const found = g_find_program_in_path("wtype") orelse return error.SkipZigTest;
    g_free(found);
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const search = try stage.add(stage.root, .search);
    const button = try stage.add(stage.root, .button);
    const popover = try stage.add(button, .popover);
    const inside = try stage.add(popover, .field);
    var diary: Diary = .{};
    try diary.listen(&stage, stage.root, &.{ .keydown, .edit, .activate });
    try doc.perform(search, .focus);
    try doc.commit();
    turn();
    try press("wtype -s 100 a -k Down -M ctrl f -m ctrl -k F10");
    const typed = diary.take();
    try expect(std.mem.startsWith(u8, typed, "key a;edit;key down;"));
    try expect(std.mem.indexOf(u8, typed, "key f ctrl;") != null);
    try expect(std.mem.endsWith(u8, typed, "key f10;"));
    // Down moved the keyboard on, as nothing asked it not to.
    try expect(!gtk.zv_gtk_focused(stage.host, stage.widget(search)));

    try doc.perform(search, .focus);
    try doc.commit();
    diary.prevent = true;
    try press("wtype -s 100 b -k Down");
    try strings("key b;key down;", diary.take());
    try expect(gtk.zv_gtk_focused(stage.host, stage.widget(search)));
    try strings("a", std.mem.span(gtk.zv_gtk_text(stage.widget(search))));
    diary.prevent = false;
    try press("wtype -s 100 -k Return");
    try strings("key enter;activate;", diary.take());

    // An input method's own keys are not the document's.
    const inner = gtk_editable_get_delegate(stage.widget(search));
    g_signal_emit_by_name(inner, "preedit-changed", @as([*:0]const u8, "ni"));
    try press("wtype -s 100 -k Down");
    try strings("", diary.take());
    g_signal_emit_by_name(inner, "preedit-changed", @as([*:0]const u8, ""));

    // From a popover too, and Escape still closes it.
    try doc.setAttribute(popover, .open, true);
    try doc.perform(inside, .focus);
    try doc.commit();
    try settle(stage.widget(popover));
    _ = diary.take();
    try press("wtype -s 100 z -k Escape");
    try strings("key z;edit;key escape;", diary.take());
    try equal(@as(?bool, false), try doc.getAttribute(popover, .open));
}

test "Keys: Enter in a number field is heard the first time, after the change it brings" {
    const found = g_find_program_in_path("wtype") orelse return error.SkipZigTest;
    g_free(found);
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const number = try stage.add(stage.root, .number);
    var diary: Diary = .{};
    try diary.listen(&stage, number, &.{ .change, .activate });
    try stage.doc.perform(number, .focus);
    try stage.doc.perform(number, .select_all);
    try stage.doc.commit();
    turn();
    try press("wtype -s 100 7 -k Return");
    try strings("change 7;activate;", diary.take());
    try press("wtype -s 100 -k Return");
    try strings("activate;", diary.take());
}

test "Popover: it opens on all that its batch put in it, with an arrow only for a thing" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const anchor = try stage.add(stage.root, .overlay);
    const popover = try stage.add(anchor, .popover);
    try doc.perform(stage.second, .focus);
    const body = try stage.add(popover, .column);
    try doc.setAttribute(popover, .anchor_x, 5);
    try doc.commit();
    const shown = stage.widget(popover);
    try equal(0, gtk_popover_get_has_arrow(shown));
    turn();
    // Asked to open first, and filled after.
    try doc.setAttribute(popover, .open, true);
    const item = try stage.add(body, .button);
    try doc.setAttribute(item, .min_height, 90);
    try doc.commit();
    try settle(stage.widget(item));
    try expect(gtk.zv_gtk_focused(stage.host, stage.widget(item)));
    // Closed by the user or by the document, it gives the keyboard back.
    gtk_popover_popdown(shown);
    turn();
    try expect(gtk.zv_gtk_focused(stage.host, stage.widget(stage.second)));
    try doc.setAttribute(popover, .open, true);
    try doc.commit();
    try settle(stage.widget(item));
    try expect(gtk.zv_gtk_focused(stage.host, stage.widget(item)));
    try doc.setAttribute(popover, .open, false);
    try doc.commit();
    turn();
    try expect(gtk.zv_gtk_focused(stage.host, stage.widget(stage.second)));
    try doc.setAttribute(popover, .anchor_w, 20);
    try doc.commit();
    try equal(1, gtk_popover_get_has_arrow(shown));
}

test "Popover: one taken away while it has the keyboard gives it back" {
    for (0..3) |way| {
        var stage: Stage = undefined;
        try stage.open(false);
        defer stage.close();
        const doc = &stage.doc;
        const anchor = try stage.add(stage.root, .overlay);
        const popover = try stage.add(anchor, .popover);
        const item = try stage.add(popover, .button);
        try doc.perform(stage.second, .focus);
        try doc.commit();
        turn();
        try doc.setAttribute(popover, .open, true);
        try doc.commit();
        try settle(stage.widget(item));
        try expect(gtk.zv_gtk_focused(stage.host, stage.widget(item)));
        switch (way) {
            0 => try doc.destroyTree(popover),
            1 => try doc.remove(popover),
            // What it hangs from goes too.
            else => try doc.destroyTree(anchor),
        }
        try doc.commit();
        turn();
        try expect(gtk.zv_gtk_focused(stage.host, stage.widget(stage.second)));
    }
}

test "Raw operations: what no document would send is refused" {
    const Op = ui.sdk.Op;
    const field: ui.sdk.Ref = .{ .slot = 0, .generation = 1 };
    const make: Op = .{ .code = .create, .detail = @backingInt(ui.sdk.Widget.field), .target = field, .attachment = 1 };
    const attr = struct {
        fn op(key: ui.Attribute, value: u32, present: u32, bytes: ?[]const u8) Op {
            return .{
                .code = .attr,
                .detail = @backingInt(key),
                .target = field,
                .value = value,
                .present = present,
                .bytes = if (bytes) |b| b.ptr else null,
                .len = if (bytes) |b| b.len else 0,
            };
        }
    }.op;
    const long: [ui.sdk.max_field_bytes + 1]u8 = @splat('x');
    var unattached = make;
    unattached.attachment = 0;
    var lost = attr(.value, 0, 1, null);
    lost.len = 3;
    var past = attr(.disabled, 1, 1, null);
    past.detail = @intCast(std.enums.values(ui.Attribute).len);
    for ([_][2]Op{
        .{ make, attr(.@"align", 99, 1, null) },
        .{ make, attr(.disabled, 2, 1, null) },
        .{ make, attr(.disabled, 1, 2, null) },
        .{ make, attr(.value, 0, 1, "a\x00b") },
        .{ make, attr(.value, 0, 1, "\xff") },
        .{ make, attr(.value, 0, 1, &long) },
        .{ make, attr(.min_width, 0x8000_0000, 1, null) },
        .{ make, attr(.columns, 2, 1, null) },
        .{ make, .{ .code = .attachment, .target = field } },
        .{ make, lost },
        .{ make, past },
        .{ unattached, attr(.disabled, 1, 1, null) },
    }) |ops| {
        var stage: Stage = .{ .doc = undefined };
        const host = zv_gtk_new_embedded(ui.sdk.version, Stage.input, &stage) orelse return error.NoGtkDisplay;
        defer desktop.zv_gtk_free(host);
        try equal(1, desktop.zv_gtk_apply(host, ui.sdk.version, &ops, 2));
    }
}

/// A mouse in the private Sway, which `keyboard.py --native` works for whoever asks.
const Mouse = struct {
    fn ask(comptime format: []const u8, args: anytype) !void {
        const file = g_getenv("ZKIT_MOUSE") orelse return error.SkipZigTest;
        var buffer: [64]u8 = undefined;
        try equal(1, g_file_set_contents(file, try std.fmt.bufPrintSentinel(&buffer, format, args, 0), -1, null));
        for (0..2000) |_| {
            gtk.zv_gtk_tick();
            // Done, and time for Sway to pass it on.
            if (g_file_test(file, 1 << 4) == 0) break;
        } else return error.NoMouse;
        for (0..60) |_| gtk.zv_gtk_tick();
    }

    fn plug() !void {
        try ask("plug", .{});
    }

    fn unplug() void {
        ask("unplug", .{}) catch {};
    }

    /// The window fills the screen, so its coordinates are the screen's.
    fn to(widget: *Widget) !void {
        var box: [4]f32 = undefined;
        try expect(gtk_widget_compute_bounds(widget, gtk_widget_get_root(widget).?, &box) != 0);
        try ask("move {d} {d}", .{ @as(i32, @trunc(box[0] + box[2] / 2)), @as(i32, @trunc(box[1] + box[3] / 2)) });
    }

    fn away() !void {
        try ask("move 830 630", .{});
    }

    fn down() !void {
        try ask("button 1", .{});
    }

    fn up() !void {
        try ask("button 0", .{});
    }

    /// GTK takes it for a drag once the pointer has gone some way.
    fn carry(from: *Widget, over: *Widget) !void {
        try to(from);
        try down();
        try to(over);
        try away();
        try to(over);
    }
};

/// Two cards one above the other, the first of them to drag.
const Cards = struct {
    from: Node,
    onto: Node,

    fn add(stage: *Stage, kind: ui.Element) !Cards {
        const from = try stage.add(stage.root, kind);
        _ = try stage.words(from, "Carry me");
        const onto = try stage.add(stage.root, .row);
        for ([_]Node{ from, onto }) |card| try stage.doc.setAttribute(card, .min_height, 60);
        try stage.doc.setAttribute(from, .draggable, "place:7");
        try stage.doc.commit();
        turn();
        return .{ .from = from, .onto = onto };
    }
};

/// Does one thing to a node the first time it hears of an event.
const Once = struct {
    act: enum { destroy, remove, hide, disable },
    on: Node,
    done: bool = false,

    fn call(context: ?*anyopaque, doc: *Document, _: ui.Event) !void {
        const self: *Once = @ptrCast(@alignCast(context.?));
        if (self.done) return;
        self.done = true;
        switch (self.act) {
            .destroy => try doc.destroyTree(self.on),
            .remove => try doc.remove(self.on),
            .hide => try doc.setAttribute(self.on, .hidden, true),
            .disable => try doc.setAttribute(self.on, .disabled, true),
        }
    }
};

test "Pointer: entering and leaving is heard once each, by what listens and while it does" {
    try Mouse.plug();
    defer Mouse.unplug();
    try Mouse.away();
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const card = try stage.add(stage.root, .row);
    const inside = try stage.add(card, .button);
    _ = try stage.words(inside, "In the card");
    const below = try stage.add(stage.root, .button);
    _ = try stage.words(below, "Below");
    var diary: Diary = .{};
    try diary.listen(&stage, card, &.{ .pointerenter, .pointerleave });
    try doc.commit();
    turn();
    try Mouse.to(stage.widget(inside));
    try strings("pointerenter;", diary.take());
    try Mouse.to(stage.widget(card));
    try strings("", diary.take());
    try Mouse.to(stage.widget(below));
    try strings("pointerleave;", diary.take());

    const enter = try doc.addEventListener(below, .pointerenter, Diary.call, &diary, null);
    try doc.commit();
    try Mouse.away();
    try Mouse.to(stage.widget(below));
    try strings("pointerenter;", diary.take());
    try doc.removeEventListener(enter);
    try doc.commit();
    try Mouse.away();
    try Mouse.to(stage.widget(below));
    try strings("", diary.take());
}

test "Pointer: what goes from under it is left, and a handler may take it away" {
    try Mouse.plug();
    defer Mouse.unplug();
    for (std.enums.values(@FieldType(Once, "act"))) |act| {
        try Mouse.away();
        var stage: Stage = undefined;
        try stage.open(false);
        defer stage.close();
        const doc = &stage.doc;
        const card = try stage.add(stage.root, .row);
        try doc.setAttribute(card, .min_height, 60);
        var once: Once = .{ .act = act, .on = card };
        var diary: Diary = .{};
        _ = try doc.addEventListener(card, .pointerenter, Once.call, &once, null);
        try diary.listen(&stage, card, &.{ .pointerenter, .pointerleave });
        try doc.commit();
        turn();
        try Mouse.to(stage.widget(card));
        try Mouse.away();
        try expect(once.done);
        const heard = diary.take();
        // Once it is gone it hears no more.
        const left = act != .destroy;
        try equal(@as(usize, @intFromBool(left)), std.mem.count(u8, heard, "pointerleave;"));
    }
}

test "Drag: text is carried from one element to another, and a press is still a click" {
    try Mouse.plug();
    defer Mouse.unplug();
    for ([_]ui.Element{ .row, .button }) |kind| {
        try Mouse.away();
        var stage: Stage = undefined;
        try stage.open(false);
        defer stage.close();
        const doc = &stage.doc;
        const cards = try Cards.add(&stage, kind);
        var diary: Diary = .{};
        if (kind == .button) try diary.listen(&stage, cards.from, &.{.click});
        try diary.listen(&stage, cards.onto, &.{.drop});
        try diary.listen(&stage, stage.root, &.{.drop});
        try doc.commit();
        try Mouse.carry(stage.widget(cards.from), stage.widget(cards.onto));
        try strings("", diary.take());
        try Mouse.up();
        // The one it was let go over, and what that is in. The root's own target takes nothing twice.
        try strings("drop place:7;drop place:7;", diary.take());
        if (kind == .button) {
            try Mouse.to(stage.widget(cards.from));
            try Mouse.down();
            try Mouse.up();
            try strings("click;", diary.take());
        }
        // The text is as it stands when the drag begins, and empty text is nothing to drag.
        try doc.setAttribute(cards.from, .draggable, "place:8");
        try doc.commit();
        try Mouse.carry(stage.widget(cards.from), stage.widget(cards.onto));
        try Mouse.up();
        try strings("drop place:8;drop place:8;", diary.take());
        try doc.setAttribute(cards.from, .draggable, "");
        try doc.commit();
        try Mouse.carry(stage.widget(cards.from), stage.widget(cards.onto));
        try Mouse.up();
        try strings("", diary.take());
    }
}

test "Drag: what is carried is for a drop to hear of, and a text box does not type it" {
    try Mouse.plug();
    defer Mouse.unplug();
    for ([_]ui.Element{ .field, .search }) |kind| {
        try Mouse.away();
        var stage: Stage = undefined;
        try stage.open(false);
        defer stage.close();
        const doc = &stage.doc;
        const box = try stage.add(stage.root, kind);
        const cards = try Cards.add(&stage, .row);
        var diary: Diary = .{};
        try diary.listen(&stage, box, &.{.edit});
        try diary.listen(&stage, cards.onto, &.{.drop});
        try doc.commit();
        try Mouse.carry(stage.widget(cards.from), stage.widget(box));
        try Mouse.up();
        try strings("", diary.take());
        try strings("", std.mem.span(gtk_editable_get_text(stage.widget(box))));
        try Mouse.carry(stage.widget(cards.from), stage.widget(cards.onto));
        try Mouse.up();
        try strings("drop place:7;", diary.take());
    }
}

test "Drag: either end may go, stop taking part or be taken down while something is carried" {
    try Mouse.plug();
    defer Mouse.unplug();
    for (0..8) |way| {
        try Mouse.away();
        var stage: Stage = undefined;
        try stage.open(false);
        var open = true;
        defer if (open) stage.close();
        const doc = &stage.doc;
        const cards = try Cards.add(&stage, .row);
        var diary: Diary = .{};
        try diary.listen(&stage, stage.first, &.{.drop});
        const listener = try doc.addEventListener(cards.onto, .drop, Diary.call, &diary, null);
        try doc.commit();
        try Mouse.carry(stage.widget(cards.from), stage.widget(cards.onto));
        switch (way) {
            0 => try doc.destroyTree(cards.from),
            1 => try doc.remove(cards.from),
            2 => try doc.removeAttribute(cards.from, .draggable),
            3 => try doc.destroyTree(cards.onto),
            4 => try doc.remove(cards.onto),
            5 => try doc.removeEventListener(listener),
            6 => try doc.setAttribute(stage.root, .disabled, true),
            else => {
                stage.close();
                open = false;
            },
        }
        if (open) try doc.commit();
        turn();
        try Mouse.up();
        const heard = diary.take();
        if (way >= 3) try strings("", heard);
    }
}

fn controllers(widget: *Widget) c_uint {
    const list = gtk_widget_observe_controllers(widget);
    defer g_object_unref(list);
    return g_list_model_get_n_items(list);
}

test "Pointer and drag: GTK is asked to look out only for what is wanted" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const card = try stage.add(stage.root, .row);
    try doc.commit();
    const plain = controllers(stage.widget(card));
    var diary: Diary = .{};
    var listeners: [3]ui.Listener = undefined;
    for (&listeners, [_]ui.events.Kind{ .drop, .pointerenter, .pointerleave }) |*listener, kind|
        listener.* = try doc.addEventListener(card, kind, Diary.call, &diary, null);
    try doc.setAttribute(card, .draggable, "place:7");
    try doc.commit();
    // Entering and leaving share one.
    try equal(plain + 3, controllers(stage.widget(card)));
    try doc.setAttribute(card, .draggable, "");
    try doc.removeEventListener(listeners[0]);
    try doc.removeEventListener(listeners[1]);
    try doc.commit();
    try equal(plain + 1, controllers(stage.widget(card)));
    try doc.removeEventListener(listeners[2]);
    try doc.commit();
    try equal(plain, controllers(stage.widget(card)));
}

test "Drop: the handler may take away either end" {
    try Mouse.plug();
    defer Mouse.unplug();
    for (0..4) |way| {
        try Mouse.away();
        var stage: Stage = undefined;
        try stage.open(false);
        defer stage.close();
        const cards = try Cards.add(&stage, .row);
        var once: Once = .{ .act = if (way < 2) .destroy else .remove, .on = if (way % 2 == 0) cards.from else cards.onto };
        _ = try stage.doc.addEventListener(cards.onto, .drop, Once.call, &once, null);
        try stage.doc.commit();
        try Mouse.carry(stage.widget(cards.from), stage.widget(cards.onto));
        try Mouse.up();
        turn();
        try expect(once.done);
    }
}

var unmapped: usize = 0;
fn countUnmap(_: *Widget, _: ?*anyopaque) callconv(.c) void {
    unmapped += 1;
}

/// A document that is a window: a header, and a column with a field.
const Main = struct {
    stage: Stage = .{ .doc = undefined },
    diary: Diary = .{},
    window: Node = undefined,
    header: Node = undefined,
    body: Node = undefined,
    field: Node = undefined,
    reopen: bool = false,

    fn open(self: *Main) !void {
        self.* = .{};
        const stage = &self.stage;
        stage.doc = .init(std.testing.allocator);
        stage.host = desktop.zv_gtk_new(ui.sdk.version, Stage.input, stage, "Given", 410, 310) orelse return error.NoGtkDisplay;
        const doc = &stage.doc;
        try doc.bind(.{ .context = stage.host, .apply = desktop.zv_gtk_apply });
        self.window = try doc.createElement(.window);
        self.header = try stage.add(self.window, .header);
        self.body = try stage.add(self.window, .column);
        self.field = try stage.add(self.body, .field);
        try self.diary.listen(stage, self.window, &.{ .click, .keydown, .toggle });
        _ = try doc.addEventListener(self.window, .toggle, toggled, self, null);
        try doc.mount(self.window);
    }

    fn show(self: *Main) !void {
        try self.stage.doc.commit();
        desktop.zv_gtk_present(self.stage.host);
        try settle(self.stage.widget(self.field));
        _ = self.diary.take();
    }

    fn close(self: *Main) void {
        self.stage.close();
    }

    fn toggled(context: ?*anyopaque, doc: *Document, event: ui.Event) !void {
        const self: *Main = @ptrCast(@alignCast(context.?));
        if (self.reopen and !event.data.toggle) try doc.setAttribute(self.window, .open, true);
    }

    fn titlebar(self: *Main) ?*Widget {
        return gtk_window_get_titlebar(self.stage.widget(self.window));
    }
};

test "Window: a root one is the main window, and its header the title bar" {
    var main: Main = undefined;
    try main.open();
    defer main.close();
    const stage = &main.stage;
    const doc = &stage.doc;
    const inside = try stage.add(main.header, .button);
    try main.show();
    const window = stage.widget(main.window);
    try equal(window, zv_gtk_root(stage.host).?);
    try equal(stage.widget(main.header), main.titlebar().?);
    // What the element does not say, the host was told.
    try strings("Given", std.mem.span(gtk_window_get_title(window).?));
    try doc.setAttribute(main.window, .title, "Mine");
    try doc.commit();
    try strings("Mine", std.mem.span(gtk_window_get_title(window).?));
    _ = gtk_widget_activate(stage.widget(inside));
    for (0..60) |_| turn();
    try strings("click;", main.diary.take());
    if (g_find_program_in_path("wtype")) |found| {
        g_free(found);
        try press("wtype -s 100 -k F5");
        try strings("key f5;", main.diary.take());
    }

    // One header for another leaves the window on screen, and the keyboard where it is.
    try doc.perform(main.field, .focus);
    try doc.commit();
    turn();
    unmapped = 0;
    const count = g_signal_connect_data(window, "unmap", countUnmap, null, null, 0);
    try doc.destroyTree(main.header);
    const next = try doc.createElement(.header);
    try doc.insert(main.window, next, main.body);
    try doc.commit();
    try equal(stage.widget(next), main.titlebar().?);
    try equal(0, unmapped);
    g_signal_handler_disconnect(window, count);
    try expect(gtk.zv_gtk_focused(stage.host, stage.widget(main.field)));

    // None at all, and one again after what it stands above, with the window on screen.
    try doc.remove(next);
    try doc.commit();
    try equal(@as(?*Widget, null), main.titlebar());
    try settle(stage.widget(main.field));
    try doc.insert(main.window, next, null);
    try doc.commit();
    try equal(stage.widget(next), main.titlebar().?);
    try settle(stage.widget(main.field));
    // The other child still goes and comes by itself.
    try doc.remove(main.body);
    try doc.commit();
    try doc.insert(main.window, main.body, null);
    try doc.commit();
    try equal(stage.widget(main.body), gtk_window_get_child(window).?);
}

test "Window: the program runs until the main one is closed and stays closed" {
    // Closed by the user, closed by the document, and closed before anything listened.
    for (0..3) |way| {
        var main: Main = undefined;
        try main.open();
        defer main.close();
        const doc = &main.stage.doc;
        if (way == 0) {
            try doc.setAttribute(main.window, .width, 500);
            try doc.setAttribute(main.window, .height, 200);
        }
        try main.show();
        const window = main.stage.widget(main.window);
        var size: [2]c_int = undefined;
        if (way == 1) {
            gtk_window_get_default_size(window, &size[0], &size[1]);
            try expect(gtk.zv_gtk_mapped(window));
        }
        main.reopen = true;
        gtk_window_close(window);
        try strings("toggle false;", main.diary.take());
        try expect(gtk.zv_gtk_mapped(window));
        try equal(@as(?bool, true), try doc.getAttribute(main.window, .open));
        main.reopen = false;
        if (way == 1) {
            try doc.setAttribute(main.window, .open, false);
            try doc.commit();
        } else gtk_window_close(window);
        desktop.zv_gtk_run(main.stage.host);
        try strings(if (way == 1) "" else "toggle false;", main.diary.take());
    }
}

test "Window: one that is not the root has its own title bar, and the root can change for another" {
    var main: Main = undefined;
    try main.open();
    defer main.close();
    const stage = &main.stage;
    const doc = &stage.doc;
    const second = try stage.add(main.body, .window);
    const body = try stage.add(second, .column);
    const header = try doc.createElement(.header);
    try doc.insert(second, header, body);
    const field = try stage.add(body, .field);
    try doc.setAttribute(second, .open, true);
    try main.show();
    try settle(stage.widget(field));
    const shown = stage.widget(second);
    try equal(stage.widget(header), gtk_window_get_titlebar(shown).?);
    try equal(stage.widget(main.window), gtk_window_get_transient_for(shown).?);
    try doc.destroyTree(header);
    try doc.commit();
    try equal(@as(?*Widget, null), gtk_window_get_titlebar(shown));
    try settle(stage.widget(field));

    // From a window to what the host's own holds, and back.
    try doc.remove(main.window);
    const plain = try doc.createElement(.column);
    try doc.mount(plain);
    try doc.commit();
    turn();
    try expect(!gtk.zv_gtk_mapped(stage.widget(main.window)));
    try settle(stage.widget(plain));
    try doc.remove(plain);
    try doc.mount(main.window);
    try doc.commit();
    try settle(stage.widget(main.field));
    try equal(stage.widget(main.header), main.titlebar().?);
}

test "Choices: what was not heard before an element was moved is undone" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const row = try stage.add(stage.root, .row);
    const select = try stage.add(row, .select);
    const number = try stage.add(row, .number);
    const switched = try stage.add(row, .@"switch");
    try doc.setAttribute(select, .choices, "A\nB\nC");
    try doc.setAttribute(select, .selected_index, 0);
    try doc.setAttribute(number, .amount, 4);
    var diary: Diary = .{};
    try diary.listen(&stage, row, &.{ .change, .toggle });
    try doc.commit();
    _ = diary.take();
    gtk_drop_down_set_selected(stage.widget(select), 1);
    gtk_drop_down_set_selected(stage.widget(select), 2);
    gtk_spin_button_set_value(stage.widget(number), 7);
    gtk_spin_button_set_value(stage.widget(number), 8);
    gtk_switch_set_active(stage.widget(switched), 1);
    try doc.remove(row);
    try doc.insert(stage.root, row, null);
    try doc.commit();
    try strings("", diary.take());
    try equal(0, gtk_drop_down_get_selected(stage.widget(select)));
    try equal(4, gtk_spin_button_get_value(stage.widget(number)));
    try expect(!gtk.zv_gtk_checked(stage.widget(switched)));
    // And they answer as before.
    gtk_drop_down_set_selected(stage.widget(select), 2);
    try strings("change 2;", diary.take());
}

test "Title bar: a document whose root is a header leaves a window that is on screen without a warning" {
    var doc: Document = .init(std.testing.allocator);
    defer doc.deinit();
    var stage: Stage = .{ .doc = undefined };
    const host = zv_gtk_new_embedded(ui.sdk.version, Stage.input, &stage) orelse return error.NoGtkDisplay;
    try doc.bind(.{ .context = host, .apply = desktop.zv_gtk_apply });
    const root = try doc.createElement(.header);
    try doc.mount(root);
    try doc.commit();
    const window = gtk_window_new();
    defer gtk_window_destroy(window);
    gtk_window_set_titlebar(window, zv_gtk_root(host));
    gtk_window_present(window);
    try settle(window);
    desktop.zv_gtk_free(host);
    try equal(@as(?*Widget, null), gtk_window_get_titlebar(window));
    try settle(window);
}

test "A scroll given a least width can be made that narrow whatever is in it, and no other can" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const scroll = try stage.add(stage.root, .scroll);
    const wide = try stage.add(scroll, .column);
    try doc.setAttribute(wide, .min_width, 700);
    try doc.commit();
    const measure = struct {
        fn across(widget: *Widget) [2]c_int {
            var least: c_int = 0;
            var natural: c_int = 0;
            gtk_widget_measure(widget, 0, -1, &least, &natural, null, null);
            return .{ least, natural };
        }
    }.across;
    try expect(measure(stage.widget(scroll))[0] >= 700);
    try doc.setAttribute(scroll, .min_width, 360);
    try doc.commit();
    try equal([2]c_int{ 360, 700 }, measure(stage.widget(scroll)));
    try doc.removeAttribute(scroll, .min_width);
    try doc.commit();
    try expect(measure(stage.widget(scroll))[0] >= 700);
}

test "Split: a side can go with what has the keyboard in it, and the keyboard can go on" {
    var stage: Stage = undefined;
    try stage.open(false);
    defer stage.close();
    const doc = &stage.doc;
    const split = try stage.add(stage.root, .split);
    _ = try stage.add(split, .column);
    const side = try stage.add(split, .column);
    const field = try stage.add(side, .field);
    try doc.commit();
    try settle(stage.widget(field));
    try expect(gtk_widget_grab_focus(stage.widget(field)) != 0);
    // GTK complains of a split whose focus is not inside it, and here a complaint is fatal.
    try doc.destroyTree(side);
    try doc.commit();
    turn();
    _ = stage.take();
    try expect(gtk_widget_grab_focus(stage.widget(stage.first)) != 0);
    try std.testing.expect(stage.take().len > 0);
}
