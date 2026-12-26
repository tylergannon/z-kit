//! The widgets for what the user does to a point by hand (`tools.zig`): the
//! menu opened there, the card for a dropped pin, the bar shown while
//! measuring, and the short notice with Undo.
//!
//! The generated views read typed projections of Tools and send typed actions.

const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const state = @import("../state.zig");
const guides_ui = @import("../guides/guides_ui.zig");
const guides_mod = @import("../guides/guides.zig");
const ui = @import("../ui.zig");
const tools = @import("tools.zig");
const App = state.App;
const Embedded = @import("../zui_embed.zig").Embedded;
const native = @import("z_kit").native;
const zui = @import("zui_rt");
const PinView = @import("points/PinCard.zui");
const MeasureView = @import("points/MeasureBar.zui");
const ToastView = @import("points/Toast.zui");

extern fn zv_gtk_widget(*anyopaque, native.sdk.Ref) ?*c.GtkWidget;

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

// Shell positions these containers over its native map. The content belongs
// to a Document and stays at the same address when the card changes panes.
fn overlayBox(horizontal: c.GtkAlign, vertical: c.GtkAlign) *c.GtkWidget {
    const root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
    c.gtk_widget_set_halign(root, horizontal);
    c.gtk_widget_set_valign(root, vertical);
    return root;
}

fn widgetById(embedded: *Embedded, id: []const u8) !*c.GtkWidget {
    const node = embedded.doc.getElementById(id) orelse return error.MissingPointToolNode;
    return zv_gtk_widget(embedded.host.?, node.nativeRef()) orelse error.MissingPointToolWidget;
}

const AppAction = struct { app: *App };

/// The card for the dropped pin selected in either map.
pub const PinCard = struct {
    pub const width = 300;

    app: *App,
    window: *c.GtkWidget,
    root: *c.GtkWidget,
    embedded: Embedded = .{},
    keeper: guides_ui.Keeper = undefined,

    pub fn build(self: *PinCard, app: *App, window: *c.GtkWidget) void {
        self.* = .{
            .app = app,
            .window = window,
            .root = overlayBox(c.GTK_ALIGN_START, c.GTK_ALIGN_START),
        };
    }

    pub fn watch(self: *PinCard) !void {
        const owner = try self.app.owner.child();
        errdefer owner.deinit();
        const root = try self.embedded.open(self.app, PinView, .{
            .pin = try g.Memo(?PinView.View).new(owner, self.app, view),
            .edit = try g.Memo(PinView.Edit).newWithCompare(owner, self.app, edit, samePin),
            .address = try g.Memo(PinView.Address).new(owner, self.app.tools.pin_here, address),
            .action = try zui.Callback(PinView.Action).init(owner, PinAction{ .card = self }, act),
        });
        errdefer self.embedded.close();
        try self.embedded.owner.onCleanup(owner, g.Owner.deinit);

        // Bridge the existing guide widget and GTK entry/row features while
        // these capabilities are unavailable in the Document vocabulary.
        ui.limitBytes(try widgetById(&self.embedded, "pin-name"), 80);
        ui.limitBytes(try widgetById(&self.embedded, "pin-note"), 200);
        for ([_][]const u8{ "pin-kind", "pin-hint", "pin-address" }) |id| {
            c.gtk_label_set_max_width_chars(@ptrCast(try widgetById(&self.embedded, id)), 10);
        }
        for ([_][]const u8{ "pin-actions", "pin-directions" }) |id| {
            c.gtk_box_set_homogeneous(@ptrCast(try widgetById(&self.embedded, id)), 1);
        }
        const slot = try widgetById(&self.embedded, "pin-keeper");
        self.keeper.build(self.app, self, subject);
        ui.append(slot, self.keeper.root);
        try self.keeper.watch(self.embedded.owner);
        ui.append(self.root, root);
    }

    fn subject(ctx: *anyopaque) anyerror!guides_mod.Subject {
        const self: *PinCard = @ptrCast(@alignCast(ctx));
        const card = try self.app.tools.card.get() orelse return .none;
        return .{ .pin = card.id };
    }

    fn view(app: *App) !?PinView.View {
        const card = try app.tools.card.get() orelse return null;
        var pins = try app.tools.pins.read();
        defer pins.deinit();
        const pin = for (pins.value.list.slice()) |*pin| {
            if (pin.id == card.id) break pin;
        } else return null;
        const saving = try app.saving.now.get();
        const in_file = pin.id < (try app.saving.in_file.get()).pins;
        const uses = try app.guides.usesOf(.{ .kind = .pin, .id = pin.id });
        return .{
            .lat = pin.lat,
            .lon = pin.lon,
            .status = if (!pin.saved) .temporary else if (pin.brought) .brought else if (in_file or saving == .fine) .saved else if (saving.locks()) .locked else .pending,
            .moving = card.moving,
            .confirm = card.confirm,
            .home = uses.home,
            .work = uses.work,
            .guides = uses.guides,
        };
    }

    fn edit(app: *App) !PinView.Edit {
        const card = try app.tools.card.get() orelse return .{};
        var pins = try app.tools.pins.read();
        defer pins.deinit();
        const pin = for (pins.value.list.slice()) |*pin| {
            if (pin.id == card.id) break pin;
        } else return .{};
        var fields: PinView.Edit = .{ .id = pin.id };
        @memcpy(fields.name[0..pin.name.len], pin.name.text());
        @memcpy(fields.note[0..pin.note.len], pin.note.text());
        return fields;
    }

    // Preserve what the user is typing, including spaces that the model trims.
    // A different pin seeds its own name and note.
    fn samePin(old: PinView.Edit, new: PinView.Edit) bool {
        return old.id == new.id;
    }

    fn address(source: @FieldType(tools.Tools, "pin_here")) !PinView.Address {
        return switch (try source.get()) {
            .ready => |value| ready: {
                var words: [161]u8 = @splat(0);
                @memcpy(words[0..value.len], value.text());
                break :ready .{ .ready = words };
            },
            inline else => |_, tag| @unionInit(PinView.Address, @tagName(tag), {}),
        };
    }

    const PinAction = struct { card: *PinCard };

    fn act(context: PinAction, action: PinView.Action) !void {
        ui.report(context.card.apply(action));
    }

    fn apply(self: *PinCard, action: PinView.Action) !void {
        const model = &self.app.tools;
        const card = try model.card.getUntracked() orelse return;
        switch (action) {
            .close => try model.closeCard(),
            .name => |name| try model.rename(card.id, name),
            .note => |note| try model.setNote(card.id, note),
            .move => try model.setMoving(!card.moving),
            .remove => try model.askRemove(card.id),
            .retry => try model.retryAddress(),
            .save, .copy, .to, .from => {
                const pin = (try model.pinById(card.id)) orelse return;
                switch (action) {
                    .save => try model.setSaved(card.id, !pin.saved or pin.brought),
                    .copy => {
                        var buf: [64]u8 = undefined;
                        c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(self.window), coordinates(&buf, pin.lat, pin.lon, false).ptr);
                        try model.tell(.copied);
                    },
                    .to => try self.app.directions(.end, pin.lat, pin.lon, pin.title()),
                    .from => try self.app.directions(.start, pin.lat, pin.lon, pin.title()),
                    else => unreachable,
                }
            },
        }
    }
};

