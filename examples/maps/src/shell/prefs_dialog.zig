//! The Preferences window (Ctrl+,). Each control writes one preference signal;
//! effects in the dialog's own owner set what the controls show, so a change
//! made anywhere else (the Map Style menu, say) shows here too. Closing the
//! window disposes that owner.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const prefs = @import("../prefs.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const areas_mod = @import("../offline/areas.zig");
const App = state.App;
const Prefs = prefs.Prefs;

pub const PrefsDialog = struct {
    app: *App,
    parent: *c.GtkWidget,
    /// Null while the dialog is closed.
    window: ?*c.GtkWidget = null,
    owner: g.Owner = undefined,
    theme: *c.GtkWidget = undefined,
    style: *c.GtkWidget = undefined,
    units: *c.GtkWidget = undefined,
    wheel: *c.GtkWidget = undefined,
    calm: *c.GtkWidget = undefined,
    calm_note: *c.GtkWidget = undefined,
    offline: *c.GtkWidget = undefined,
    cap: *c.GtkWidget = undefined,
    usage: *c.GtkWidget = undefined,
    clear: *c.GtkWidget = undefined,
    /// Backs out of clearing the cache. There only while the question is asked.
    keep: *c.GtkWidget = undefined,
    /// Clear Cache was pressed once: the row asks, and says what is spared.
    armed: g.RwSignal(bool) = undefined,
    areas_note: *c.GtkWidget = undefined,
    manage: *c.GtkWidget = undefined,
    /// One wait, started when map pictures arrive, before asking the cache how
    /// full it is: a burst of arrivals is measured once.
    timer: c.guint = 0,

    const Service = struct { name: [*:0]const u8, what: [*:0]const u8 };
    /// Everything this app can contact, and what for. There is nothing else.
    const services = [_]Service{
        .{ .name = "OpenFreeMap", .what = "Map tiles, from tiles.openfreemap.org. No key, no account." },
        .{ .name = "OpenStreetMap", .what = "The map data itself. \u{00A9} OpenStreetMap contributors, ODbL." },
        .{ .name = "OpenMapTiles", .what = "The layout of the tiles. \u{00A9} OpenMapTiles, CC-BY." },
        .{ .name = "Photon", .what = "Place search, at photon.komoot.io. Sent: the text you type once you pause, with the middle of the map so nearby places come first, and the part of the map on show when you search for a kind of place or press Search This Area. Also the address of a point: sent then is the point you right-click, drop a pin on, or the place whose name you click. No key, no account." },
        .{ .name = "Overpass", .what = "A place's hours, phone and website, at overpass-api.de. Sent: the OpenStreetMap number of the place whose card you open. No key, no account." },
        .{ .name = "OSRM", .what = "Directions for a trip with a visit outside downtown Portland, from three routing servers: router.project-osrm.org by car, and routing.openstreetmap.de on foot and by bike. Sent: the latitude and longitude of every visit in the trip, in order, each time the visits or the way of travelling change. Names and notes are not sent. Times come without traffic. A trip that stays in downtown Portland is worked out on this computer and sends nothing. No key, no account." },
    };

    /// `self` must stay at this address for as long as the main window lives.
    pub fn init(app: *App, parent: *c.GtkWidget) PrefsDialog {
        return .{ .app = app, .parent = parent };
    }

    /// Opens the dialog, or brings the open one forward.
    pub fn open(self: *PrefsDialog) !void {
        if (self.window) |window| return c.gtk_window_present(@ptrCast(window));
        const owner = try self.app.owner.child();
        errdefer owner.deinit();
        const window = ui.widget(c.gtk_window_new());
        errdefer c.gtk_window_destroy(@ptrCast(window));
        self.owner = owner;
        self.armed = try .new(owner, false);
        c.gtk_window_set_title(@ptrCast(window), "Preferences");
        c.gtk_window_set_transient_for(@ptrCast(window), @ptrCast(self.parent));
        c.gtk_window_set_default_size(@ptrCast(window), 500, 660);
        c.gtk_window_set_destroy_with_parent(@ptrCast(window), 1);

        const page = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
        ui.addClass(page, "prefs");
        const scroller = ui.widget(c.gtk_scrolled_window_new());
        c.gtk_scrolled_window_set_policy(@ptrCast(scroller), c.GTK_POLICY_NEVER, c.GTK_POLICY_AUTOMATIC);
        c.gtk_scrolled_window_set_child(@ptrCast(scroller), page);
        c.gtk_window_set_child(@ptrCast(window), scroller);

        self.theme = dropDown(prefs.Theme);
        self.style = dropDown(prefs.MapStyle);
        self.units = dropDown(prefs.Units);
        self.wheel = dropDown(prefs.Wheel);
        self.calm = ui.widget(c.gtk_switch_new());
        self.calm_note = ui.label("", "row-note");
        self.offline = ui.widget(c.gtk_switch_new());
        self.cap = ui.widget(c.gtk_spin_button_new_with_range(Prefs.min_cache_mb, Prefs.max_cache_mb, 32));
        self.usage = ui.label("", "row-note");
        self.clear = ui.widget(c.gtk_button_new_with_label("Clear Cache"));
        c.gtk_widget_set_tooltip_text(self.clear, "Removes map you have only looked at. Offline areas are not touched.");
        self.keep = ui.widget(c.gtk_button_new_with_label("Keep"));
        c.gtk_widget_set_visible(self.keep, 0);
        const clearing = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.append(clearing, self.keep);
        ui.append(clearing, self.clear);
        self.areas_note = ui.label("", "row-note");
        self.manage = ui.widget(c.gtk_button_new_with_label("Manage\u{2026}"));

        var rows = group(page, "APPEARANCE");
        row(rows, "Theme", null, self.theme);
        row(rows, "Map style", null, self.style);
        rows = group(page, "MAP");
        row(rows, "Distances", null, self.units);
        row(rows, "Mouse wheel", "A trackpad always moves the map with two fingers and zooms with a pinch.", self.wheel);
        rowWith(rows, "Reduce motion", self.calm_note, self.calm);
        rows = group(page, "OFFLINE AND STORAGE");
        row(rows, "Offline only", "Nothing is fetched from the network. The map shows what is already on this computer.", self.offline);
        row(rows, "Map cache limit (MB)", "Map tiles you have looked at are kept on disk up to this size, oldest dropped first.", self.cap);
        rowWith(rows, "Map cache", self.usage, clearing);
        rowWith(rows, "Offline areas", self.areas_note, self.manage);
        rows = group(page, "OPEN DATA SERVICES");
        for (services) |service| {
            const line = ui.box(c.GTK_ORIENTATION_VERTICAL, 2);
            ui.addClass(line, "row");
            ui.append(line, startLabel(service.name, "service"));
            ui.append(line, startLabel(service.what, "row-note"));
            ui.append(rows, line);
        }
        const promise = startLabel("No account, no tracking, no advertising. With Offline only on, none of these is contacted.", "row-note");
        c.gtk_widget_set_margin_top(promise, 8);
        ui.append(page, promise);

        ui.connect(self.theme, "notify::selected", onTheme, self);
        ui.connect(self.style, "notify::selected", onStyle, self);
        ui.connect(self.units, "notify::selected", onUnits, self);
        ui.connect(self.wheel, "notify::selected", onWheel, self);
        ui.connect(self.calm, "notify::active", onCalm, self);
        ui.connect(self.offline, "notify::active", onOffline, self);
        ui.connect(self.cap, "value-changed", onCap, self);
        ui.connect(self.clear, "clicked", onClear, self);
        ui.connect(self.keep, "clicked", onKeep, self);
        ui.connect(self.manage, "clicked", onManage, self);
        ui.connect(window, "close-request", onCloseRequest, self);
        const keys = c.gtk_event_controller_key_new();
        ui.connect(keys, "key-pressed", onKey, self);
        c.gtk_widget_add_controller(window, keys);

        self.window = window;
        errdefer self.window = null;
        _ = try g.RenderEffect.new(owner, self, showChoices);
        _ = try g.RenderEffect.new(owner, self, showUsage);
        self.dress((self.app.looks.shown.getUntracked() catch prefs.Look{}).dark);
        _ = try g.watch(owner, self, touched, onTouched, false);
        if (self.app.cache.net) |net| ui.report(net.measure());
        c.gtk_window_present(@ptrCast(window));
    }

    /// Closes the dialog if it is open. Safe to call at any time.
    pub fn close(self: *PrefsDialog) void {
        const window = self.window orelse return;
        self.window = null;
        if (self.timer != 0) _ = c.g_source_remove(self.timer);
        self.timer = 0;
        self.owner.deinit();
        c.gtk_window_destroy(@ptrCast(window));
    }

    // ---- building ----

    fn startLabel(words: [*:0]const u8, class: ?[*:0]const u8) *c.GtkWidget {
        const text = ui.label(words, class);
        c.gtk_widget_set_halign(text, c.GTK_ALIGN_FILL);
        c.gtk_label_set_xalign(@ptrCast(text), 0);
        c.gtk_label_set_wrap(@ptrCast(text), 1);
        return text;
    }

    fn group(page: *c.GtkWidget, title: [*:0]const u8) *c.GtkWidget {
        ui.append(page, startLabel(title, "group"));
        const rows = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
        ui.addClass(rows, "rows");
        ui.append(page, rows);
        return rows;
    }

    fn row(rows: *c.GtkWidget, title: [*:0]const u8, note: ?[*:0]const u8, control: *c.GtkWidget) void {
        rowWith(rows, title, if (note) |words| startLabel(words, "row-note") else null, control);
    }

    fn rowWith(rows: *c.GtkWidget, title: [*:0]const u8, note: ?*c.GtkWidget, control: *c.GtkWidget) void {
        const line = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 16);
        ui.addClass(line, "row");
        const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 2);
        c.gtk_widget_set_hexpand(text, 1);
        c.gtk_widget_set_valign(text, c.GTK_ALIGN_CENTER);
        ui.append(text, startLabel(title, "row-title"));
        if (note) |words| {
            c.gtk_widget_set_halign(words, c.GTK_ALIGN_FILL);
            c.gtk_label_set_xalign(@ptrCast(words), 0);
            c.gtk_label_set_wrap(@ptrCast(words), 1);
            ui.append(text, words);
        }
        ui.append(line, text);
        c.gtk_widget_set_valign(control, c.GTK_ALIGN_CENTER);
        ui.append(line, control);
        ui.a11yName(control, title);
        ui.append(rows, line);
    }

    /// A drop-down with one entry per value of an enum, in order, named by its `label`.
    fn dropDown(comptime E: type) *c.GtkWidget {
        const names = comptime blk: {
            const fields = @typeInfo(E).@"enum".field_names;
            var list: [fields.len + 1]?[*:0]const u8 = undefined;
            for (0..fields.len) |i| list[i] = @as(E, @fromBackingInt(@intCast(i))).label().ptr;
            list[fields.len] = null;
            const done = list;
            break :blk done;
        };
        return ui.widget(c.gtk_drop_down_new_from_strings(@ptrCast(&names)));
    }

    fn of(data: ?*anyopaque) *PrefsDialog {
        return @ptrCast(@alignCast(data.?));
    }

    // ---- effects ----

    fn showChoices(self: *PrefsDialog) anyerror!void {
        const p = &self.app.prefs;
        c.gtk_drop_down_set_selected(@ptrCast(self.theme), @backingInt(try p.theme.get()));
        c.gtk_drop_down_set_selected(@ptrCast(self.style), @backingInt(try p.style.get()));
        c.gtk_drop_down_set_selected(@ptrCast(self.units), @backingInt(try p.units.get()));
        c.gtk_drop_down_set_selected(@ptrCast(self.wheel), @backingInt(try p.wheel.get()));
        c.gtk_switch_set_active(@ptrCast(self.calm), @intFromBool(try p.reduced_motion.get()));
        c.gtk_label_set_text(@ptrCast(self.calm_note), if (try p.system_calm.get()) "The map moves without animation. Your desktop already asks for this." else "The map goes straight to where it is sent, with no flying or gliding.");
        c.gtk_switch_set_active(@ptrCast(self.offline), @intFromBool(try p.offline_only.get()));
        c.gtk_spin_button_set_value(@ptrCast(self.cap), @floatFromInt(try p.cache_cap_mb.get()));
    }

    fn showUsage(self: *PrefsDialog) anyerror!void {
        const used = try self.app.cache.used.get();
        const cap = try self.app.prefs.cache_cap_mb.get();
        const limit = try self.app.cache.limit.get();
        const armed = try self.armed.get();
        const areas = &self.app.areas;
        const kept = try areas.totals.get();
        const count = (try areas.list()).len;
        const has_store = self.app.cache.net != null;
        c.gtk_widget_set_sensitive(self.clear, @intFromBool(has_store and used != 0));
        c.gtk_widget_set_sensitive(self.cap, @intFromBool(has_store));
        c.gtk_widget_set_sensitive(self.manage, @intFromBool(has_store or areas.closed == .in_use));
        c.gtk_widget_set_visible(self.keep, @intFromBool(armed));
        c.gtk_button_set_label(@ptrCast(self.clear), if (armed) "Clear Browsed Map" else "Clear Cache");
        if (armed) ui.addClass(self.clear, "destructive-action") else c.gtk_widget_remove_css_class(self.clear, "destructive-action");
        var a: [96]u8 = undefined;
        var b: [32]u8 = undefined;
        ui.setText(self.areas_note, switch (areas.closed) {
            .open => if (count == 0) "None yet. Frame a part of the map to keep it, and the names on it, on this computer." else std.fmt.bufPrint(&a, "{d} {s}, {s}. Kept until you delete them.", .{ count, if (count == 1) "area" else "areas", areas_mod.sizeText(&b, kept.areas) }) catch "",
            .in_use => "Another Maps window is using the map folder, so this one can't show or change offline areas. Close the other, then start Maps again.",
            .none, .broken => "No cache folder is open, so no area can be kept.",
        });
        if (!has_store) return ui.setText(self.usage, if (areas.closed == .in_use) "Another Maps window is using the map folder; this one keeps no map on disk." else "No cache folder is open; the map is not kept on disk.");
        // One way of counting everywhere a size is said: the same as the Offline Areas list.
        var u: [32]u8 = undefined;
        const mb = areas_mod.sizeText(&u, used);
        if (armed) return ui.setTextFmt(self.usage, "Remove the {s} of map you have only looked at? Your offline areas ({s}) are not touched.", .{ mb, areas_mod.sizeText(&b, kept.areas) });
        if (try self.app.cache.problem.get()) {
            // Say the limit that really applies, not the one that was asked for.
            if (limit.refused_mb != null and limit.in_force_mb != 0) return ui.setTextFmt(self.usage, "A limit of {d} MB could not be set; {d} MB still applies. Using {s}.", .{ limit.refused_mb.?, limit.in_force_mb, mb });
            return ui.setTextFmt(self.usage, "The cache could not be changed; the limit is not in force. Using {s}.", .{mb});
        }
        ui.setTextFmt(self.usage, "Using {s} of {d} MB for map you have looked at. Offline areas are kept apart and are not cleared from here.", .{ mb, cap });
    }

    /// Wears the look on show. The main window says when, so that this window
    /// never repaints in a new look before the map has. Safe when closed.
    pub fn dress(self: *PrefsDialog, dark: bool) void {
        const window = self.window orelse return;
        if (dark) c.gtk_widget_add_css_class(window, "dark") else c.gtk_widget_remove_css_class(window, "dark");
    }

    // ---- handlers ----

    fn picked(comptime E: type, drop: ?*c.GtkDropDown) ?E {
        const index = c.gtk_drop_down_get_selected(drop);
        if (index >= @typeInfo(E).@"enum".field_names.len) return null;
        return @fromBackingInt(@intCast(index));
    }

    fn onTheme(drop: ?*c.GtkDropDown, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.window == null) return;
        if (picked(prefs.Theme, drop)) |v| ui.report(Prefs.choose(self.app.prefs.theme, v));
    }

    fn onStyle(drop: ?*c.GtkDropDown, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.window == null) return;
        if (picked(prefs.MapStyle, drop)) |v| ui.report(Prefs.choose(self.app.prefs.style, v));
    }

    fn onUnits(drop: ?*c.GtkDropDown, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.window == null) return;
        if (picked(prefs.Units, drop)) |v| ui.report(Prefs.choose(self.app.prefs.units, v));
    }

    fn onWheel(drop: ?*c.GtkDropDown, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.window == null) return;
        if (picked(prefs.Wheel, drop)) |v| ui.report(Prefs.choose(self.app.prefs.wheel, v));
    }

    fn onCalm(toggle: ?*c.GtkSwitch, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.window == null) return;
        ui.report(Prefs.choose(self.app.prefs.reduced_motion, c.gtk_switch_get_active(toggle) != 0));
    }

    fn onOffline(toggle: ?*c.GtkSwitch, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.window == null) return;
        const on = c.gtk_switch_get_active(toggle) != 0;
        // The store first, here and now; the preference then tells everything else.
        if (self.app.cache.net) |net| ui.report(net.setOffline(on));
        ui.report(Prefs.choose(self.app.prefs.offline_only, on));
    }

    fn onCap(spin: ?*c.GtkSpinButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.window == null) return;
        ui.report(self.app.prefs.setCacheCap(@intCast(@max(0, c.gtk_spin_button_get_value_as_int(spin)))));
    }

    /// The first press asks, saying what goes and what stays; the second clears.
    fn onClear(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.window == null) return;
        const armed = self.armed.getUntracked() catch false;
        ui.report(self.armed.set(!armed));
        if (!armed) return;
        if (self.app.cache.net) |net| ui.report(net.clear());
    }

    fn onKeep(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.window == null) return;
        ui.report(self.armed.set(false));
    }

    fn onManage(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.window == null) return;
        ui.report(self.app.areas.openPanel());
        self.close();
    }

    fn touched(self: *PrefsDialog) anyerror!u32 {
        return self.app.cache.touched.get();
    }

    /// The map fetched something, so the cache may have grown: measure it once things settle.
    fn onTouched(self: *PrefsDialog, _: u32, _: ?u32) anyerror!void {
        if (self.timer == 0) self.timer = c.g_timeout_add(1000, onMeasure, self);
    }

    /// Runs once per burst of arrivals. Removed in `close`, so the dialog is open.
    fn onMeasure(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        self.timer = 0;
        if (self.app.cache.net) |net| ui.report(net.measure());
        return 0;
    }

    fn onCloseRequest(_: ?*c.GtkWindow, data: ?*anyopaque) callconv(.c) c.gboolean {
        of(data).close();
        return 1;
    }

    fn onKey(_: ?*c.GtkEventControllerKey, keyval: c.guint, _: c.guint, mods: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const ctrl = mods & c.GDK_CONTROL_MASK != 0;
        if (keyval == c.GDK_KEY_Escape or (ctrl and keyval == c.GDK_KEY_w)) {
            of(data).close();
            return 1;
        }
        return 0;
    }
};
