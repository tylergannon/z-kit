//! The widgets for what the user does to a point by hand (`tools.zig`): the
//! menu opened there, the card for a dropped pin, the bar shown while
//! measuring, and the short notice with Undo.
//!
//! Handlers write inputs on `tools.Tools`. Every label and button here is set
//! by an effect that reads what `Tools` holds or derived.

const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const state = @import("../state.zig");
const guides_ui = @import("../guides/guides_ui.zig");
const guides_mod = @import("../guides/guides.zig");
const ui = @import("../ui.zig");
const prefs = @import("../prefs.zig");
const tools = @import("tools.zig");
const App = state.App;

fn wrapped(w: *c.GtkWidget) void {
    c.gtk_label_set_wrap(@ptrCast(w), 1);
    c.gtk_label_set_wrap_mode(@ptrCast(w), c.PANGO_WRAP_WORD_CHAR);
    c.gtk_label_set_max_width_chars(@ptrCast(w), 10);
    c.gtk_widget_set_halign(w, c.GTK_ALIGN_FILL);
    c.gtk_widget_set_hexpand(w, 1);
}

/// Latitude first, to five places: what this app's search box and other maps take.
/// Marked to read left to right whatever writing surrounds it.
fn coordinates(buf: []u8, lat: f64, lon: f64, marked: bool) [:0]const u8 {
    return if (marked)
        std.fmt.bufPrintSentinel(buf, "\u{2066}{d:.5}, {d:.5}\u{2069}", .{ lat, lon }, 0) catch ""
    else
        std.fmt.bufPrintSentinel(buf, "{d:.5}, {d:.5}", .{ lat, lon }, 0) catch "";
}

fn hereText(label: *c.GtkWidget, here: tools.Here) void {
    switch (here) {
        .none => ui.setText(label, ""),
        .offline => ui.setText(label, "No address: Offline Only is on"),
        .loading => ui.setText(label, "Looking up the address\u{2026}"),
        .ready => |text| ui.setText(label, text.text()),
        .nothing => ui.setText(label, "No address is known here"),
        .unavailable => ui.setText(label, "Address unavailable"),
    }
}

// ---------------------------------------------------------------------------