/// Shown over the map while measuring: the total, and the ways out.
pub const MeasureBar = struct {
    app: *App,
    root: *c.GtkWidget,
    embedded: Embedded = .{},

    pub fn build(self: *MeasureBar, app: *App) void {
        self.* = .{ .app = app, .root = overlayBox(c.GTK_ALIGN_CENTER, c.GTK_ALIGN_END) };
    }

    pub fn watch(self: *MeasureBar) !void {
        const owner = try self.app.owner.child();
        errdefer owner.deinit();
        const root = try self.embedded.open(self.app, MeasureView, .{
            .measure = try g.Memo(MeasureView.Measurement).new(owner, self.app, measure),
            .action = try zui.Callback(MeasureView.Action).init(owner, AppAction{ .app = self.app }, act),
        });
        errdefer self.embedded.close();
        try self.embedded.owner.onCleanup(owner, g.Owner.deinit);
        ui.append(self.root, root);
    }

    fn measure(app: *App) !MeasureView.Measurement {
        const m = try app.tools.measure.get();
        var result: MeasureView.Measurement = .{ .on = m.on, .count = m.len };
        if (!m.on or m.len < 2) return result;
        const units = try app.prefs.units.get();
        _ = tools.length(result.total[0..47], m.total(), units);
        if (m.len > 2) _ = tools.length(result.last[0..47], m.leg(m.len - 1), units);
        return result;
    }

    fn act(context: AppAction, action: MeasureView.Action) !void {
        const app = context.app;
        ui.report(switch (action) {
            .undo => app.tools.undoPoint(),
            .clear => app.tools.clearMeasure(),
            .done => app.tools.endMeasure(),
        });
    }
};

/// A short word after something was done, at the foot of the map, with Undo.
pub const Toast = struct {
    app: *App,
    root: *c.GtkWidget,
    embedded: Embedded = .{},
    timer: c.guint = 0,

    pub fn build(self: *Toast, app: *App) void {
        self.* = .{ .app = app, .root = overlayBox(c.GTK_ALIGN_CENTER, c.GTK_ALIGN_END) };
    }

    pub fn watch(self: *Toast) !void {
        const owner = try self.app.owner.child();
        errdefer owner.deinit();
        const root = try self.embedded.open(self.app, ToastView, .{
            .notice = try g.Memo(?ToastView.Kind).new(owner, self.app.tools.toast.split()[0], notice),
            .undo = try zui.Callback(void).init(owner, AppAction{ .app = self.app }, undo),
        });
        errdefer self.embedded.close();
        try self.embedded.owner.onCleanup(owner, g.Owner.deinit);
        try self.embedded.owner.onCleanup(self, cancelTimer);
        c.gtk_label_set_max_width_chars(@ptrCast(try widgetById(&self.embedded, "notice-text")), 46);
        _ = try g.RenderEffect.new(self.embedded.owner, self, schedule);
        ui.append(self.root, root);
    }

    pub fn deinit(self: *Toast) void {
        self.embedded.close();
    }

    fn notice(source: g.ReadSignal(?tools.Toast)) !?ToastView.Kind {
        const toast = try source.get() orelse return null;
        return switch (toast.kind) {
            inline else => |kind| @field(ToastView.Kind, @tagName(kind)),
        };
    }

    fn undo(context: AppAction, _: void) !void {
        ui.report(context.app.tools.undo());
    }

    fn cancelTimer(self: *Toast) void {
        if (self.timer != 0) _ = c.g_source_remove(self.timer);
        self.timer = 0;
    }

    fn schedule(self: *Toast) !void {
        const toast = try self.app.tools.toast.get();
        self.cancelTimer();
        const said = toast orelse return;
        const ms: c.guint = switch (said.kind) {
            .pin_removed, .search_near => 9000,
            .pins_full, .points_full, .pin_stays => 6000,
            .pin_restored, .copied => 2200,
        };
        self.timer = c.g_timeout_add(ms, expire, self);
    }

    fn expire(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Toast = @ptrCast(@alignCast(data.?));
        self.timer = 0;
        ui.report(self.app.tools.hush());
        return 0;
    }
};
