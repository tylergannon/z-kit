//! The window's header: sidebar switch, Map Style, Directions, Share and the
//! View menu. Every control only writes a signal; effects set what it shows.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const prefs = @import("../prefs.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const App = state.App;

pub const Header = struct {
    app: *App,
    bar: *c.GtkWidget,
    title: *c.GtkWidget = undefined,
    sidebar: *c.GtkWidget,
    directions: *c.GtkWidget,
    style_button: *c.GtkWidget,
    styles: [style_count]*c.GtkWidget,
    themes: [theme_count]*c.GtkWidget,
    share_button: *c.GtkWidget,
    copy_link: *c.GtkWidget,
    copy_coords: *c.GtkWidget,
    view_button: *c.GtkWidget,
    compare: *c.GtkWidget,
    overview: *c.GtkWidget,
    readout: *c.GtkWidget,
    regions: *c.GtkWidget,
    /// Opens Preferences; the window owns that dialog.
    on_prefs: *const fn (ctx: *anyopaque) void,
    ctx: *anyopaque,

    const style_count = @typeInfo(prefs.MapStyle).@"enum".field_names.len;
    const theme_count = @typeInfo(prefs.Theme).@"enum".field_names.len;

    /// `self` must stay at this address. Effects live in the app's owner.
    pub fn build(self: *Header, app: *App, ctx: *anyopaque, on_prefs: *const fn (ctx: *anyopaque) void) !void {
        self.* = .{
            .app = app,
            .bar = ui.widget(c.gtk_header_bar_new()),
            .sidebar = toolButton(.toggle, "sidebar-show-symbolic", "\u{2630}"),
            .directions = ui.widget(c.gtk_toggle_button_new_with_label("Directions")),
            .style_button = ui.widget(c.gtk_menu_button_new()),
            .styles = undefined,
            .themes = undefined,
            .share_button = toolButton(.menu, "send-to-symbolic", "Share"),
            .copy_link = ui.label("Copy Link to This View", null),
            .copy_coords = ui.label("Copy Coordinates", null),
            .view_button = toolButton(.menu, "open-menu-symbolic", "View"),
            .compare = ui.widget(c.gtk_check_button_new_with_label("Compare Two Maps")),
            .overview = ui.widget(c.gtk_check_button_new_with_label("Overview Map")),
            .readout = ui.widget(c.gtk_check_button_new_with_label("Coordinates Readout")),
            .regions = ui.widget(c.gtk_check_button_new_with_label("Offline Areas")),
            .on_prefs = on_prefs,
            .ctx = ctx,
        };
        const bar: *c.GtkHeaderBar = @ptrCast(self.bar);
        self.title = ui.label("Maps", "title");
        c.gtk_header_bar_set_title_widget(bar, self.title);

        c.gtk_widget_set_tooltip_text(self.sidebar, "Show or hide the sidebar");
        ui.a11yName(self.sidebar, "Sidebar");
        ui.connect(self.sidebar, "toggled", onSidebar, self);
        c.gtk_header_bar_pack_start(bar, self.sidebar);

        // Packed from the window's edge inwards: View, Share, Directions, Map Style.
        c.gtk_widget_set_tooltip_text(self.view_button, "What the window shows, and Preferences");
        ui.a11yName(self.view_button, "View");
        c.gtk_menu_button_set_popover(@ptrCast(self.view_button), self.viewMenu());
        c.gtk_header_bar_pack_end(bar, self.view_button);

        c.gtk_widget_set_tooltip_text(self.share_button, "Copy a link to this view, or its coordinates");
        ui.a11yName(self.share_button, "Share");
        c.gtk_menu_button_set_popover(@ptrCast(self.share_button), self.shareMenu());
        c.gtk_header_bar_pack_end(bar, self.share_button);

        ui.addClass(self.directions, "flat-tool");
        c.gtk_widget_set_tooltip_text(self.directions, "Plan a trip: visits in order, with directions");
        ui.connect(self.directions, "toggled", onSwitch, &app.trips.show);
        c.gtk_header_bar_pack_end(bar, self.directions);

        ui.addClass(self.style_button, "flat-tool");
        c.gtk_menu_button_set_label(@ptrCast(self.style_button), "Map Style");
        c.gtk_widget_set_tooltip_text(self.style_button, "How the map is coloured");
        c.gtk_menu_button_set_popover(@ptrCast(self.style_button), self.styleMenu());
        c.gtk_header_bar_pack_end(bar, self.style_button);

        const owner = app.owner;
        _ = try g.RenderEffect.new(owner, self, showSwitches);
        _ = try g.RenderEffect.new(owner, self, showStyle);
    }

    const ToolKind = enum { toggle, menu };

    /// A header button with an icon, or with words on a desktop whose icon theme lacks it.
    fn toolButton(kind: ToolKind, icon: [*:0]const u8, words: [*:0]const u8) *c.GtkWidget {
        const theme = c.gtk_icon_theme_get_for_display(c.gdk_display_get_default());
        const has = c.gtk_icon_theme_has_icon(theme, icon) != 0;
        const button = switch (kind) {
            .toggle => ui.widget(c.gtk_toggle_button_new()),
            .menu => ui.widget(c.gtk_menu_button_new()),
        };
        switch (kind) {
            .toggle => if (has) c.gtk_button_set_icon_name(@ptrCast(button), icon) else c.gtk_button_set_label(@ptrCast(button), words),
            .menu => if (has) c.gtk_menu_button_set_icon_name(@ptrCast(button), icon) else c.gtk_menu_button_set_label(@ptrCast(button), words),
        }
        ui.addClass(button, "flat-tool");
        return button;
    }

    fn menu() struct { *c.GtkWidget, *c.GtkWidget } {
        const popover = ui.widget(c.gtk_popover_new());
        const box = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
        ui.addClass(box, "menu");
        c.gtk_popover_set_child(@ptrCast(popover), box);
        return .{ popover, box };
    }

    fn section(box: *c.GtkWidget, words: [*:0]const u8) void {
        const title = ui.label(words, "section");
        c.gtk_widget_set_halign(title, c.GTK_ALIGN_START);
        ui.append(box, title);
    }

    fn item(box: *c.GtkWidget, face: *c.GtkWidget, keys: ?[*:0]const u8) *c.GtkWidget {
        const button = ui.widget(c.gtk_button_new());
        ui.addClass(button, "item");
        const line = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 18);
        c.gtk_widget_set_hexpand(face, 1);
        c.gtk_widget_set_halign(face, c.GTK_ALIGN_START);
        ui.append(line, face);
        if (keys) |text| ui.append(line, ui.label(text, "keys"));
        c.gtk_button_set_child(@ptrCast(button), line);
        ui.append(box, button);
        return button;
    }

    fn styleMenu(self: *Header) *c.GtkWidget {
        const popover, const box = menu();
        c.gtk_widget_set_size_request(box, 250, -1);
        section(box, "MAP STYLE");
        const cards = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.addClass(cards, "style-cards");
        c.gtk_box_set_homogeneous(@ptrCast(cards), 1);
        for (&self.styles, 0..) |*slot, i| {
            const style: prefs.MapStyle = @fromBackingInt(@intCast(i));
            slot.* = ui.widget(c.gtk_toggle_button_new_with_label(style.label()));
            if (i != 0) c.gtk_toggle_button_set_group(@ptrCast(slot.*), @ptrCast(self.styles[0]));
            c.g_object_set_data(@ptrCast(slot.*), "zk-choice", @ptrFromInt(i + 1));
            ui.connect(slot.*, "toggled", onStyle, self);
            ui.append(cards, slot.*);
        }
        ui.append(box, cards);
        ui.append(box, ui.widget(c.gtk_separator_new(c.GTK_ORIENTATION_HORIZONTAL)));
        section(box, "APPEARANCE");
        for (&self.themes, 0..) |*slot, i| {
            const theme: prefs.Theme = @fromBackingInt(@intCast(i));
            slot.* = ui.widget(c.gtk_check_button_new_with_label(if (theme == .system) "Match the System" else theme.label()));
            if (i != 0) c.gtk_check_button_set_group(@ptrCast(slot.*), @ptrCast(self.themes[0]));
            c.g_object_set_data(@ptrCast(slot.*), "zk-choice", @ptrFromInt(i + 1));
            ui.connect(slot.*, "toggled", onTheme, self);
            ui.append(box, slot.*);
        }
        return popover;
    }

    fn shareMenu(self: *Header) *c.GtkWidget {
        const popover, const box = menu();
        ui.connect(item(box, self.copy_link, null), "clicked", onCopyLink, self);
        ui.connect(item(box, self.copy_coords, null), "clicked", onCopyCoords, self);
        ui.connect(popover, "closed", onShareClosed, self);
        return popover;
    }

    fn viewMenu(self: *Header) *c.GtkWidget {
        const popover, const box = menu();
        c.gtk_widget_set_size_request(box, 240, -1);
        const app = self.app;
        ui.connect(self.compare, "toggled", onCheck, &app.layout.compare);
        ui.connect(self.overview, "toggled", onCheck, &app.layout.overview);
        ui.connect(self.readout, "toggled", onCheck, &app.layout.readout);
        ui.connect(self.regions, "toggled", onCheck, &app.layout.regions);
        c.gtk_widget_set_tooltip_text(self.regions, "Keeps the Offline Areas button in the header, for keeping parts of the map on this computer");
        for ([_]*c.GtkWidget{ self.compare, self.overview, self.readout, self.regions }) |check| ui.append(box, check);
        ui.append(box, ui.widget(c.gtk_separator_new(c.GTK_ORIENTATION_HORIZONTAL)));
        ui.connect(item(box, ui.label("Preferences\u{2026}", null), "Ctrl+,"), "clicked", onPrefs, self);
        return popover;
    }

    fn of(data: ?*anyopaque) *Header {
        return @ptrCast(@alignCast(data.?));
    }

    // ---- effects ----

    fn showSwitches(self: *Header) anyerror!void {
        const app = self.app;
        c.gtk_toggle_button_set_active(@ptrCast(self.sidebar), @intFromBool(try app.layout.sidebarOn()));
        c.gtk_toggle_button_set_active(@ptrCast(self.directions), @intFromBool(try app.trips.show.get()));
        c.gtk_check_button_set_active(@ptrCast(self.compare), @intFromBool(try app.layout.compare.get()));
        c.gtk_check_button_set_active(@ptrCast(self.overview), @intFromBool(try app.layout.overview.get()));
        c.gtk_check_button_set_active(@ptrCast(self.readout), @intFromBool(try app.layout.readout.get()));
        c.gtk_check_button_set_active(@ptrCast(self.regions), @intFromBool(try app.layout.regions.get()));
    }

    fn showStyle(self: *Header) anyerror!void {
        const style = try self.app.prefs.style.get();
        const theme = try self.app.prefs.theme.get();
        c.gtk_toggle_button_set_active(@ptrCast(self.styles[@backingInt(style)]), 1);
        c.gtk_check_button_set_active(@ptrCast(self.themes[@backingInt(theme)]), 1);
    }

    // ---- handlers ----

    fn onSidebar(button: ?*c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        const app = of(data).app;
        const shown = (app.layout.sidebar.getUntracked() catch return) and ((app.layout.room.getUntracked() catch return) or (app.layout.forced.getUntracked() catch return));
        // Set from the effect, the button already agrees and there is nothing to do.
        if ((c.gtk_toggle_button_get_active(button) != 0) != shown) ui.report(app.toggleSidebar());
    }

    fn onSwitch(button: ?*c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        const signal: *g.RwSignal(bool) = @ptrCast(@alignCast(data.?));
        ui.report(prefs.Prefs.choose(signal.*, c.gtk_toggle_button_get_active(button) != 0));
    }

    fn onCheck(button: ?*c.GtkCheckButton, data: ?*anyopaque) callconv(.c) void {
        const signal: *g.RwSignal(bool) = @ptrCast(@alignCast(data.?));
        ui.report(prefs.Prefs.choose(signal.*, c.gtk_check_button_get_active(button) != 0));
    }

    fn choiceOf(button: anytype) usize {
        return @intFromPtr(c.g_object_get_data(@ptrCast(button), "zk-choice")) - 1;
    }

    fn onStyle(button: ?*c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        if (c.gtk_toggle_button_get_active(button) == 0) return;
        ui.report(prefs.Prefs.choose(of(data).app.prefs.style, @as(prefs.MapStyle, @fromBackingInt(@intCast(choiceOf(button))))));
    }

    fn onTheme(button: ?*c.GtkCheckButton, data: ?*anyopaque) callconv(.c) void {
        if (c.gtk_check_button_get_active(button) == 0) return;
        ui.report(prefs.Prefs.choose(of(data).app.prefs.theme, @as(prefs.Theme, @fromBackingInt(@intCast(choiceOf(button))))));
    }

    fn onPrefs(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        c.gtk_menu_button_popdown(@ptrCast(self.view_button));
        self.on_prefs(self.ctx);
    }

    /// Where the map the user last touched is looking.
    fn where(self: *Header) ?struct { lat: f64, lon: f64, level: f64 } {
        const app = self.app;
        const index = app.active_pane.getUntracked() catch 0;
        const pane = (app.panes[index].getUntracked() catch null) orelse (app.panes[0].getUntracked() catch null) orelse return null;
        const cam = pane.camera.getUntracked() catch return null;
        const at = app.map.world.latLon(.{ .x = cam.x, .y = cam.y });
        return .{ .lat = at.lat, .lon = at.lon, .level = app.map.world.level(cam.zoom) };
    }

    /// A link any browser opens at the same place. OpenStreetMap counts zoom
    /// with 256-pixel tiles, one level more than this map's.
    pub fn linkText(buf: []u8, lat: f64, lon: f64, level: f64) ![:0]u8 {
        return std.mem.printSentinel(buf, "https://www.openstreetmap.org/#map={d:.0}/{d:.5}/{d:.5}", .{ std.math.clamp(@round(level + 1), 0, 19), lat, lon }, 0);
    }

    fn onCopyLink(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const at = self.where() orelse return;
        var buf: [96]u8 = undefined;
        const text = linkText(&buf, at.lat, at.lon, at.level) catch return;
        c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(self.bar), text.ptr);
        c.gtk_label_set_text(@ptrCast(self.copy_link), "Link Copied \u{2713}");
    }

    fn onCopyCoords(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const at = self.where() orelse return;
        var buf: [64]u8 = undefined;
        const text = std.mem.printSentinel(&buf, "{d:.5}, {d:.5}", .{ at.lat, at.lon }, 0) catch return;
        c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(self.bar), text.ptr);
        c.gtk_label_set_text(@ptrCast(self.copy_coords), "Coordinates Copied \u{2713}");
    }

    fn onShareClosed(_: ?*c.GtkPopover, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        c.gtk_label_set_text(@ptrCast(self.copy_link), "Copy Link to This View");
        c.gtk_label_set_text(@ptrCast(self.copy_coords), "Copy Coordinates");
    }
};

test "a shared link opens the same view in a browser" {
    var buf: [96]u8 = undefined;
    try std.testing.expectEqualStrings("https://www.openstreetmap.org/#map=13/48.85660/2.35220", try Header.linkText(&buf, 48.8566, 2.3522, 12.2));
    try std.testing.expectEqualStrings("https://www.openstreetmap.org/#map=19/-33.86880/151.20930", try Header.linkText(&buf, -33.8688, 151.2093, 19));
}