/// The menu for a point of one map. It belongs to that map's view, opens at
/// the point, and is whole the moment it opens: the heading keeps two lines,
/// so the address arriving moves nothing.
pub const Menu = struct {
    pub const width = 250;
    const here_height = 24;

    app: *App,
    index: u8,
    area: *c.GtkWidget,
    popover: *c.GtkWidget,
    coords: *c.GtkWidget,
    here: *c.GtkWidget,
    list: *c.GtkWidget,
    signals: ui.ConnectionsOf(4) = .{},
    /// The menu on show, so closing it by hand is told apart from it being replaced.
    serial: ?u32 = null,

    pub fn build(self: *Menu, app: *App, index: u8, area: *c.GtkWidget) void {
        self.* = .{
            .app = app,
            .index = index,
            .area = area,
            .popover = ui.widget(c.gtk_popover_new()),
            .coords = ui.label("", "point-coords"),
            .here = ui.label("", "point-here"),
            .list = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
        };
        const popover = self.popover;
        c.gtk_widget_set_parent(popover, area);
        c.gtk_popover_set_has_arrow(@ptrCast(popover), 0);
        c.gtk_popover_set_position(@ptrCast(popover), c.GTK_POS_BOTTOM);
        c.gtk_widget_set_halign(popover, c.GTK_ALIGN_START);
        ui.addClass(popover, "point-menu");
        const root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
        ui.addClass(root, "menu");
        c.gtk_widget_set_size_request(root, width, -1);
        c.gtk_label_set_selectable(@ptrCast(self.coords), 0);
        // One line, cut short: the menu is the same size whatever is found.
        c.gtk_label_set_ellipsize(@ptrCast(self.here), c.PANGO_ELLIPSIZE_END);
        c.gtk_label_set_max_width_chars(@ptrCast(self.here), 10);
        c.gtk_widget_set_halign(self.here, c.GTK_ALIGN_FILL);
        c.gtk_widget_set_hexpand(self.here, 1);
        ui.append(root, self.coords);
        // The address sits in a box of one height. A line in another script is
        // taller, and a menu that changes size when its address arrives is
        // taken down by the window system: the menu would vanish under the hand.
        const here_box = ui.widget(c.gtk_scrolled_window_new());
        c.gtk_scrolled_window_set_policy(@ptrCast(here_box), c.GTK_POLICY_EXTERNAL, c.GTK_POLICY_EXTERNAL);
        c.gtk_scrolled_window_set_min_content_height(@ptrCast(here_box), here_height);
        c.gtk_scrolled_window_set_max_content_height(@ptrCast(here_box), here_height);
        c.gtk_scrolled_window_set_propagate_natural_height(@ptrCast(here_box), 0);
        c.gtk_scrolled_window_set_propagate_natural_width(@ptrCast(here_box), 0);
        c.gtk_widget_set_can_focus(here_box, 0);
        c.gtk_widget_set_valign(self.here, c.GTK_ALIGN_CENTER);
        c.gtk_scrolled_window_set_child(@ptrCast(here_box), self.here);
        ui.addClass(here_box, "point-here-box");
        ui.append(root, here_box);
        ui.append(root, ui.widget(c.gtk_separator_new(c.GTK_ORIENTATION_HORIZONTAL)));
        ui.append(root, self.list);
        c.gtk_popover_set_child(@ptrCast(popover), root);
        self.signals.connect(popover, "closed", onClosed, self);
    }

    pub fn watch(self: *Menu, owner: g.Owner) !void {
        _ = try g.RenderEffect.new(owner, self, show);
        _ = try g.RenderEffect.new(owner, self, showHere);
    }

    /// Before the view's widgets go.
    pub fn deinit(self: *Menu) void {
        self.signals.disconnectAll();
        c.gtk_widget_unparent(self.popover);
    }

    fn of(data: ?*anyopaque) *Menu {
        return @ptrCast(@alignCast(data.?));
    }

    fn show(self: *Menu) anyerror!void {
        const t = &self.app.tools;
        const menu = try t.menu.get();
        const mine = if (menu) |open| open.pane == self.index else false;
        if (!mine) {
            self.serial = null;
            c.gtk_popover_popdown(@ptrCast(self.popover));
            return;
        }
        const open = menu.?;
        if (self.serial != null and self.serial.? == open.serial) return;
        self.serial = open.serial;
        var buf: [64]u8 = undefined;
        c.gtk_label_set_text(@ptrCast(self.coords), coordinates(&buf, open.lat, open.lon, true).ptr);

        while (c.gtk_widget_get_first_child(self.list)) |child| c.gtk_box_remove(@ptrCast(self.list), child);
        var items_buf: [tools.max_items]tools.Item = undefined;
        const offline = try self.app.prefs.offline_only.getUntracked();
        const measuring = (try t.measure.getUntracked()).on;
        var group: ?u8 = null;
        for (tools.items(open.target, offline, measuring, &items_buf)) |item| {
            if (group != null and group.? != item.group) ui.append(self.list, ui.widget(c.gtk_separator_new(c.GTK_ORIENTATION_HORIZONTAL)));
            group = item.group;
            const btn = ui.widget(c.gtk_button_new());
            ui.addClass(btn, "item");
            const inner = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
            ui.append(inner, ui.label(item.label, null));
            if (!item.enabled()) {
                // Why not, in words on the item itself: no pointer needed to read it.
                const why = ui.label(item.reason, "why");
                wrapped(why);
                ui.append(inner, why);
                c.gtk_widget_set_sensitive(btn, 0);
            }
            c.gtk_button_set_child(@ptrCast(btn), inner);
            c.g_object_set_data(@ptrCast(btn), "zk-command", @ptrFromInt(@as(usize, @backingInt(item.command)) + 1));
            ui.connect(btn, "clicked", onItem, self);
            ui.append(self.list, btn);
        }
        const at: c.GdkRectangle = .{ .x = @intFromFloat(@round(open.x)), .y = @intFromFloat(@round(open.y)), .width = 1, .height = 1 };
        c.gtk_popover_set_pointing_to(@ptrCast(self.popover), &at);
        c.gtk_popover_popup(@ptrCast(self.popover));
    }

    fn showHere(self: *Menu) anyerror!void {
        const t = &self.app.tools;
        const menu = try t.menu.get() orelse return;
        if (menu.pane != self.index) return;
        hereText(self.here, try t.here.get());
    }

    fn onItem(button: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const command: tools.Command = @fromBackingInt(@intCast(@intFromPtr(c.g_object_get_data(@ptrCast(button), "zk-command")) - 1));
        const t = &self.app.tools;
        if (command == .copy_coordinates) {
            const menu = (t.menu.getUntracked() catch null) orelse return;
            var buf: [64]u8 = undefined;
            c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(self.area), coordinates(&buf, menu.lat, menu.lon, false).ptr);
        }
        ui.report(t.act(command));
    }

    /// Esc or a click elsewhere. The click is the menu's and goes no further.
    fn onClosed(_: ?*c.GtkPopover, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const shown = self.serial orelse return;
        const menu = (self.app.tools.menu.getUntracked() catch null) orelse return;
        if (menu.pane == self.index and menu.serial == shown) ui.report(self.app.tools.closeMenu());
    }
};

