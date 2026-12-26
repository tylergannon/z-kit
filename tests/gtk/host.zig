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
        self.doc.dispatch(event.*) catch |err| {
            std.log.err("{t}", .{err});
            return 1;
        };
        return 0;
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
    try doc.commit();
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