// ---------------------------------------------------------------------------

/// The card for a dropped pin: where it is at once, what is there when known,
/// and the pin's name and note, which are the user's to write.
pub const PinCard = struct {
    pub const width = 300;

    app: *App,
    window: *c.GtkWidget,
    root: *c.GtkWidget,
    name: *c.GtkWidget,
    kind: *c.GtkWidget,
    coords: *c.GtkWidget,
    here: *c.GtkWidget,
    retry: *c.GtkWidget,
    note: *c.GtkWidget,
    save: *c.GtkWidget,
    move: *c.GtkWidget,
    remove: *c.GtkWidget,
    copy: *c.GtkWidget,
    to: *c.GtkWidget,
    from: *c.GtkWidget,
    hint: *c.GtkWidget,
    /// The pin whose name and note are in the boxes: they are filled when the
    /// card changes pin, and after that only the user writes in them.
    shown: ?u32 = null,
    filling: bool = false,
    keeper: guides_ui.Keeper = undefined,

    fn subject(ctx: *anyopaque) anyerror!guides_mod.Subject {
        const self: *PinCard = @ptrCast(@alignCast(ctx));
        const card = try self.app.tools.card.get() orelse return .none;
        return .{ .pin = card.id };
    }

    pub fn build(self: *PinCard, app: *App, window: *c.GtkWidget) void {
        self.* = .{
            .app = app,
            .window = window,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 3),
            .name = ui.widget(c.gtk_entry_new()),
            .kind = ui.label("", "kind"),
            .coords = ui.label("", "body"),
            .here = ui.label("", "body"),
            .retry = ui.widget(c.gtk_button_new_with_label("Retry")),
            .note = ui.widget(c.gtk_entry_new()),
            .save = ui.widget(c.gtk_button_new_with_label("Save")),
            .move = ui.widget(c.gtk_button_new_with_label("Move")),
            .remove = ui.widget(c.gtk_button_new_with_label("Remove")),
            .copy = ui.widget(c.gtk_button_new_with_label("Copy Coordinates")),
            .to = ui.widget(c.gtk_button_new_with_label("Directions To")),
            .from = ui.widget(c.gtk_button_new_with_label("Directions From")),
            .hint = ui.label("", "world-note"),
        };
        const root = self.root;
        ui.addClass(root, "card");
        ui.addClass(root, "details");
        ui.addClass(root, "world-card");
        ui.addClass(root, "pin-card");
        c.gtk_widget_set_halign(root, c.GTK_ALIGN_START);
        c.gtk_widget_set_valign(root, c.GTK_ALIGN_START);
        c.gtk_widget_set_size_request(root, width + 24, -1);
        c.gtk_widget_set_hexpand(root, 0);
        c.gtk_widget_set_visible(root, 0);

        const head = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
        c.gtk_entry_set_placeholder_text(@ptrCast(self.name), "Name this pin");
        ui.limitBytes(self.name, 80);
        c.gtk_widget_set_hexpand(self.name, 1);
        ui.addClass(self.name, "pin-name");
        ui.a11yName(self.name, "Pin name");
        ui.connect(self.name, "changed", onName, self);
        ui.append(head, self.name);
        const close = ui.widget(c.gtk_button_new_with_label("\u{2715}"));
        ui.addClass(close, "close");
        c.gtk_widget_set_valign(close, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_tooltip_text(close, "Close (Esc)");
        ui.a11yName(close, "Close pin details");
        ui.connect(close, "clicked", onClose, self);
        ui.append(head, close);
        ui.append(root, head);
        ui.append(root, self.kind);

        const first = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.addClass(first, "actions");
        ui.addClass(first, "world-actions");
        c.gtk_box_set_homogeneous(@ptrCast(first), 1);
        ui.addClass(self.save, "save");
        ui.connect(self.save, "clicked", onSave, self);
        c.gtk_widget_set_tooltip_text(self.move, "Then click the map where the pin should go, or drag the pin");
        ui.connect(self.move, "clicked", onMove, self);
        c.gtk_widget_set_tooltip_text(self.remove, "Take this pin off the map. It can be put back.");
        ui.connect(self.remove, "clicked", onRemove, self);
        ui.append(first, self.save);
        ui.append(first, self.move);
        ui.append(first, self.remove);
        ui.append(root, first);
        self.keeper.build(app, self, subject);
        ui.append(root, self.keeper.root);
        const second = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.addClass(second, "actions");
        ui.addClass(second, "world-actions");
        c.gtk_widget_set_tooltip_text(self.copy, "Copy latitude and longitude to the clipboard");
        c.gtk_widget_set_hexpand(self.copy, 1);
        ui.connect(self.copy, "clicked", onCopy, self);
        ui.append(second, self.copy);
        ui.append(root, second);
        const third = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.addClass(third, "actions");
        ui.addClass(third, "world-actions");
        c.gtk_box_set_homogeneous(@ptrCast(third), 1);
        c.gtk_widget_set_tooltip_text(self.to, "Make this pin the last visit of the trip");
        c.gtk_widget_set_tooltip_text(self.from, "Make this pin the first visit of the trip");
        ui.connect(self.to, "clicked", onDirectionsTo, self);
        ui.connect(self.from, "clicked", onDirectionsFrom, self);
        ui.append(third, self.to);
        ui.append(third, self.from);
        ui.append(root, third);
        wrapped(self.hint);
        ui.append(root, self.hint);

        ui.append(root, ui.label("WHERE", "section"));
        c.gtk_label_set_selectable(@ptrCast(self.coords), 1);
        ui.append(root, self.coords);
        const here_row = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        wrapped(self.here);
        c.gtk_label_set_selectable(@ptrCast(self.here), 1);
        ui.append(here_row, self.here);
        ui.addClass(self.retry, "world-tool");
        c.gtk_widget_set_valign(self.retry, c.GTK_ALIGN_CENTER);
        ui.connect(self.retry, "clicked", onRetry, self);
        ui.append(here_row, self.retry);
        ui.append(root, here_row);

        ui.append(root, ui.label("NOTE", "section"));
        c.gtk_entry_set_placeholder_text(@ptrCast(self.note), "Add a note");
        ui.limitBytes(self.note, 200);
        ui.a11yName(self.note, "Pin note");
        ui.connect(self.note, "changed", onNote, self);
        ui.append(root, self.note);
    }

    pub fn watch(self: *PinCard) !void {
        const owner = self.app.owner;
        _ = try g.RenderEffect.new(owner, self, show);
        _ = try g.RenderEffect.new(owner, self, showHere);
        try self.keeper.watch(owner);
    }

    fn of(data: ?*anyopaque) *PinCard {
        return @ptrCast(@alignCast(data.?));
    }

    fn open(self: *PinCard) ?tools.PinCard {
        return self.app.tools.card.getUntracked() catch null;
    }

    fn show(self: *PinCard) anyerror!void {
        const t = &self.app.tools;
        const card = try t.card.get();
        c.gtk_widget_set_visible(self.root, @intFromBool(card != null));
        const on = card orelse {
            self.shown = null;
            return;
        };
        var guard = try t.pins.read();
        defer guard.deinit();
        const pin = for (guard.value.list.slice()) |*p| {
            if (p.id == on.id) break p;
        } else return;
        if (self.shown == null or self.shown.? != pin.id) {
            // A different pin: its own name and note go in the boxes.
            self.shown = pin.id;
            self.filling = true;
            defer self.filling = false;
            var name_z: [81]u8 = undefined;
            var note_z: [201]u8 = undefined;
            c.gtk_editable_set_text(@ptrCast(self.name), pin.name.z(&name_z));
            c.gtk_editable_set_text(@ptrCast(self.note), pin.note.z(&note_z));
        }
        const saving = try self.app.saving.get();
        const in_file = pin.id < (try self.app.in_file.get()).pins;
        // A pin that came with a guide is kept for the guide, not yet for itself.
        const own = pin.saved and !pin.brought;
        ui.setText(self.kind, if (!pin.saved) "Temporary pin \u{00B7} not saved" else if (pin.brought) "Came with a guide \u{00B7} leaves with it unless saved" else saving.keptWords(in_file, "Saved pin"));
        c.gtk_label_set_wrap(@ptrCast(self.kind), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.kind), 10);
        c.gtk_widget_set_halign(self.kind, c.GTK_ALIGN_FILL);
        var buf: [64]u8 = undefined;
        c.gtk_label_set_text(@ptrCast(self.coords), coordinates(&buf, pin.lat, pin.lon, true).ptr);
        c.gtk_button_set_label(@ptrCast(self.save), if (own) saving.savedLabel(in_file) else "\u{2606} Save");
        c.gtk_widget_set_tooltip_text(self.save, if (!own) "Keep this pin on this computer" else saving.tip(in_file, "Stop keeping this pin between runs"));
        if (own) c.gtk_widget_add_css_class(self.save, "saved") else c.gtk_widget_remove_css_class(self.save, "saved");
        c.gtk_button_set_label(@ptrCast(self.move), if (on.moving) "Cancel Move" else "Move");
        c.gtk_button_set_label(@ptrCast(self.remove), if (on.confirm) "Confirm" else "Remove");
        if (on.confirm) c.gtk_widget_add_css_class(self.remove, "danger") else c.gtk_widget_remove_css_class(self.remove, "danger");
        var said: [160]u8 = undefined;
        var what: [64]u8 = undefined;
        const uses = try self.app.guides.usesOf(.{ .kind = .pin, .id = pin.id });
        const hint: [:0]const u8 = if (on.moving)
            "Click the map where the pin should go."
        else if (on.confirm)
            std.fmt.bufPrintSentinel(&said, "This pin is {s}. Removing it takes it out of there too. Press Confirm to remove it, or Esc to keep it.", .{inWords(uses, &what)}, 0) catch "Removing this pin takes it out of Home, Work and guides too."
        else
            "";
        ui.setText(self.hint, hint);
        c.gtk_label_set_wrap(@ptrCast(self.hint), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.hint), 10);
        c.gtk_label_set_xalign(@ptrCast(self.hint), 0);
        c.gtk_widget_set_visible(self.hint, @intFromBool(hint.len != 0));
    }

    /// "Home and in 2 guides": where a pin is kept, for a sentence.
    fn inWords(uses: guides_mod.Uses, buf: []u8) []const u8 {
        var count: [32]u8 = undefined;
        const guides: []const u8 = if (uses.guides == 0) "" else std.fmt.bufPrint(&count, "in {d} {s}", .{ uses.guides, if (uses.guides == 1) "guide" else "guides" }) catch "in guides";
        const spot: []const u8 = if (uses.home and uses.work) "Home and Work" else if (uses.home) "Home" else if (uses.work) "Work" else "";
        return std.fmt.bufPrint(buf, "{s}{s}{s}", .{ spot, if (spot.len != 0 and guides.len != 0) " and " else "", guides }) catch "kept elsewhere";
    }

    fn showHere(self: *PinCard) anyerror!void {
        const here = try self.app.tools.pin_here.get();
        hereText(self.here, here);
        c.gtk_widget_set_visible(self.retry, @intFromBool(here == .unavailable));
    }

    fn onClose(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.tools.closeCard());
    }

    fn onName(_: ?*c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.filling) return;
        const card = self.open() orelse return;
        ui.report(self.app.tools.rename(card.id, std.mem.span(c.gtk_editable_get_text(@ptrCast(self.name)))));
    }

    fn onNote(_: ?*c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.filling) return;
        const card = self.open() orelse return;
        ui.report(self.app.tools.setNote(card.id, std.mem.span(c.gtk_editable_get_text(@ptrCast(self.note)))));
    }

    fn onSave(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const card = self.open() orelse return;
        const pin = (self.app.tools.pinById(card.id) catch null) orelse return;
        ui.report(self.app.tools.setSaved(card.id, !pin.saved or pin.brought));
    }

    fn onMove(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const card = self.open() orelse return;
        ui.report(self.app.tools.setMoving(!card.moving));
    }

    fn onRemove(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const card = self.open() orelse return;
        ui.report(self.app.tools.askRemove(card.id));
    }

    fn onDirectionsTo(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        of(data).directions(.end);
    }

    fn onDirectionsFrom(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        of(data).directions(.start);
    }

    fn directions(self: *PinCard, end: @import("../trips/trip.zig").Trips.End) void {
        const card = self.open() orelse return;
        const pin = (self.app.tools.pinById(card.id) catch null) orelse return;
        ui.report(self.app.directions(end, pin.lat, pin.lon, pin.title()));
    }

    fn onCopy(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const card = self.open() orelse return;
        const pin = (self.app.tools.pinById(card.id) catch null) orelse return;
        var buf: [64]u8 = undefined;
        c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(self.window), coordinates(&buf, pin.lat, pin.lon, false).ptr);
        ui.report(self.app.tools.tell(.copied));
    }

    fn onRetry(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.tools.retryAddress());
    }
};

// ---------------------------------------------------------------------------

/// Shown over the map while measuring: the total, and the ways out.
pub const MeasureBar = struct {
    app: *App,
    root: *c.GtkWidget,
    total: *c.GtkWidget,
    detail: *c.GtkWidget,
    undo: *c.GtkWidget,
    clear: *c.GtkWidget,

    pub fn build(self: *MeasureBar, app: *App) void {
        self.* = .{
            .app = app,
            .root = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 10),
            .total = ui.label("", "measure-total"),
            .detail = ui.label("", "measure-detail"),
            .undo = ui.widget(c.gtk_button_new_with_label("Undo")),
            .clear = ui.widget(c.gtk_button_new_with_label("Clear")),
        };
        const root = self.root;
        ui.addClass(root, "card");
        ui.addClass(root, "measure-bar");
        // Along the bottom: the top of a narrow map is taken by the card and the zoom buttons.
        c.gtk_widget_set_halign(root, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_valign(root, c.GTK_ALIGN_END);
        c.gtk_widget_set_visible(root, 0);
        const words = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
        ui.append(words, self.total);
        ui.append(words, self.detail);
        ui.append(root, words);
        c.gtk_widget_set_tooltip_text(self.undo, "Take back the last point");
        ui.connect(self.undo, "clicked", onUndo, self);
        ui.append(root, self.undo);
        c.gtk_widget_set_tooltip_text(self.clear, "Take away every point and start again");
        ui.connect(self.clear, "clicked", onClear, self);
        ui.append(root, self.clear);
        const done = ui.widget(c.gtk_button_new_with_label("Done"));
        c.gtk_widget_set_tooltip_text(done, "Stop measuring (Esc)");
        ui.addClass(done, "suggested-action");
        ui.connect(done, "clicked", onDone, self);
        ui.append(root, done);
    }

    pub fn watch(self: *MeasureBar) !void {
        _ = try g.RenderEffect.new(self.app.owner, self, show);
    }

    fn of(data: ?*anyopaque) *MeasureBar {
        return @ptrCast(@alignCast(data.?));
    }

    fn show(self: *MeasureBar) anyerror!void {
        const m = try self.app.tools.measure.get();
        const units = try self.app.prefs.units.get();
        c.gtk_widget_set_visible(self.root, @intFromBool(m.on));
        if (!m.on) return;
        var buf: [48]u8 = undefined;
        if (m.len < 2) {
            ui.setText(self.total, "Measure distance");
            ui.setText(self.detail, if (m.len == 0) "Click the map to set the first point." else "Click the next point.");
        } else {
            ui.setText(self.total, tools.length(&buf, m.total(), units));
            var last: [48]u8 = undefined;
            if (m.len == 2)
                ui.setText(self.detail, "2 points \u{00B7} click to add more")
            else
                ui.setTextFmt(self.detail, "{d} points \u{00B7} last leg {s}", .{ m.len, tools.length(&last, m.leg(m.len - 1), units) });
        }
        c.gtk_widget_set_sensitive(self.undo, @intFromBool(m.len != 0));
        c.gtk_widget_set_sensitive(self.clear, @intFromBool(m.len != 0));
    }

    fn onUndo(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.tools.undoPoint());
    }

    fn onClear(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.tools.clearMeasure());
    }

    fn onDone(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.tools.endMeasure());
    }
};

// ---------------------------------------------------------------------------

/// A short word after something was done, at the foot of the map, with Undo
/// where that can be undone. It goes by itself.
pub const Toast = struct {
    app: *App,
    root: *c.GtkWidget,
    text: *c.GtkWidget,
    undo: *c.GtkWidget,
    timer: c.guint = 0,

    pub fn build(self: *Toast, app: *App) void {
        self.* = .{
            .app = app,
            .root = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8),
            .text = ui.label("", null),
            .undo = ui.widget(c.gtk_button_new_with_label("Undo")),
        };
        ui.addClass(self.root, "card");
        ui.addClass(self.root, "map-notice");
        ui.addClass(self.root, "tool-toast");
        c.gtk_widget_set_halign(self.root, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_valign(self.root, c.GTK_ALIGN_END);
        c.gtk_widget_set_visible(self.root, 0);
        c.gtk_label_set_wrap(@ptrCast(self.text), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.text), 46);
        ui.append(self.root, self.text);
        ui.addClass(self.undo, "flat");
        ui.connect(self.undo, "clicked", onUndo, self);
        ui.append(self.root, self.undo);
    }

    pub fn watch(self: *Toast) !void {
        _ = try g.RenderEffect.new(self.app.owner, self, show);
    }

    /// Stops the timer. Call before the app's signals are disposed.
    pub fn deinit(self: *Toast) void {
        if (self.timer != 0) _ = c.g_source_remove(self.timer);
        self.timer = 0;
    }

    fn of(data: ?*anyopaque) *Toast {
        return @ptrCast(@alignCast(data.?));
    }

    fn show(self: *Toast) anyerror!void {
        const toast = try self.app.tools.toast.get();
        c.gtk_widget_set_visible(self.root, @intFromBool(toast != null));
        if (self.timer != 0) _ = c.g_source_remove(self.timer);
        self.timer = 0;
        const said = toast orelse return;
        ui.setText(self.text, switch (said.kind) {
            .pin_removed => "Pin removed.",
            .pin_restored => "Pin put back.",
            .pin_stays => "This pin is kept: it is Home, Work or in a guide. Take it out there, or remove the pin.",
            .search_near => "The map is centred here. Type what to look for nearby: bakery, pharmacy, fuel\u{2026}",
            .pins_full => "The map holds 64 dropped pins. Remove one to drop another.",
            .points_full => "A measured line holds 32 points.",
            .copied => "\u{2713} Coordinates copied",
        });
        c.gtk_widget_set_visible(self.undo, @intFromBool(said.kind == .pin_removed));
        const ms: c.guint = switch (said.kind) {
            .pin_removed, .search_near => 9000,
            .pins_full, .points_full, .pin_stays => 6000,
            .pin_restored, .copied => 2200,
        };
        self.timer = c.g_timeout_add(ms, onDone, self);
    }

    fn onUndo(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.tools.undo());
    }

    /// A timer is an input like any other: it only writes the signal.
    fn onDone(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        self.timer = 0;
        ui.report(self.app.tools.hush());
        return 0;
    }
};
