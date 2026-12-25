//! The Maps window: header switches, places sidebar, details card, overview and the
//! optional comparison pane. Each part owns its widgets and follows the app's
//! signals through its own effects. Handlers only call `state.App` input methods.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const g = @import("reactive_graph");
const geo = @import("../geo.zig");
const mapdata = @import("../portland/mapdata.zig");
const render = @import("../portland/render.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const MapPane = @import("../pane/pane.zig").MapPane;
const TripPanel = @import("../trips/trip_panel.zig").TripPanel;
const hours = @import("../portland/hours.zig");
const search = @import("../portland/search.zig");
const jump = @import("../places/jump.zig");
const prefs = @import("../prefs.zig");
const carto = @import("../ground/carto.zig");
const wt = @import("world_tiles");
const Header = @import("header.zig").Header;
const PrefsDialog = @import("prefs_dialog.zig").PrefsDialog;
const areas_ui = @import("../offline/areas_ui.zig");
const trip = @import("../trips/trip.zig");
const world_ui = @import("../places/world_ui.zig");
const world_mod = @import("../places/world.zig");
const tools_ui = @import("../points/tools_ui.zig");
const guides_ui = @import("../guides/guides_ui.zig");
const guides_mod = @import("../guides/guides.zig");
const tools_mod = @import("../points/tools.zig");
const App = state.App;
const Category = mapdata.Category;
const PlaceIndex = mapdata.PlaceIndex;

pub const Shell = struct {
    gpa: std.mem.Allocator,
    app: *App,
    fonts: render.Fonts,
    window: *c.GtkWidget,
    paned: *c.GtkWidget,
    main: *MapPane,
    compare: ?*MapPane = null,
    overview: ?*Overview = null,
    /// Whether the app, not the desktop, is setting GTK's colour scheme just now. See `readSystem`.
    scheme_held: bool = false,
    /// The pending call to `onDress`, if a change of look is waiting for the next frame.
    dress_tick: c.guint = 0,
    reading: bool = false,
    trip: ?*TripPanel = null,
    body: *c.GtkWidget,
    header: Header = undefined,
    prefs_dialog: PrefsDialog = undefined,
    /// The handler on the window's surface that reports its size.
    surface_layout: c.gulong = 0,
    /// The Offline Areas button and list, and the card for framing a new one over the main map.
    areas: areas_ui.Panel = undefined,
    frame_card: areas_ui.FrameCard = undefined,
    sidebar: Sidebar = undefined,
    details: Details = undefined,
    /// The card for a place anywhere in the world. It stands where `details` does; only one is open.
    world_card: world_ui.Card = undefined,
    /// The card for a dropped pin, the bar shown while measuring, and the short notice with Undo.
    pin_card: tools_ui.PinCard = undefined,
    measure_bar: tools_ui.MeasureBar = undefined,
    toast: tools_ui.Toast = undefined,
    save_notice: SaveNotice = undefined,
    /// A pending handing of the keyboard to the search box.
    focus_later: c.guint = 0,

    pub fn create(gpa: std.mem.Allocator, app: *App, camera: geo.Camera) !*Shell {
        const self = try gpa.create(Shell);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .app = app,
            .fonts = .init(),
            .window = ui.widget(c.gtk_window_new()),
            .paned = ui.widget(c.gtk_paned_new(c.GTK_ORIENTATION_HORIZONTAL)),
            .main = undefined,
            .body = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 0),
        };
        errdefer self.fonts.deinit();
        errdefer c.gtk_window_destroy(@ptrCast(self.window));
        loadStyle();

        const window: *c.GtkWindow = @ptrCast(self.window);
        c.gtk_window_set_title(window, "Maps");
        c.gtk_window_set_default_size(window, 1280, 800);
        try self.header.build(app, self, openPrefs);
        c.gtk_window_set_titlebar(window, self.header.bar);
        self.prefs_dialog = .init(app, self.window);

        const body = self.body;
        // The window may be made narrow in one step (a tile, a snap): narrower than
        // the sidebar, map and directions ask for together. This lets it go there;
        // the new width then hides the sidebar, and what is left fits.
        const frame = c.gtk_scrolled_window_new();
        c.gtk_scrolled_window_set_policy(@ptrCast(frame), c.GTK_POLICY_EXTERNAL, c.GTK_POLICY_NEVER);
        c.gtk_scrolled_window_set_kinetic_scrolling(@ptrCast(frame), 0);
        c.gtk_scrolled_window_set_min_content_width(@ptrCast(frame), 360);
        c.gtk_scrolled_window_set_propagate_natural_width(@ptrCast(frame), 1);
        c.gtk_scrolled_window_set_propagate_natural_height(@ptrCast(frame), 1);
        // Above everything else, for as long as it is so: what you save is not being kept.
        const column = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
        self.save_notice.build(app);
        ui.append(column, self.save_notice.root);
        c.gtk_widget_set_vexpand(body, 1);
        ui.append(column, body);
        c.gtk_scrolled_window_set_child(@ptrCast(frame), column);
        c.gtk_window_set_child(window, frame);
        try self.sidebar.build(self);
        errdefer self.sidebar.deinit(gpa);
        ui.append(body, self.sidebar.root);

        self.main = try MapPane.create(gpa, app, 0, camera, &self.fonts);
        // Also closes an overview or comparison that a show-effect below already opened.
        errdefer self.closeViews();
        c.gtk_paned_set_start_child(@ptrCast(self.paned), self.main.root);
        c.gtk_paned_set_resize_start_child(@ptrCast(self.paned), 1);
        c.gtk_paned_set_shrink_start_child(@ptrCast(self.paned), 0);
        c.gtk_paned_set_shrink_end_child(@ptrCast(self.paned), 0);
        c.gtk_widget_set_hexpand(self.paned, 1);
        ui.append(body, self.paned);

        self.details.build(self);
        c.gtk_overlay_add_overlay(@ptrCast(self.main.root), self.details.root);
        self.world_card.build(app, self.window);
        c.gtk_overlay_add_overlay(@ptrCast(self.main.root), self.world_card.root);
        self.pin_card.build(app, self.window);
        c.gtk_overlay_add_overlay(@ptrCast(self.main.root), self.pin_card.root);
        self.measure_bar.build(app);
        c.gtk_overlay_add_overlay(@ptrCast(self.main.root), self.measure_bar.root);
        self.toast.build(app);
        c.gtk_overlay_add_overlay(@ptrCast(self.main.root), self.toast.root);
        self.main.covered_left = Details.width + 24;
        self.main.card_cover = world_ui.Card.width + 24;

        const keys = c.gtk_event_controller_key_new();
        ui.connect(keys, "key-pressed", onKey, self);
        c.gtk_widget_add_controller(self.window, keys);
        ui.connect(self.window, "realize", onRealize, self);

        const owner = app.owner;
        _ = try g.RenderEffect.new(owner, self, showSidebar);
        _ = try g.RenderEffect.new(owner, self, showDark);
        _ = try g.watch(owner, self, themeOf, applyTheme, true);
        const settings = c.gtk_settings_get_default();
        ui.connect(settings, "notify::gtk-interface-color-scheme", onSystemChanged, self);
        ui.connect(settings, "notify::gtk-enable-animations", onSystemChanged, self);
        self.readSystem();
        _ = try g.RenderEffect.new(owner, self, showOverview);
        _ = try g.RenderEffect.new(owner, self, showCompare);
        _ = try g.RenderEffect.new(owner, self, showTrip);
        try self.sidebar.watch();
        try self.details.watch();
        _ = try g.RenderEffect.new(owner, self, placeWorldCard);
        try self.world_card.watch();
        _ = try g.RenderEffect.new(owner, self, placePinCard);
        try self.pin_card.watch();
        try self.measure_bar.watch();
        try self.toast.watch();
        try self.save_notice.watch();
        _ = try g.watch(owner, self, askedNearby, focusSearch, false);
        try self.areas.build(owner, app);
        c.gtk_header_bar_pack_end(@ptrCast(self.header.bar), self.areas.button);
        try self.frame_card.build(owner, app);
        c.gtk_overlay_add_overlay(@ptrCast(self.main.root), self.frame_card.root);
        _ = try g.RenderEffect.new(owner, self, showAreasButton);
        return self;
    }

    /// Closes every map view: each disposes its own owner, then drops its widgets.
    /// Call before `App.deinit`, which owns the scopes these views were created under.
    pub fn closeViews(self: *Shell) void {
        if (c.g_getenv("ZKIT_MAPS_STATS") != null) {
            self.main.printStats("main map");
            if (self.compare) |compare| compare.printStats("comparison map");
        }
        if (self.focus_later != 0) _ = c.g_source_remove(self.focus_later);
        self.focus_later = 0;
        self.prefs_dialog.close();
        if (self.surface_layout != 0) if (c.gtk_native_get_surface(@ptrCast(self.window))) |surface| {
            c.g_signal_handler_disconnect(surface, self.surface_layout);
        };
        self.surface_layout = 0;
        if (self.dress_tick != 0) c.gtk_widget_remove_tick_callback(self.window, self.dress_tick);
        self.dress_tick = 0;
        const settings = c.gtk_settings_get_default();
        _ = c.g_signal_handlers_disconnect_matched(settings, c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);
        self.details.deinit();
        self.world_card.deinit();
        self.toast.deinit();
        self.sidebar.stop();
        if (self.trip) |panel| {
            c.gtk_box_remove(@ptrCast(self.body), panel.root);
            panel.destroy();
        }
        self.trip = null;
        if (self.overview) |overview| overview.destroy(self);
        self.overview = null;
        if (self.compare) |compare| {
            c.gtk_paned_set_end_child(@ptrCast(self.paned), null);
            compare.destroy();
        }
        self.compare = null;
        c.gtk_paned_set_start_child(@ptrCast(self.paned), null);
        self.main.destroy();
    }

    /// Destroys the window and frees the shell. The app owner, which holds the
    /// shell's own effects, must already be disposed.
    pub fn destroy(self: *Shell) void {
        c.gtk_window_destroy(@ptrCast(self.window));
        self.sidebar.deinit(self.gpa);
        self.fonts.deinit();
        self.gpa.destroy(self);
    }

    fn loadStyle() void {
        // One plain theme everywhere, so the window looks the same on every desktop;
        // light or dark is chosen in `readSystem`.
        c.g_object_set(c.gtk_settings_get_default(), "gtk-theme-name", "Default", @as(?*anyopaque, null));
        const provider = c.gtk_css_provider_new();
        defer c.g_object_unref(provider);
        const css = @embedFile("../style.css");
        c.gtk_css_provider_load_from_string(provider, css);
        c.gtk_style_context_add_provider_for_display(c.gdk_display_get_default(), @ptrCast(provider), c.GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    }

    fn openPrefs(ctx: *anyopaque) void {
        const self: *Shell = @ptrCast(@alignCast(ctx));
        ui.report(self.prefs_dialog.open());
    }

    // ---- the desktop's own settings ----

    fn themeOf(self: *Shell) anyerror!prefs.Theme {
        return self.app.prefs.theme.get();
    }

    /// The theme chosen changed: whose word the colour setting is may have too.
    /// What the window wears does not change here; see `showDark`.
    fn applyTheme(self: *Shell, _: prefs.Theme, _: ?prefs.Theme) anyerror!void {
        self.readSystem();
    }

    /// Reads what the desktop asks for (dark colours, no animations) and tells
    /// GTK which colours its own widgets wear: those of the look on show, like
    /// the rest of the window, not those of a look still on its way in.
    ///
    /// Under "System" the colour setting is the desktop's and is left alone
    /// while the desktop and the look on show agree. While they differ (the
    /// desktop went dark and the maps are still getting there) the app holds
    /// the setting at what is shown; each time through, it lets go for long
    /// enough to read the desktop's word, all before the next frame.
    fn readSystem(self: *Shell) void {
        // Letting go of the setting and taking it again both come back here.
        if (self.reading) return;
        self.reading = true;
        defer self.reading = false;
        const settings = c.gtk_settings_get_default();
        const p = &self.app.prefs;
        var animate: c.gboolean = 1;
        c.g_object_get(settings, "gtk-enable-animations", &animate, @as(?*anyopaque, null));
        ui.report(prefs.Prefs.choose(p.system_calm, animate == 0));
        const shown = (self.app.look_shown.getUntracked() catch prefs.Look{}).dark;
        if ((p.theme.getUntracked() catch .system) == .system) {
            if (self.scheme_held) c.gtk_settings_reset_property(settings, "gtk-interface-color-scheme");
            self.scheme_held = false;
            var scheme: c_int = 0;
            c.g_object_get(settings, "gtk-interface-color-scheme", &scheme, @as(?*anyopaque, null));
            const desktop = scheme == c.GTK_INTERFACE_COLOR_SCHEME_DARK;
            ui.report(prefs.Prefs.choose(p.system_dark, desktop));
            if (desktop == shown) return;
        }
        const wear: c_int = if (shown) c.GTK_INTERFACE_COLOR_SCHEME_DARK else c.GTK_INTERFACE_COLOR_SCHEME_LIGHT;
        c.g_object_set(settings, "gtk-interface-color-scheme", wear, @as(?*anyopaque, null));
        self.scheme_held = true;
    }

    fn onSystemChanged(_: ?*c.GtkSettings, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
        of(data).readSystem();
    }

    fn of(data: ?*anyopaque) *Shell {
        return @ptrCast(@alignCast(data.?));
    }

    // ---- effects ----

    /// The sidebar shows when it is switched on and the window has room for it
    /// beside a usable map and whatever else is open. A half-width tiled
    /// window keeps the map, the header's buttons and the directions in reach.
    fn showSidebar(self: *Shell) anyerror!void {
        const app = self.app;
        const width = try app.window_width.get();
        const directions = try app.trips.show.get();
        var need: u16 = Sidebar.width + comfortable_map;
        if (directions) need += TripPanel.width;
        if (try app.show_compare.get()) need += comfortable_map;
        const room = width == 0 or width >= need;
        try state.Prefs.choose(app.sidebar_room, room);
        // Insisting lasts while the window is narrow, and gives way to directions opened after it.
        if (try app.sidebar_forced.get() and (room or directions)) try app.sidebar_forced.set(false);
        c.gtk_widget_set_visible(self.sidebar.root, @intFromBool(try app.sidebarOn()));
        // The header's buttons matter more than the app's name.
        c.gtk_widget_set_visible(self.header.title, @intFromBool(width == 0 or width >= 560));
    }

    /// The least width of map worth keeping a sidebar open beside.
    const comfortable_map = 350;

    /// The window's surface exists from here on; it reports every change of size.
    fn onRealize(_: ?*c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Shell = @ptrCast(@alignCast(data.?));
        const surface = c.gtk_native_get_surface(@ptrCast(self.window)) orelse return;
        self.surface_layout = c.g_signal_connect_data(surface, "layout", @ptrCast(&onLayout), self, null, 0);
    }

    fn onLayout(_: ?*c.GdkSurface, width: c_int, _: c_int, data: ?*anyopaque) callconv(.c) void {
        const self: *Shell = @ptrCast(@alignCast(data.?));
        // The surface is wider than the window by the room its shadow takes on each side.
        var left: f64 = 0;
        var top: f64 = 0;
        c.gtk_native_get_surface_transform(@ptrCast(self.window), &left, &top);
        const inside = @as(f64, @floatFromInt(width)) - 2 * left;
        ui.report(state.Prefs.choose(self.app.window_width, @as(u16, @intFromFloat(std.math.clamp(inside, 0, 65535)))));
    }

    /// The window's own colours follow the map's: `style.css` keys them on this class.
    ///
    /// The look on show changed. The maps draw it in the main window's next
    /// frame, so the colours change at the start of that same frame, not here:
    /// changed here, another window of the app (Preferences, which has its own
    /// frames) could repaint in the new colours before the map has.
    fn showDark(self: *Shell) anyerror!void {
        _ = try self.app.look_due.get();
        if (c.gtk_widget_get_mapped(self.window) == 0) return self.dress();
        if (self.dress_tick == 0) self.dress_tick = c.gtk_widget_add_tick_callback(self.window, onDress, self, null);
    }

    /// At the start of a frame of the main window, before it is laid out and painted.
    fn onDress(_: ?*c.GtkWidget, _: ?*c.GdkFrameClock, data: c.gpointer) callconv(.c) c.gboolean {
        const self = of(data);
        self.dress_tick = 0;
        self.dress();
        return 0;
    }

    /// Puts the look on show on everything GTK draws: its own widgets' colour
    /// scheme, this window's colours, and the Preferences window's.
    fn dress(self: *Shell) void {
        // The one write of the look on show. The maps read it when they paint,
        // later in this same frame, so they are asked to paint in it.
        const due = self.app.look_due.getUntracked() catch return;
        const was = self.app.look_shown.getUntracked() catch return;
        if (!std.meta.eql(due, was)) ui.report(self.app.look_shown.set(due));
        self.readSystem();
        const dark = due.dark;
        if (dark) c.gtk_widget_add_css_class(self.window, "dark") else c.gtk_widget_remove_css_class(self.window, "dark");
        self.prefs_dialog.dress(dark);
    }

    /// The button is there when asked for in the menu, and whenever there is an area to look after.
    fn showAreasButton(self: *Shell) anyerror!void {
        const wanted = try self.app.show_regions.get();
        const any = (try self.app.areas.list()).len != 0;
        c.gtk_widget_set_visible(self.areas.button, @intFromBool(wanted or any or try self.app.areas.panel_open.get()));
    }

    /// Mounts the trip panel while its switch is on. The trip itself lives in
    /// the app state, so closing the panel loses nothing.
    fn showTrip(self: *Shell) anyerror!void {
        const wanted = try self.app.trips.show.get();
        if (wanted and self.trip == null) {
            const panel = try TripPanel.create(self.gpa, self.app, self.window);
            self.trip = panel;
            ui.append(self.body, panel.root);
        } else if (!wanted) if (self.trip) |panel| {
            self.trip = null;
            c.gtk_box_remove(@ptrCast(self.body), panel.root);
            panel.destroy();
        };
    }

    /// Mounts the overview while its switch is on; closing it disposes its whole scope.
    fn showOverview(self: *Shell) anyerror!void {
        const wanted = try self.app.show_overview.get();
        if (wanted and self.overview == null) {
            self.overview = try Overview.create(self);
        } else if (!wanted) if (self.overview) |overview| {
            self.overview = null;
            overview.destroy(self);
        };
    }

    /// Mounts the comparison map while its switch is on, starting from the main view.
    fn showCompare(self: *Shell) anyerror!void {
        const wanted = try self.app.show_compare.get();
        if (wanted and self.compare == null) {
            const from = try self.main.state.camera.getUntracked();
            const pane = try MapPane.create(self.gpa, self.app, 1, .{ .x = from.x, .y = from.y, .zoom = from.zoom * 0.5 }, &self.fonts);
            self.compare = pane;
            pane.card_cover = world_ui.Card.width + 24;
            const title = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
            ui.addClass(title, "card");
            ui.addClass(title, "pane-title");
            c.gtk_widget_set_halign(title, c.GTK_ALIGN_START);
            c.gtk_widget_set_valign(title, c.GTK_ALIGN_START);
            ui.append(title, ui.label("Comparison", null));
            const close = ui.widget(c.gtk_button_new_with_label("\u{2715}"));
            c.gtk_widget_set_tooltip_text(close, "Close the comparison map");
            ui.a11yName(close, "Close comparison map");
            ui.connect(close, "clicked", onCloseCompare, self);
            ui.append(title, close);
            c.gtk_overlay_add_overlay(@ptrCast(pane.root), title);
            c.gtk_paned_set_end_child(@ptrCast(self.paned), pane.root);
            c.gtk_paned_set_position(@ptrCast(self.paned), @divTrunc(c.gtk_widget_get_width(self.paned), 2));
        } else if (!wanted) if (self.compare) |pane| {
            self.compare = null;
            // The card goes home first: it is closing with this map, not being destroyed with it.
            self.moveCard(self.world_card.root, self.main.root);
            self.moveCard(self.pin_card.root, self.main.root);
            c.gtk_paned_set_end_child(@ptrCast(self.paned), null);
            pane.destroy();
            giveBack();
        };
    }

    /// The card for a place of the world sits over the map it was opened from,
    /// so the click, the marker and the card read together.
    fn placeWorldCard(self: *Shell) anyerror!void {
        const card = try self.app.world.card.get() orelse return self.leaveCard(self.world_card.root);
        const compare = if (card.pane == 1) self.compare else null;
        self.moveCard(self.world_card.root, if (compare) |pane| pane.root else self.main.root);
    }

    /// The same for a dropped pin's card.
    fn placePinCard(self: *Shell) anyerror!void {
        const card = try self.app.tools.card.get() orelse return self.leaveCard(self.pin_card.root);
        const compare = if (card.pane == 1) self.compare else null;
        self.moveCard(self.pin_card.root, if (compare) |pane| pane.root else self.main.root);
    }

    /// A card has closed. If the keyboard was on one of its buttons it goes to
    /// the map the card was over, not into the air, so the next key still means something.
    fn leaveCard(self: *Shell, root: *c.GtkWidget) void {
        const focus = c.gtk_window_get_focus(@ptrCast(self.window));
        if (focus == null or c.gtk_widget_is_ancestor(focus, root) == 0) return;
        const over_compare = if (self.compare) |pane| c.gtk_widget_get_parent(root) == pane.root else false;
        _ = c.gtk_widget_grab_focus(if (over_compare) self.compare.?.area else self.main.area);
    }

    fn moveCard(self: *Shell, card: *c.GtkWidget, to: *c.GtkWidget) void {
        const from = c.gtk_widget_get_parent(card);
        if (from == to) return;
        _ = c.g_object_ref(card);
        if (from != null) c.gtk_overlay_remove_overlay(@ptrCast(from), card);
        c.gtk_overlay_add_overlay(@ptrCast(to), card);
        c.g_object_unref(card);
        // Below the comparison map's own title, not on top of it.
        if (to == self.main.root) c.gtk_widget_remove_css_class(card, "under-title") else c.gtk_widget_add_css_class(card, "under-title");
    }

    /// "Search Nearby" was chosen from a map's menu: the keyboard goes to the search box.
    fn askedNearby(self: *Shell) anyerror!u32 {
        const toast = try self.app.tools.toast.get() orelse return 0;
        return if (toast.kind == .search_near) toast.serial else 0;
    }

    fn focusSearch(self: *Shell, serial: u32, _: ?u32) anyerror!void {
        if (serial == 0) return;
        if (!try self.app.sidebarOn()) try self.app.toggleSidebar();
        // Not this instant: the menu is still closing, and when it has closed
        // the keyboard is handed back to the map it was opened on.
        if (self.focus_later == 0) self.focus_later = c.g_idle_add_full(c.G_PRIORITY_LOW, focusSearchNow, self, null);
    }

    fn focusSearchNow(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Shell = @ptrCast(@alignCast(data.?));
        self.focus_later = 0;
        _ = c.gtk_widget_grab_focus(self.sidebar.search);
        return 0;
    }

    /// A closed map view frees tens of megabytes of pictures. The C allocator
    /// keeps freed memory for reuse; this hands it back to the system, so
    /// closing a view shows in the system monitor too.
    fn giveBack() void {
        if (builtin.os.tag == .linux and builtin.abi.isGnu()) _ = malloc_trim(0);
    }

    extern "c" fn malloc_trim(pad: usize) c_int;

    /// Closes the card on show, Portland's or the world's. False when none was open.
    fn closeCard(self: *Shell) bool {
        if ((self.app.selected.getUntracked() catch null) != null) {
            ui.report(self.app.select(null));
            return true;
        }
        if ((self.app.world.card.getUntracked() catch null) != null) {
            ui.report(self.app.world.close());
            return true;
        }
        const tools = &self.app.tools;
        if (tools.card.getUntracked() catch null) |card| {
            // A move not yet made is given up first; the card stays.
            ui.report(if (card.moving) tools.setMoving(false) else tools.closeCard());
            return true;
        }
        if ((tools.measure.getUntracked() catch tools_mod.Measure{}).on) {
            ui.report(tools.endMeasure());
            return true;
        }
        return false;
    }

    // ---- handlers ----

    fn onCloseCompare(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.show_compare.set(false));
    }

    fn onKey(_: ?*c.GtkEventControllerKey, keyval: c.guint, _: c.guint, mods: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        const ctrl = mods & c.GDK_CONTROL_MASK != 0;
        if ((ctrl and keyval == c.GDK_KEY_f) or (!ctrl and keyval == c.GDK_KEY_slash)) {
            _ = c.gtk_widget_grab_focus(self.sidebar.search);
            return 1;
        }
        if (ctrl and keyval == c.GDK_KEY_comma) {
            ui.report(self.prefs_dialog.open());
            return 1;
        }
        // Ctrl+Z on the Guides tab puts back what was last taken out of a guide.
        // A text box that has the keyboard has taken the key for its own typing before it gets here.
        if (ctrl and keyval == c.GDK_KEY_z and (self.app.list_mode.getUntracked() catch .in_view) == .guides) {
            if (self.app.guides.undo() catch false) return 1;
        }
        if (ctrl and keyval == c.GDK_KEY_q) {
            c.gtk_window_close(@ptrCast(self.window));
            return 1;
        }
        if (keyval == c.GDK_KEY_Menu or (keyval == c.GDK_KEY_F10 and mods & c.GDK_SHIFT_MASK != 0)) {
            // Wherever the keyboard is: the menu for the map last touched.
            const active = self.app.active_pane.getUntracked() catch 0;
            (if (active == 1) self.compare orelse self.main else self.main).openMenuByKey();
            return 1;
        }
        if (keyval == c.GDK_KEY_Escape) {
            // First Esc puts out a lit turn; then it closes the card that is open; with none open it clears the search.
            if ((self.app.trips.turn.getUntracked() catch null) != null) {
                ui.report(self.app.trips.showTurn(null));
                return 1;
            }
            if (!self.closeCard()) c.gtk_editable_set_text(@ptrCast(self.sidebar.search), "");
            return 1;
        }
        return 0;
    }
};

// ---------------------------------------------------------------------------

/// A band across the top of the window that says, for as long as it is so,
/// that saved places and settings are not being written to disk: why, that
/// the file was not touched, and where the file is. Trips have their own
/// files and are kept all the same, so it does not say "nothing". A Save that seems to work while
/// nothing is kept would be worse than no Save.
const SaveNotice = struct {
    app: *App,
    root: *c.GtkWidget,
    title: *c.GtkWidget,
    why: *c.GtkWidget,
    file: *c.GtkWidget,

    fn build(self: *SaveNotice, app: *App) void {
        self.* = .{
            .app = app,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 2),
            .title = ui.label("", "save-notice-title"),
            .why = ui.label("", null),
            .file = ui.label("", "save-notice-file"),
        };
        ui.addClass(self.root, "save-notice");
        c.gtk_widget_set_visible(self.root, 0);
        for ([_]*c.GtkWidget{ self.title, self.why, self.file }) |line| {
            c.gtk_label_set_wrap(@ptrCast(line), 1);
            c.gtk_label_set_wrap_mode(@ptrCast(line), c.PANGO_WRAP_WORD_CHAR);
            c.gtk_label_set_selectable(@ptrCast(line), 1);
            c.gtk_widget_set_can_focus(line, 0);
            ui.append(self.root, line);
        }
    }

    fn watch(self: *SaveNotice) !void {
        _ = try g.RenderEffect.new(self.app.owner, self, show);
    }

    fn show(self: *SaveNotice) anyerror!void {
        const saving = try self.app.saving.get();
        c.gtk_widget_set_visible(self.root, @intFromBool(saving != .fine));
        if (saving == .fine) return;
        ui.setText(self.title, if (saving.locks())
            "Changes to saved places and settings won\u{2019}t be kept in this window. Trips are still saved."
        else
            "Your last change has not been saved yet.");
        const file_is = "The file that holds your saved places and settings ";
        const untouched = " It has been left exactly as it is.";
        ui.setTextFmt(self.why, "{s}{s}", .{
            switch (saving) {
                .fine => unreachable,
                .not_written => file_is ++ "could not be written. Maps will try again the next time something changes.",
                .unreadable => file_is ++ "is there but could not be opened." ++ untouched,
                .damaged => file_is ++ "is damaged or incomplete." ++ untouched ++ " What could be read from it is shown.",
                .newer => file_is ++ "was written by a newer version of Maps." ++ untouched,
                .no_copy => "Your saved places are in an older format, and a safety copy could not be made before updating the file." ++ untouched,
                .changed_elsewhere => "Another window of Maps changed the file that holds your saved places and settings. It has been left as that window wrote it. Close this window and open Maps again to carry on from there.",
            },
            if (self.app.offline_forced) " Offline Only is on because that setting could not be read; you can switch it off in Preferences." else "",
        });
        const path: []const u8 = if (self.app.session_file) |file| std.mem.span(file) else "";
        c.gtk_widget_set_visible(self.file, @intFromBool(path.len != 0));
        // What to do about it, where there is something to do.
        const next = "To save again: close Maps, repair the file or move it aside, and open Maps again.";
        switch (saving) {
            .no_copy => ui.setTextFmt(self.file, "File: {s}\nThe copy would be: {s}.pre-w4.bak\nTo save again: close Maps, make room for that copy, and open Maps again.", .{ path, path }),
            .unreadable, .damaged, .newer => ui.setTextFmt(self.file, "File: {s}\n" ++ next, .{path}),
            else => ui.setTextFmt(self.file, "File: {s}", .{path}),
        }
    }
};

const Sidebar = struct {
    const width = 312;
    app: *App,
    shell: *Shell,
    /// Reports whether the search box has the keyboard. Cut off in `stop`.
    focus: ?*c.GtkEventController = null,
    /// Places around the world that the search text names, and the recent searches.
    world: world_ui.Panel = undefined,
    root: *c.GtkWidget,
    search: *c.GtkWidget,
    chips: [Category.count]Chip,
    chip_grid: *c.GtkWidget,
    in_view: *c.GtkWidget,
    saved: *c.GtkWidget,
    count: *c.GtkWidget,
    sort_note: *c.GtkWidget,
    /// Cities and typed coordinates the search text names, right under the box.
    /// Choosing one flies the map there, anywhere on the planet.
    jumps: *c.GtkWidget,
    jump_rows: [jump.max_hits]JumpRow = undefined,
    jump_hits: [jump.max_hits]jump.Hit = undefined,
    jump_count: usize = 0,
    jump_buf: [64]u8 = undefined,
    /// Streets the search found, above the places. Choosing one moves the map there.
    streets: *c.GtkWidget,
    street_rows: [search.max_streets]*c.GtkWidget = undefined,
    street_at: [search.max_streets]search.Street = undefined,
    /// Clears the street highlight a few seconds after a street was chosen.
    street_timer: c.guint = 0,
    list: *c.GtkWidget,
    scroller: *c.GtkWidget,
    /// Home and Work, above everything.
    spots: guides_ui.Spots = undefined,
    /// The third tab, and what it shows in place of the lists.
    guides_tab: *c.GtkWidget,
    guides: guides_ui.Panel = undefined,
    /// Everything the first two tabs list, so the third can take its place.
    lists: *c.GtkWidget,
    empty: *c.GtkWidget,
    empty_title: *c.GtkWidget,
    empty_hint: *c.GtkWidget,
    /// One row per place, indexed by place.
    rows: []Row,
    /// Each place's position in the list order now in force; rows sort by it.
    /// A to Z normally, nearest first while a place is selected.
    order: []f32,
    /// Each place's rank in A to Z order.
    alphabetical: []f32,
    /// What the widgets currently show, so an effect only touches rows that change.
    rows_shown: mapdata.PlaceSet = .empty,
    row_hovered: ?PlaceIndex = null,
    /// Row waiting to be scrolled into view once GTK has laid the list out again.
    reveal_row: ?*c.GtkWidget = null,
    reveal_tick: c.guint = 0,
    reveal_wait: u8 = 0,

    const Row = struct { sidebar: *Sidebar, place: PlaceIndex, row: *c.GtkWidget, star: *c.GtkWidget, status: *c.GtkWidget, dist: *c.GtkWidget };
    const Chip = struct { sidebar: *Sidebar, category: Category, button: *c.GtkWidget };
    const JumpRow = struct { button: *c.GtkWidget, title: *c.GtkWidget, note: *c.GtkWidget };

    fn build(self: *Sidebar, shell: *Shell) !void {
        const app = shell.app;
        const rows = try shell.gpa.alloc(Row, app.map.places.len);
        errdefer shell.gpa.free(rows);
        const order = try shell.gpa.alloc(f32, app.map.places.len);
        errdefer shell.gpa.free(order);
        const alphabetical = try shell.gpa.alloc(f32, app.map.places.len);
        errdefer shell.gpa.free(alphabetical);
        const by_name = try shell.gpa.alloc(PlaceIndex, app.map.places.len);
        defer shell.gpa.free(by_name);
        self.* = .{
            .app = app,
            .shell = shell,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .search = ui.widget(c.gtk_search_entry_new()),
            .chips = undefined,
            .chip_grid = undefined,
            .in_view = ui.widget(c.gtk_toggle_button_new_with_label("On the map")),
            .saved = ui.widget(c.gtk_toggle_button_new_with_label("Saved")),
            .guides_tab = ui.widget(c.gtk_toggle_button_new_with_label("Guides")),
            .lists = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .count = ui.label("", "count"),
            .sort_note = ui.label("", "sort-note"),
            .streets = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .jumps = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .list = ui.widget(c.gtk_list_box_new()),
            .scroller = ui.widget(c.gtk_scrolled_window_new()),
            .empty = ui.box(c.GTK_ORIENTATION_VERTICAL, 6),
            .empty_title = ui.label("", "empty-title"),
            .empty_hint = ui.label("", null),
            .rows = rows,
            .order = order,
            .alphabetical = alphabetical,
        };
        ui.addClass(self.root, "sidebar");
        c.gtk_widget_set_size_request(self.root, width, -1);

        self.spots.build(app);
        ui.append(self.root, self.spots.root);

        c.gtk_search_entry_set_placeholder_text(@ptrCast(self.search), "Search places, cities or coordinates");
        c.gtk_search_entry_set_search_delay(@ptrCast(self.search), 0);
        ui.a11yName(self.search, "Search places");
        ui.connect(self.search, "search-changed", onSearch, self);
        ui.connect(self.search, "stop-search", onStopSearch, self);
        ui.connect(self.search, "activate", onSearchEnter, self);
        // Arrow keys walk the rows under the box, and Esc closes a card before
        // it clears the text. Seen here first, before the box acts on them.
        const keys = c.gtk_event_controller_key_new();
        c.gtk_event_controller_set_propagation_phase(keys, c.GTK_PHASE_CAPTURE);
        ui.connect(keys, "key-pressed", onSearchKey, self);
        c.gtk_widget_add_controller(self.search, keys);
        const focus = c.gtk_event_controller_focus_new();
        self.focus = focus;
        ui.connect(focus, "enter", onSearchFocus, self);
        ui.connect(focus, "leave", onSearchBlur, self);
        c.gtk_widget_add_controller(self.search, focus);
        ui.append(self.root, self.search);
        ui.addClass(self.jumps, "jump-row");
        for (&self.jump_rows, 0..) |*row, i| {
            row.* = .{ .button = ui.widget(c.gtk_button_new()), .title = ui.label("", "jump-title"), .note = ui.label("", "dim") };
            const line = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 9);
            const arrow = ui.label("\u{279C}", "dim");
            ui.append(line, arrow);
            const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 1);
            ui.append(text, row.title);
            ui.append(text, row.note);
            ui.append(line, text);
            c.gtk_button_set_child(@ptrCast(row.button), line);
            c.g_object_set_data(@ptrCast(row.button), "zk-jump", @ptrFromInt(i + 1));
            ui.connect(row.button, "clicked", onJump, self);
            ui.append(self.jumps, row.button);
        }
        c.gtk_widget_set_visible(self.jumps, 0);
        ui.append(self.root, self.jumps);
        self.world.build(app, self.search);
        ui.append(self.root, self.world.root);

        // Category chips, four to a line. Each shows the badge its pins wear on the map.
        const grid = ui.widget(c.gtk_grid_new());
        ui.addClass(grid, "chips");
        self.chip_grid = grid;
        c.gtk_grid_set_column_homogeneous(@ptrCast(grid), 1);
        c.gtk_grid_set_column_spacing(@ptrCast(grid), 5);
        c.gtk_grid_set_row_spacing(@ptrCast(grid), 5);
        for (&self.chips, 0..) |*chip, i| {
            const category: Category = @fromBackingInt(@intCast(i));
            chip.* = .{ .sidebar = self, .category = category, .button = ui.widget(c.gtk_toggle_button_new()) };
            const inside = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 4);
            c.gtk_widget_set_halign(inside, c.GTK_ALIGN_CENTER);
            const badge = ui.widget(c.gtk_drawing_area_new());
            c.gtk_widget_set_size_request(badge, 16, 16);
            c.gtk_widget_set_valign(badge, c.GTK_ALIGN_CENTER);
            c.gtk_drawing_area_set_draw_func(@ptrCast(badge), onDrawChip, chip, null);
            ui.append(inside, badge);
            ui.append(inside, ui.label(category.label(), null));
            c.gtk_button_set_child(@ptrCast(chip.button), inside);
            ui.addClass(chip.button, "category");
            var tip: [64]u8 = undefined;
            const text = std.mem.printSentinel(&tip, "Show only {s} (pick several to combine)", .{category.label()}, 0) catch unreachable;
            c.gtk_widget_set_tooltip_text(chip.button, text.ptr);
            ui.a11yName(chip.button, category.label());
            ui.connect(chip.button, "toggled", onChip, chip);
            c.gtk_grid_attach(@ptrCast(grid), chip.button, @intCast(i % 4), @intCast(i / 4), 1, 1);
        }
        ui.append(self.root, grid);

        const modes = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 0);
        ui.addClass(modes, "linked");
        ui.addClass(modes, "mode-switch");
        c.gtk_box_set_homogeneous(@ptrCast(modes), 1);
        c.gtk_toggle_button_set_group(@ptrCast(self.saved), @ptrCast(self.in_view));
        c.gtk_toggle_button_set_group(@ptrCast(self.guides_tab), @ptrCast(self.in_view));
        c.gtk_widget_set_tooltip_text(self.in_view, "Places inside the map view");
        c.gtk_widget_set_tooltip_text(self.saved, "Places you saved");
        c.gtk_widget_set_tooltip_text(self.guides_tab, "Lists of places you made, each with your notes");
        ui.connect(self.in_view, "toggled", onMode, self);
        ui.connect(self.saved, "toggled", onMode, self);
        ui.connect(self.guides_tab, "toggled", onMode, self);
        ui.append(modes, self.in_view);
        ui.append(modes, self.saved);
        ui.append(modes, self.guides_tab);
        ui.append(self.root, modes);
        self.guides.build(app);
        ui.append(self.root, self.guides.root);
        c.gtk_widget_set_vexpand(self.lists, 1);
        ui.append(self.root, self.lists);
        ui.append(self.lists, self.world.saved);
        ui.append(self.lists, self.count);
        // Takes the sidebar's width and cuts a long name short; it never widens the sidebar.
        c.gtk_label_set_ellipsize(@ptrCast(self.sort_note), c.PANGO_ELLIPSIZE_END);
        c.gtk_label_set_max_width_chars(@ptrCast(self.sort_note), 10);
        c.gtk_widget_set_halign(self.sort_note, c.GTK_ALIGN_FILL);
        c.gtk_widget_set_tooltip_text(self.sort_note, "How the list is ordered. Distances are straight lines, not walking routes.");
        ui.append(self.lists, self.sort_note);

        ui.addClass(self.streets, "streets");
        ui.append(self.streets, ui.label("STREETS", "section"));
        for (&self.street_rows, 0..) |*slot, i| {
            const button = ui.widget(c.gtk_button_new());
            ui.addClass(button, "street");
            const text = ui.label("", "row-name");
            c.gtk_label_set_ellipsize(@ptrCast(text), c.PANGO_ELLIPSIZE_END);
            c.gtk_label_set_max_width_chars(@ptrCast(text), 10);
            c.gtk_label_set_xalign(@ptrCast(text), 0);
            c.gtk_widget_set_halign(text, c.GTK_ALIGN_FILL);
            c.gtk_button_set_child(@ptrCast(button), text);
            c.gtk_widget_set_tooltip_text(button, "Show this street on the map");
            c.g_object_set_data(@ptrCast(button), "zk-street", @ptrFromInt(i + 1));
            ui.connect(button, "clicked", onStreet, self);
            ui.append(self.streets, button);
            slot.* = button;
        }
        c.gtk_widget_set_visible(self.streets, 0);
        ui.append(self.lists, self.streets);

        ui.addClass(self.list, "place-list");
        c.gtk_list_box_set_selection_mode(@ptrCast(self.list), c.GTK_SELECTION_SINGLE);
        c.gtk_list_box_set_activate_on_single_click(@ptrCast(self.list), 1);
        ui.a11yName(self.list, "Places");
        ui.connect(self.list, "row-activated", onRowActivated, self);

        for (by_name, 0..) |*slot, i| slot.* = @intCast(i);
        std.mem.sort(PlaceIndex, by_name, app.map, struct {
            fn before(map: *const mapdata.Map, x: PlaceIndex, y: PlaceIndex) bool {
                return std.ascii.lessThanIgnoreCase(map.places[x].name, map.places[y].name);
            }
        }.before);
        for (by_name, 0..) |index, position| self.alphabetical[index] = @floatFromInt(position);
        @memcpy(self.order, self.alphabetical);
        c.gtk_list_box_set_sort_func(@ptrCast(self.list), onSortRows, self, null);
        for (by_name) |index| {
            const place = app.map.places[index];
            const row = &self.rows[index];
            // Rows start hidden; `showList` shows the ones that belong.
            row.* = .{
                .sidebar = self,
                .place = index,
                .row = ui.widget(c.gtk_list_box_row_new()),
                .star = ui.label("\u{2605}", "star"),
                .status = ui.label("", "row-status"),
                .dist = ui.label("", "row-dist"),
            };
            c.g_object_set_data(@ptrCast(row.row), "zk-place", @ptrFromInt(@as(usize, index) + 1));
            c.gtk_widget_set_visible(row.row, 0);
            const line = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 9);
            const dot = ui.label("", "row-dot");
            var markup: [64]u8 = undefined;
            const span = std.mem.printSentinel(&markup, "<span foreground=\"{s}\">\u{25CF}</span>", .{render.categoryHex(place.category)}, 0) catch unreachable;
            c.gtk_label_set_markup(@ptrCast(dot), span.ptr);
            c.gtk_widget_set_valign(dot, c.GTK_ALIGN_START);
            ui.append(line, dot);
            const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 2);
            c.gtk_widget_set_hexpand(text, 1);
            const title = ui.label("", "row-name");
            if (place.branch.len != 0) ui.setTextFmt(title, "{s} \u{2014} {s}", .{ place.name, place.branch }) else ui.setText(title, place.name);
            c.gtk_label_set_ellipsize(@ptrCast(title), c.PANGO_ELLIPSIZE_END);
            ui.append(text, title);
            var buf: [200]u8 = undefined;
            const what = ui.label("", "dim");
            ui.setText(what, kindLine(&buf, place, false));
            c.gtk_label_set_ellipsize(@ptrCast(what), c.PANGO_ELLIPSIZE_END);
            ui.append(text, what);
            if (place.street.len != 0) {
                const street = ui.label("", "dim");
                ui.setText(street, place.street);
                c.gtk_label_set_ellipsize(@ptrCast(street), c.PANGO_ELLIPSIZE_END);
                ui.append(text, street);
            }
            c.gtk_widget_set_visible(row.status, 0);
            ui.append(text, row.status);
            ui.append(line, text);
            const side = ui.box(c.GTK_ORIENTATION_VERTICAL, 2);
            c.gtk_widget_set_valign(side, c.GTK_ALIGN_CENTER);
            c.gtk_widget_set_halign(row.dist, c.GTK_ALIGN_END);
            c.gtk_widget_set_visible(row.dist, 0);
            ui.append(side, row.dist);
            c.gtk_widget_set_halign(row.star, c.GTK_ALIGN_END);
            c.gtk_widget_set_tooltip_text(row.star, "Saved");
            c.gtk_widget_set_visible(row.star, 0);
            ui.append(side, row.star);
            ui.append(line, side);
            c.gtk_list_box_row_set_child(@ptrCast(row.row), line);
            const motion = c.gtk_event_controller_motion_new();
            ui.connect(motion, "enter", onRowEnter, row);
            ui.connect(motion, "leave", onRowLeave, row);
            c.gtk_widget_add_controller(row.row, motion);
            c.gtk_list_box_append(@ptrCast(self.list), row.row);
        }
        c.gtk_scrolled_window_set_policy(@ptrCast(self.scroller), c.GTK_POLICY_NEVER, c.GTK_POLICY_AUTOMATIC);
        c.gtk_scrolled_window_set_child(@ptrCast(self.scroller), self.list);
        c.gtk_widget_set_vexpand(self.scroller, 1);
        ui.append(self.lists, self.scroller);

        ui.addClass(self.empty, "empty");
        // Wrap inside the sidebar instead of widening it.
        for ([_]*c.GtkWidget{ self.empty_title, self.empty_hint }) |text| {
            c.gtk_label_set_wrap(@ptrCast(text), 1);
            c.gtk_label_set_max_width_chars(@ptrCast(text), 26);
        }
        ui.append(self.empty, self.empty_title);
        ui.append(self.empty, self.empty_hint);
        c.gtk_widget_set_vexpand(self.empty, 1);
        ui.append(self.lists, self.empty);
    }

    fn deinit(self: *Sidebar, gpa: std.mem.Allocator) void {
        // A pending reveal needs no cleanup: GTK drops a tick callback with its widget.
        if (self.street_timer != 0) _ = c.g_source_remove(self.street_timer);
        self.street_timer = 0;
        gpa.free(self.rows);
        gpa.free(self.order);
        gpa.free(self.alphabetical);
    }

    /// The window is about to go: its last "focus left" must not write a signal
    /// that has been disposed by then. Call before the app is closed.
    fn stop(self: *Sidebar) void {
        if (self.focus) |focus| _ = c.g_signal_handlers_disconnect_matched(focus, c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);
        self.focus = null;
        self.guides.deinit();
        // While the window is whole: a popover is taken off its button before the button goes.
        self.spots.deinit();
    }

    fn watch(self: *Sidebar) !void {
        const owner = self.app.owner;
        _ = try g.RenderEffect.new(owner, self, showList);
        _ = try g.RenderEffect.new(owner, self, showCount);
        _ = try g.RenderEffect.new(owner, self, showSelection);
        _ = try g.RenderEffect.new(owner, self, showStars);
        _ = try g.RenderEffect.new(owner, self, showMode);
        _ = try g.RenderEffect.new(owner, self, showChips);
        _ = try g.RenderEffect.new(owner, self, showHover);
        _ = try g.RenderEffect.new(owner, self, showOrder);
        _ = try g.RenderEffect.new(owner, self, showOpen);
        _ = try g.RenderEffect.new(owner, self, showStreets);
        _ = try g.RenderEffect.new(owner, self, showJumps);
        _ = try g.watch(owner, self, filterOf, scrollToTop, false);
        try self.world.watch();
        try self.spots.watch();
        try self.guides.watch();
    }

    fn placeOf(row: ?*c.GtkListBoxRow) usize {
        return @intFromPtr(c.g_object_get_data(@ptrCast(row), "zk-place")) - 1;
    }

    fn onSortRows(a: ?*c.GtkListBoxRow, b: ?*c.GtkListBoxRow, data: ?*anyopaque) callconv(.c) c_int {
        const self = of(data);
        const x = self.order[placeOf(a)];
        const y = self.order[placeOf(b)];
        return if (x < y) -1 else if (x > y) 1 else 0;
    }

    /// The order the list is in, and the line that says so. With a place open, or a
    /// trip being planned, the list runs nearest first from it and each row shows how far.
    fn showOrder(self: *Sidebar) anyerror!void {
        const places = self.app.map.places;
        var buf: [16]u8 = undefined;
        if (try self.app.anchor.get()) |selected| {
            const from = places[selected].at;
            for (places, self.order, self.rows, 0..) |place, *slot, row, i| {
                const metres = std.math.hypot(place.at.x - from.x, place.at.y - from.y);
                slot.* = metres;
                c.gtk_widget_set_visible(row.dist, @intFromBool(i != selected));
                if (i != selected) ui.setText(row.dist, straightLine(&buf, metres));
            }
            ui.setTextFmt(self.sort_note, "Nearest first \u{00B7} straight line from {s}", .{places[selected].name});
        } else {
            @memcpy(self.order, self.alphabetical);
            for (self.rows) |row| c.gtk_widget_set_visible(row.dist, 0);
            ui.setText(self.sort_note, "A to Z");
        }
        c.gtk_list_box_invalidate_sort(@ptrCast(self.list));
        // The selected row may have moved with the new order.
        if (self.reveal_row) |row| self.reveal(row);
    }

    /// "Open · Closes 9 PM" on every row whose hours are fully understood.
    /// It follows the clock, not the list, so scrolling the map costs nothing here.
    fn showOpen(self: *Sidebar) anyerror!void {
        const now = try self.app.now.get();
        var buf: [64]u8 = undefined;
        for (self.app.map.places, self.rows) |place, row| {
            const line = if (now) |moment| hours.describe(&buf, place.hours, moment) else null;
            c.gtk_widget_set_visible(row.status, @intFromBool(line != null));
            const status = line orelse continue;
            ui.setText(row.status, status.text);
            c.gtk_widget_remove_css_class(row.status, if (status.open) "closed" else "open");
            c.gtk_widget_add_css_class(row.status, if (status.open) "open" else "closed");
        }
    }

    const Filter = struct { query: state.Query, categories: mapdata.CategorySet, mode: state.ListMode };

    fn filterOf(self: *Sidebar) anyerror!Filter {
        return .{ .query = try self.app.query.get(), .categories = try self.app.categories.get(), .mode = try self.app.list_mode.get() };
    }

    /// A changed search, chip or tab starts the list from its top again.
    fn scrollToTop(self: *Sidebar, _: Filter, _: ?Filter) anyerror!void {
        c.gtk_adjustment_set_value(c.gtk_scrolled_window_get_vadjustment(@ptrCast(self.scroller)), 0);
    }

    fn of(data: ?*anyopaque) *Sidebar {
        return @ptrCast(@alignCast(data.?));
    }

    // ---- effects ----

    fn showList(self: *Sidebar) anyerror!void {
        const listed = try self.app.listed.get();
        var changed = listed.xorWith(self.rows_shown).iterator(.{});
        while (changed.next()) |i| c.gtk_widget_set_visible(self.rows[i].row, @intFromBool(listed.isSet(i)));
        self.rows_shown = listed;
    }

    fn showCount(self: *Sidebar) anyerror!void {
        const app = self.app;
        const n = (try app.listed.get()).count();
        const mode = try app.list_mode.get();
        const query = try app.query.get();
        const noun: []const u8 = if (n == 1) "place" else "places";
        const searching = mode != .saved and try app.searching.get();
        // Saved places around the world are listed above, by the world panel.
        var elsewhere: usize = 0;
        if (mode == .saved) {
            // Only the starred ones: a place kept for a guide alone is not under Saved.
            var book = try app.world.book.field(.saved).read();
            defer book.deinit();
            for (book.value.slice()) |*entry| elsewhere += @intFromBool(entry.starred);
        }
        if (mode == .saved) {
            var pins = try app.tools.pins.read();
            defer pins.deinit();
            for (pins.value.list.slice()) |*pin| elsewhere += @intFromBool(pin.saved);
        }
        const world_status = try app.world.status.get();
        if (mode == .saved) {
            if (elsewhere != 0) ui.setTextFmt(self.count, "{d} saved in Portland", .{n}) else ui.setTextFmt(self.count, "{d} saved {s}", .{ n, noun });
        } else if (query.len != 0) {
            const here = (try app.in_view.get()).count();
            // While the answer is on its way the old list stays, marked as such.
            // Portland's own places, listed while the map shows somewhere else, say where they are.
            if (searching) ui.setText(self.count, "Searching\u{2026}") else if (try app.world.away.get()) ui.setTextFmt(self.count, "In downtown Portland \u{00B7} {d} {s}", .{ n, if (n == 1) "result" else "results" }) else ui.setTextFmt(self.count, "{d} {s} \u{00B7} {d} on the map", .{ n, if (n == 1) "result" else "results", here });
        } else {
            const here = (try app.in_view.get()).count();
            if (here > n) {
                ui.setTextFmt(self.count, "Top {d} of {d} places on the map", .{ n, here });
            } else ui.setTextFmt(self.count, "{d} {s} on the map", .{ n, noun });
        }
        c.gtk_widget_set_visible(self.scroller, @intFromBool(n != 0));
        // With places of the world listed above, an empty Portland list needs no page of its own.
        // The same when the world panel is already saying how the search went.
        const world_listed = elsewhere != 0 or switch (world_status) {
            .ok, .waiting, .unsent, .empty, .limited, .slow, .failed => true,
            .idle, .coordinates, .offline => false,
        };
        c.gtk_widget_set_visible(self.empty, @intFromBool(n == 0 and !world_listed));
        c.gtk_widget_set_visible(self.count, @intFromBool(n != 0));
        c.gtk_widget_set_visible(self.sort_note, @intFromBool(n > 1));
        if (n != 0) return;
        if (searching) {
            ui.setText(self.empty_title, "Searching\u{2026}");
            ui.setText(self.empty_hint, "");
        } else if (mode != .saved and try app.search_failed.get()) {
            ui.setText(self.empty_title, "The search did not finish");
            ui.setText(self.empty_hint, "Change the text to search again.");
        } else if (mode != .saved and (try app.streets.get()).len != 0) {
            ui.setTextFmt(self.empty_title, "No places match \u{201C}{s}\u{201D}", .{query.text()});
            ui.setText(self.empty_hint, "Streets with that name are listed above.");
        } else if ((try app.matching.get()).count() == 0) {
            var jump_buf: [64]u8 = undefined;
            var jump_hits: [jump.max_hits]jump.Hit = undefined;
            const cities = jump.find(query.text(), &jump_buf, &jump_hits);
            if (cities.len != 0) {
                ui.setText(self.empty_title, "No places with that name");
                ui.setTextFmt(self.empty_hint, "Press Enter to go to {s}.", .{cities[0].title});
            } else if (query.len != 0) {
                ui.setTextFmt(self.empty_title, "Nothing matches \u{201C}{s}\u{201D}", .{query.text()});
                ui.setText(self.empty_hint, "Try a name, a street, or a word like \u{201C}pizza\u{201D} or \u{201C}outdoor\u{201D}.");
            } else {
                ui.setText(self.empty_title, "No places in these categories");
                ui.setText(self.empty_hint, "Switch a category off to see more.");
            }
        } else if (mode == .saved) {
            ui.setText(self.empty_title, if (query.len != 0) "No saved places match" else "No saved places yet");
            ui.setText(self.empty_hint, if (query.len != 0) "Clear the search to see everything you saved." else "Open a place and choose Save to keep it here.");
        } else {
            // Listed places come from the map that ships with the app, which is downtown Portland.
            const pane = try app.panes[try app.active_pane.get()].get() orelse try app.panes[0].get();
            const near = if (pane) |view| (try view.camera.get()).viewport(try view.size.get()).overlaps(app.map.bounds) else true;
            const close = if (pane) |view| state.Pane.pinsVisible(app.map.world, try view.camera.get()) else true;
            if (near and close) {
                ui.setText(self.empty_title, "Nothing here in this part of the map");
                ui.setText(self.empty_hint, "Zoom out or move the map to see more.");
            } else if (near) {
                ui.setText(self.empty_title, "Zoom in on Portland to list places");
                ui.setText(self.empty_hint, "Places to browse and save are in downtown Portland. They are listed once their pins are on the map.");
            } else {
                ui.setText(self.empty_title, "Search for a place anywhere");
                ui.setText(self.empty_hint, "Type a name, an address or coordinates above. Directions work anywhere: right-click the map, or open a place. Browsing by category and opening hours are for downtown Portland for now.");
            }
        }
    }

    fn showStreets(self: *Sidebar) anyerror!void {
        const found = try self.app.streets.get();
        // Streets are places to look at, not places to save: only the map tab lists them.
        const shown = found.len != 0 and try self.app.list_mode.get() == .in_view;
        c.gtk_widget_set_visible(self.streets, @intFromBool(shown));
        for (self.street_rows, 0..) |button, i| {
            c.gtk_widget_set_visible(button, @intFromBool(i < found.len));
            if (i >= found.len) continue;
            self.street_at[i] = found.items[i];
            ui.setText(ui.widget(c.gtk_button_get_child(@ptrCast(button))), self.app.map.lines[found.items[i].line].name);
        }
    }

    /// Cities and coordinates named by the search text. A lookup in a built-in
    /// list, so it is done here and now, with no worker and no network.
    fn showJumps(self: *Sidebar) anyerror!void {
        const query = try self.app.query.get();
        var hits = jump.find(query.text(), &self.jump_buf, &self.jump_hits);
        // Once the world has answered, its rows name the same cities: one Paris, not two.
        if (try self.app.world.status.get() == .ok and jump.coordinates(std.mem.trim(u8, query.text(), " \t")) == null) hits = hits[0..0];
        self.jump_count = hits.len;
        for (&self.jump_rows, 0..) |row, i| {
            c.gtk_widget_set_visible(row.button, @intFromBool(i < hits.len));
            if (i >= hits.len) continue;
            ui.setText(row.title, hits[i].title);
            ui.setText(row.note, hits[i].note);
        }
        c.gtk_widget_set_visible(self.jumps, @intFromBool(hits.len != 0));
    }

    fn goJump(self: *Sidebar, index: usize) void {
        if (index >= self.jump_count) return;
        const hit = self.jump_hits[index];
        // Typed coordinates are a place: the map goes there and its card opens.
        if (jump.coordinates(std.mem.trim(u8, (self.app.query.getUntracked() catch return).text(), " \t")) != null) {
            ui.report(self.app.world.visit(.fromCoordinates(hit.at.lat, hit.at.lon)));
        } else ui.report(self.app.jumpTo(hit.at.lat, hit.at.lon, hit.level));
        // The typed city has done its work; left there it would go on offering the same jump.
        c.gtk_editable_set_text(@ptrCast(self.search), "");
    }

    fn onJump(button: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        of(data).goJump(@intFromPtr(c.g_object_get_data(@ptrCast(button), "zk-jump")) - 1);
    }

    /// Enter in the search box: the highlighted row if there is one, else the
    /// first city or the typed coordinates, else the world is asked at once.
    fn onSearchEnter(_: ?*c.GtkSearchEntry, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.world.activate()) return;
        if (self.jump_count != 0) return self.goJump(0);
        ui.report(self.app.world.ask());
    }

    fn onSearchKey(_: ?*c.GtkEventControllerKey, keyval: c.guint, _: c.guint, _: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        const w = &self.app.world;
        switch (keyval) {
            c.GDK_KEY_Down, c.GDK_KEY_Up => {
                if ((w.listing.getUntracked() catch .none) == .none) return 0;
                ui.report(w.step(if (keyval == c.GDK_KEY_Down) 1 else -1));
                return 1;
            },
            c.GDK_KEY_Escape => {
                // The same two steps wherever the keyboard is: the card, then the text.
                if (self.shell.closeCard()) return 1;
                if (std.mem.span(c.gtk_editable_get_text(@ptrCast(self.search))).len == 0) return 0;
                c.gtk_editable_set_text(@ptrCast(self.search), "");
                return 1;
            },
            else => return 0,
        }
    }

    fn onSearchFocus(_: ?*c.GtkEventControllerFocus, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.world.focused.set(true));
    }

    fn onSearchBlur(_: ?*c.GtkEventControllerFocus, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.world.focused.set(false));
    }

    fn onStreet(button: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const index = @intFromPtr(c.g_object_get_data(@ptrCast(button), "zk-street")) - 1;
        ui.report(self.app.showStreet(self.street_at[index]));
        if (self.street_timer != 0) _ = c.g_source_remove(self.street_timer);
        self.street_timer = c.g_timeout_add(6000, onStreetShown, self);
    }

    /// A timer is an input like any other: it only writes the signal.
    fn onStreetShown(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        self.street_timer = 0;
        ui.report(self.app.marked_street.set(null));
        return 0;
    }

    fn showSelection(self: *Sidebar) anyerror!void {
        const list: *c.GtkListBox = @ptrCast(self.list);
        if (try self.app.selected.get()) |place| {
            // Reading `listed` keeps the highlight right when the row scrolls back into the list.
            if ((try self.app.listed.get()).isSet(place)) {
                const row = self.rows[place].row;
                c.gtk_list_box_select_row(list, @ptrCast(row));
                self.reveal(row);
                return;
            }
        }
        self.reveal_row = null;
        c.gtk_list_box_unselect_all(list);
    }

    /// Scrolls the list just far enough that `row` is fully visible. Rows may have
    /// just been shown, hidden or reordered, and a frame lays them out after its
    /// tick callbacks run, so this measures on the second frame from now.
    fn reveal(self: *Sidebar, row: *c.GtkWidget) void {
        self.reveal_row = row;
        self.reveal_wait = 2;
        if (self.reveal_tick == 0) self.reveal_tick = c.gtk_widget_add_tick_callback(self.list, onRevealTick, self, null);
    }

    fn onRevealTick(_: [*c]c.GtkWidget, _: ?*c.GdkFrameClock, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        self.reveal_wait -= 1;
        if (self.reveal_wait != 0) return 1;
        self.reveal_tick = 0;
        self.bringIntoView();
        return 0;
    }

    fn bringIntoView(self: *Sidebar) void {
        const row = self.reveal_row orelse return;
        var box: c.graphene_rect_t = undefined;
        if (c.gtk_widget_get_mapped(row) == 0 or c.gtk_widget_compute_bounds(row, self.list, &box) == 0) return;
        const scroll = c.gtk_scrolled_window_get_vadjustment(@ptrCast(self.scroller));
        const top = c.gtk_adjustment_get_value(scroll);
        const page = c.gtk_adjustment_get_page_size(scroll);
        const row_top: f64 = box.origin.y;
        const row_bottom: f64 = box.origin.y + box.size.height;
        if (row_top < top) c.gtk_adjustment_set_value(scroll, row_top) else if (row_bottom > top + page) c.gtk_adjustment_set_value(scroll, row_bottom - page);
    }

    fn showStars(self: *Sidebar) anyerror!void {
        const saved = try self.app.saved.get();
        for (self.rows, 0..) |row, i| c.gtk_widget_set_visible(row.star, @intFromBool(saved.isSet(i)));
    }

    fn showMode(self: *Sidebar) anyerror!void {
        const mode = try self.app.list_mode.get();
        c.gtk_toggle_button_set_active(@ptrCast(switch (mode) {
            .in_view => self.in_view,
            .saved => self.saved,
            .guides => self.guides_tab,
        }), 1);
        // The Guides tab shows its own page where the other two show their lists.
        c.gtk_widget_set_visible(self.lists, @intFromBool(mode != .guides));
    }

    fn showChips(self: *Sidebar) anyerror!void {
        const on = try self.app.categories.get();
        for (self.chips) |chip| c.gtk_toggle_button_set_active(@ptrCast(chip.button), @intFromBool(on.contains(chip.category)));
        // Typed words search every category, so the chips step back while there are any.
        const typing = (try self.app.query.get()).len != 0;
        if (typing) c.gtk_widget_add_css_class(self.chip_grid, "resting") else c.gtk_widget_remove_css_class(self.chip_grid, "resting");
        c.gtk_widget_set_tooltip_text(self.chip_grid, if (typing and on.count() != 0) "A typed search looks in every category" else null);
    }

    fn showHover(self: *Sidebar) anyerror!void {
        const hovered = try self.app.hovered.get();
        if (self.row_hovered) |old| c.gtk_widget_remove_css_class(self.rows[old].row, "hovered");
        if (hovered) |new| c.gtk_widget_add_css_class(self.rows[new].row, "hovered");
        self.row_hovered = hovered;
    }

    // ---- handlers ----

    fn onSearch(entry: ?*c.GtkSearchEntry, data: ?*anyopaque) callconv(.c) void {
        const text = c.gtk_editable_get_text(@ptrCast(entry));
        ui.report(of(data).app.query.set(.from(std.mem.span(text))));
        ui.report(of(data).app.world.typed(std.mem.span(text)));
    }

    fn onStopSearch(entry: ?*c.GtkSearchEntry, _: ?*anyopaque) callconv(.c) void {
        c.gtk_editable_set_text(@ptrCast(entry), "");
    }

    fn onChip(button: ?*c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        const chip: *Chip = @ptrCast(@alignCast(data.?));
        ui.report(chip.sidebar.app.setCategory(chip.category, c.gtk_toggle_button_get_active(button) != 0));
    }

    /// The chip's little badge: the same colour and pictogram as that category's pins.
    fn onDrawChip(_: [*c]c.GtkDrawingArea, cr: ?*c.cairo_t, w: c_int, h: c_int, data: ?*anyopaque) callconv(.c) void {
        const chip: *Chip = @ptrCast(@alignCast(data.?));
        render.drawBadge(cr.?, chip.category, @as(f64, @floatFromInt(w)) / 2, @as(f64, @floatFromInt(h)) / 2, @as(f64, @floatFromInt(@min(w, h))) / 2);
    }

    fn onMode(button: ?*c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (c.gtk_toggle_button_get_active(button) == 0) return;
        const mode: state.ListMode = if (ui.widget(button) == self.saved) .saved else if (ui.widget(button) == self.guides_tab) .guides else .in_view;
        if ((self.app.list_mode.getUntracked() catch return) != mode) ui.report(self.app.list_mode.set(mode));
    }

    fn onRowActivated(_: ?*c.GtkListBox, row: ?*c.GtkListBoxRow, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.showOnMap(@intCast(placeOf(row))));
    }

    fn onRowEnter(_: ?*c.GtkEventControllerMotion, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const row: *Row = @ptrCast(@alignCast(data.?));
        ui.report(row.sidebar.app.hoverRow(row.place));
    }

    fn onRowLeave(_: ?*c.GtkEventControllerMotion, data: ?*anyopaque) callconv(.c) void {
        const row: *Row = @ptrCast(@alignCast(data.?));
        const app = row.sidebar.app;
        if ((app.row_hover.getUntracked() catch null) == row.place) ui.report(app.hoverRow(null));
    }
};

/// "350 m", "1.2 km"
fn straightLine(buf: []u8, metres: f32) []const u8 {
    if (metres < 995) return std.mem.print(buf, "{d} m", .{@as(u32, @intFromFloat(@round(metres / 10) * 10))}) catch "";
    return std.mem.print(buf, "{d:.1} km", .{metres / 1000}) catch "";
}

/// "Restaurant · Thai": what a place is, from its OpenStreetMap tags. With
/// `with_branch`, a chain's branch name goes in the middle.
fn kindLine(buf: []u8, place: mapdata.Place, with_branch: bool) []const u8 {
    var len: usize = 0;
    const parts = [_][]const u8{ place.kind, if (with_branch) place.branch else "", place.detail };
    for (parts) |part| {
        if (part.len == 0) continue;
        // "Café · Coffee shop" says the same thing twice.
        if (len != 0 and std.ascii.findIgnoreCase(buf[0..len], part) != null) continue;
        const sep: []const u8 = if (len == 0) "" else " \u{00B7} ";
        const start = len + sep.len;
        const text = std.mem.print(buf[len..], "{s}{s}", .{ sep, part }) catch break;
        len += text.len;
        buf[start] = std.ascii.toUpper(buf[start]);
    }
    return buf[0..len];
}

// ---------------------------------------------------------------------------

const Details = struct {
    const width = 300;

    app: *App,
    display: *c.GtkWidget,
    root: *c.GtkWidget,
    title: *c.GtkWidget,
    kind: *c.GtkWidget,
    chips: *c.GtkWidget,
    chip: [5]*c.GtkWidget,
    address_head: *c.GtkWidget,
    address: *c.GtkWidget,
    hours_head: *c.GtkWidget,
    status: *c.GtkWidget,
    hours: *c.GtkWidget,
    contact_head: *c.GtkWidget,
    phone: *c.GtkWidget,
    website: *c.GtkWidget,
    osm: *c.GtkWidget,
    save: *c.GtkWidget,
    copy_address: *c.GtkWidget,
    copy_coords: *c.GtkWidget,
    add_to_trip: *c.GtkWidget,
    notice_timer: c.guint = 0,
    keeper: guides_ui.Keeper = undefined,

    fn subject(ctx: *anyopaque) anyerror!guides_mod.Subject {
        const self: *Details = @ptrCast(@alignCast(ctx));
        const index = try self.app.selected.get() orelse return .none;
        return .{ .place = world_mod.World.fromBundled(self.app.map, index) };
    }

    fn build(self: *Details, shell: *Shell) void {
        self.* = .{
            .app = shell.app,
            .display = shell.window,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 3),
            .title = ui.label("", "title"),
            .kind = ui.label("", "kind"),
            .chips = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 5),
            .chip = undefined,
            .address_head = ui.label("ADDRESS", "section"),
            .address = ui.label("", "body"),
            .hours_head = ui.label("HOURS", "section"),
            .status = ui.label("", "status"),
            .hours = ui.label("", "body"),
            .contact_head = ui.label("CONTACT", "section"),
            .phone = ui.label("", "body"),
            .website = ui.widget(c.gtk_link_button_new("")),
            .osm = ui.label("", "osm"),
            .save = ui.widget(c.gtk_button_new_with_label("Save")),
            .copy_address = ui.widget(c.gtk_button_new_with_label("Copy Address")),
            .copy_coords = ui.widget(c.gtk_button_new_with_label("Copy Coordinates")),
            .add_to_trip = ui.widget(c.gtk_button_new_with_label("Add to Trip")),
        };
        const root = self.root;
        ui.addClass(root, "card");
        ui.addClass(root, "details");
        c.gtk_widget_set_halign(root, c.GTK_ALIGN_START);
        c.gtk_widget_set_valign(root, c.GTK_ALIGN_START);
        c.gtk_widget_set_size_request(root, width, -1);
        c.gtk_widget_set_visible(root, 0);

        const head = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
        c.gtk_label_set_wrap(@ptrCast(self.title), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.title), 22);
        c.gtk_widget_set_hexpand(self.title, 1);
        ui.append(head, self.title);
        const close = ui.widget(c.gtk_button_new_with_label("\u{2715}"));
        ui.addClass(close, "close");
        c.gtk_widget_set_valign(close, c.GTK_ALIGN_START);
        c.gtk_widget_set_tooltip_text(close, "Close (Esc)");
        ui.a11yName(close, "Close details");
        ui.connect(close, "clicked", onClose, self);
        ui.append(head, close);
        ui.append(root, head);
        c.gtk_label_set_wrap(@ptrCast(self.kind), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.kind), 34);
        ui.append(root, self.kind);

        c.gtk_widget_set_margin_top(self.chips, 8);
        for (&self.chip) |*chip| {
            chip.* = ui.label("", "chip");
            ui.append(self.chips, chip.*);
        }
        ui.append(root, self.chips);

        inline for (.{ "address", "hours", "phone" }) |field| {
            c.gtk_label_set_wrap(@ptrCast(@field(self, field)), 1);
            c.gtk_label_set_max_width_chars(@ptrCast(@field(self, field)), 34);
            c.gtk_label_set_selectable(@ptrCast(@field(self, field)), 1);
        }
        ui.append(root, self.hours_head);
        ui.append(root, self.status);
        ui.append(root, self.hours);
        ui.append(root, self.address_head);
        ui.append(root, self.address);
        ui.append(root, self.contact_head);
        ui.append(root, self.phone);
        ui.addClass(self.website, "link");
        c.gtk_widget_set_halign(self.website, c.GTK_ALIGN_START);
        ui.append(root, self.website);

        const actions = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
        ui.addClass(actions, "actions");
        c.gtk_box_set_homogeneous(@ptrCast(actions), 1);
        ui.addClass(self.save, "save");
        ui.connect(self.save, "clicked", onSave, self);
        ui.append(actions, self.save);
        const reveal = ui.widget(c.gtk_button_new_with_label("Show on Map"));
        c.gtk_widget_set_tooltip_text(reveal, "Bring this place back into view");
        ui.connect(reveal, "clicked", onShow, self);
        ui.append(actions, reveal);
        ui.append(root, actions);

        ui.addClass(self.add_to_trip, "add-to-trip");
        ui.connect(self.add_to_trip, "clicked", onAddToTrip, self);
        ui.append(root, self.add_to_trip);
        self.keeper.build(shell.app, self, subject);
        ui.append(root, self.keeper.root);

        const copies = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
        ui.addClass(copies, "actions");
        ui.addClass(copies, "copies");
        c.gtk_box_set_homogeneous(@ptrCast(copies), 1);
        c.gtk_widget_set_tooltip_text(self.copy_address, "Copy the street address to the clipboard");
        c.gtk_widget_set_tooltip_text(self.copy_coords, "Copy latitude and longitude to the clipboard");
        ui.connect(self.copy_address, "clicked", onCopyAddress, self);
        ui.connect(self.copy_coords, "clicked", onCopyCoords, self);
        ui.append(copies, self.copy_address);
        ui.append(copies, self.copy_coords);
        ui.append(root, copies);
        ui.append(root, self.osm);
    }

    /// Stops the pending "copied" timer. Call before the app's signals are disposed.
    fn deinit(self: *Details) void {
        if (self.notice_timer != 0) _ = c.g_source_remove(self.notice_timer);
        self.notice_timer = 0;
    }

    fn watch(self: *Details) !void {
        _ = try g.RenderEffect.new(self.app.owner, self, show);
        _ = try g.RenderEffect.new(self.app.owner, self, showHours);
        _ = try g.RenderEffect.new(self.app.owner, self, showNotice);
        _ = try g.RenderEffect.new(self.app.owner, self, showTripButton);
        try self.keeper.watch(self.app.owner);
    }

    /// Says whether this place is already a visit, and stops at a full trip.
    fn showTripButton(self: *Details) anyerror!void {
        const index = try self.app.selected.get() orelse return;
        const seq = try self.app.trips.sequence.get();
        var visits: usize = 0;
        for (seq.place[0..seq.len]) |place| {
            if (place == index) visits += 1;
        }
        const full = seq.len == trip.max_stops;
        c.gtk_widget_set_sensitive(self.add_to_trip, @intFromBool(!full));
        c.gtk_button_set_label(@ptrCast(self.add_to_trip), if (full) "Trip Is Full" else if (visits == 0) "+ Add to Trip" else "+ Add Another Visit");
        c.gtk_widget_set_tooltip_text(self.add_to_trip, if (full) "A trip holds 24 visits" else if (visits == 0) "Add a visit to this place at the end of the trip" else "This place is already in the trip. Add one more visit to it.");
    }

    fn of(data: ?*anyopaque) *Details {
        return @ptrCast(@alignCast(data.?));
    }

    fn show(self: *Details) anyerror!void {
        const selected = try self.app.selected.get();
        c.gtk_widget_set_visible(self.root, @intFromBool(selected != null));
        const index = selected orelse return;
        const place = self.app.map.places[index];
        const saved = (try self.app.saved.get()).isSet(index);
        var buf: [512]u8 = undefined;

        ui.setText(self.title, place.name);
        var kind_buf: [200]u8 = undefined;
        var escaped: [400]u8 = undefined;
        const markup = try std.mem.printSentinel(&buf, "<span foreground=\"{s}\">{s}</span>", .{
            render.categoryTextHex(place.category), escapeMarkup(&escaped, kindLine(&kind_buf, place, true)),
        }, 0);
        c.gtk_label_set_markup(@ptrCast(self.kind), markup.ptr);

        const chips = [_]struct { bool, []const u8 }{
            .{ place.wifi, if (place.wifi_free) "Free Wi-Fi" else "Wi-Fi" },
            .{ place.outdoor, "Outdoor seating" },
            .{ place.takeaway, "Takeaway" },
            .{ place.wheelchair, "Step-free" },
            .{ place.toilets, "Restrooms" },
        };
        var shown: usize = 0;
        var used: usize = 0;
        for (chips, self.chip) |chip, widget| {
            // Keep the row inside the card: stop adding chips once it would overflow.
            const fits = chip[0] and used + chip[1].len <= 30;
            c.gtk_widget_set_visible(widget, @intFromBool(fits));
            if (!fits) continue;
            ui.setText(widget, chip[1]);
            used += chip[1].len + 3;
            shown += 1;
        }
        c.gtk_widget_set_visible(self.chips, @intFromBool(shown != 0));

        const has_address = place.street.len != 0 or place.city.len != 0;
        c.gtk_widget_set_visible(self.address_head, @intFromBool(has_address));
        c.gtk_widget_set_visible(self.address, @intFromBool(has_address));
        c.gtk_widget_set_sensitive(self.copy_address, @intFromBool(place.street.len != 0));
        if (place.street.len != 0 and place.city.len != 0)
            ui.setTextFmt(self.address, "{s}\n{s}", .{ place.street, place.city })
        else
            ui.setTextFmt(self.address, "{s}{s}", .{ place.street, place.city });

        const has_contact = place.phone.len != 0 or place.website.len != 0;
        c.gtk_widget_set_visible(self.contact_head, @intFromBool(has_contact));
        c.gtk_widget_set_visible(self.phone, @intFromBool(place.phone.len != 0));
        ui.setText(self.phone, place.phone);
        c.gtk_widget_set_visible(self.website, @intFromBool(place.website.len != 0));
        if (place.website.len != 0) {
            const uri = try std.mem.printSentinel(&buf, "{s}", .{place.website}, 0);
            c.gtk_link_button_set_uri(@ptrCast(self.website), uri.ptr);
            var shown_uri: []const u8 = place.website;
            inline for (.{ "https://", "http://", "www." }) |prefix| {
                if (std.mem.startsWith(u8, shown_uri, prefix)) shown_uri = shown_uri[prefix.len..];
            }
            const text = try std.mem.printSentinel(&buf, "{s}", .{std.mem.trimEnd(u8, shown_uri, "/")}, 0);
            c.gtk_button_set_label(@ptrCast(self.website), text.ptr);
            // A long address ends in an ellipsis instead of running out of the card.
            const link_text = c.gtk_button_get_child(@ptrCast(self.website));
            c.gtk_label_set_ellipsize(@ptrCast(link_text), c.PANGO_ELLIPSIZE_END);
            c.gtk_label_set_max_width_chars(@ptrCast(link_text), 30);
        }

        const saving = try self.app.saving.get();
        const in_file = (try self.app.in_file.get()).saved.isSet(index);
        c.gtk_button_set_label(@ptrCast(self.save), if (saved) saving.savedLabel(in_file) else "\u{2606} Save");
        c.gtk_widget_set_tooltip_text(self.save, if (!saved) "Keep this place in Saved" else saving.tip(in_file, "Remove from your saved places"));
        if (saved) c.gtk_widget_add_css_class(self.save, "saved") else c.gtk_widget_remove_css_class(self.save, "saved");
        ui.setTextFmt(self.osm, "OpenStreetMap {t} {d}", .{ place.key.kind, place.key.id });
    }

    /// The open-or-closed line. It reads the clock signal, so it turns over by
    /// itself at closing time while the card stays open.
    fn showHours(self: *Details) anyerror!void {
        const index = try self.app.selected.get() orelse return;
        const place = self.app.map.places[index];
        var buf: [512]u8 = undefined;
        // A bus stop or a park with no hours mapped simply has no hours section.
        const expects_hours = place.category != .transit and place.category != .parks;
        const has_section = place.hours.len != 0 or expects_hours;
        c.gtk_widget_set_visible(self.hours_head, @intFromBool(has_section));
        c.gtk_widget_set_visible(self.hours, @intFromBool(has_section));
        c.gtk_widget_remove_css_class(self.hours, "missing");
        if (place.hours.len == 0) {
            c.gtk_widget_set_visible(self.status, 0);
            c.gtk_widget_add_css_class(self.hours, "missing");
            ui.setText(self.hours, "Hours not listed");
            return;
        }
        ui.setText(self.hours, formatHours(&buf, place.hours));
        // Only hours this app fully understands get an open/closed line. Anything
        // else (holidays, seasons, "by appointment") is shown as written above.
        const now = try self.app.now.get();
        const status = if (now) |moment| hours.describe(&buf, place.hours, moment) else null;
        c.gtk_widget_set_visible(self.status, @intFromBool(status != null));
        if (status) |line| {
            ui.setText(self.status, line.text);
            c.gtk_widget_remove_css_class(self.status, if (line.open) "closed" else "open");
            c.gtk_widget_add_css_class(self.status, if (line.open) "open" else "closed");
        }
    }

    /// A copy button says "Copied" for a moment.
    fn showNotice(self: *Details) anyerror!void {
        const notice = try self.app.notice.get();
        c.gtk_button_set_label(@ptrCast(self.copy_address), if (notice == .address) "\u{2713} Copied" else "Copy Address");
        c.gtk_button_set_label(@ptrCast(self.copy_coords), if (notice == .coordinates) "\u{2713} Copied" else "Copy Coordinates");
    }

    fn onClose(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.select(null));
    }

    fn onSave(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const app = of(data).app;
        if (app.selected.getUntracked() catch null) |place| ui.report(app.toggleSaved(place));
    }

    fn onShow(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const app = of(data).app;
        if (app.selected.getUntracked() catch null) |place| ui.report(app.showOnMap(place));
    }

    fn onAddToTrip(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const app = of(data).app;
        if (app.selected.getUntracked() catch null) |place| ui.report(app.addToTrip(place));
    }

    fn onCopyAddress(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const index = (self.app.selected.getUntracked() catch null) orelse return;
        const place = self.app.map.places[index];
        var buf: [400]u8 = undefined;
        const sep: []const u8 = if (place.street.len != 0 and place.city.len != 0) ", " else "";
        const text = std.mem.printSentinel(&buf, "{s}{s}{s}", .{ place.street, sep, place.city }, 0) catch return;
        self.copy(text, .address);
    }

    fn onCopyCoords(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const index = (self.app.selected.getUntracked() catch null) orelse return;
        const at = self.app.map.latLon(self.app.map.places[index].at);
        var buf: [64]u8 = undefined;
        const text = std.mem.printSentinel(&buf, "{d:.5}, {d:.5}", .{ at.lat, at.lon }, 0) catch return;
        self.copy(text, .coordinates);
    }

    /// Puts text on the system clipboard and writes the notice input; the buttons
    /// follow that signal.
    fn copy(self: *Details, text: [:0]const u8, notice: state.Notice) void {
        c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(self.display), text.ptr);
        ui.report(self.app.notice.set(notice));
        if (self.notice_timer != 0) _ = c.g_source_remove(self.notice_timer);
        self.notice_timer = c.g_timeout_add(1600, onNoticeDone, self);
    }

    fn onNoticeDone(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        self.notice_timer = 0;
        ui.report(self.app.notice.set(.none));
        return 0;
    }
};

/// Makes text safe inside Pango markup.
fn escapeMarkup(buf: []u8, text: []const u8) []const u8 {
    var len: usize = 0;
    for (text) |ch| {
        const piece: []const u8 = switch (ch) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            else => &.{ch},
        };
        if (len + piece.len > buf.len) break;
        @memcpy(buf[len..][0..piece.len], piece);
        len += piece.len;
    }
    return buf[0..len];
}

/// Turns OSM `opening_hours` into readable lines: one rule per line, day names spelled out.
fn formatHours(buf: []u8, raw: []const u8) []const u8 {
    const days = [_][2][]const u8{
        .{ "Mo", "Mon" }, .{ "Tu", "Tue" }, .{ "We", "Wed" }, .{ "Th", "Thu" },
        .{ "Fr", "Fri" }, .{ "Sa", "Sat" }, .{ "Su", "Sun" }, .{ "PH", "Holidays" },
    };
    var len: usize = 0;
    var i: usize = 0;
    outer: while (i < raw.len and len + 12 < buf.len) {
        const before_ok = i == 0 or !std.ascii.isAlphabetic(raw[i - 1]);
        const after_ok = i + 2 >= raw.len or !std.ascii.isAlphabetic(raw[i + 2]);
        if (before_ok and after_ok and i + 2 <= raw.len) for (days) |day| {
            if (std.mem.eql(u8, raw[i .. i + 2], day[0])) {
                @memcpy(buf[len..][0..day[1].len], day[1]);
                len += day[1].len;
                i += 2;
                continue :outer;
            }
        };
        if (raw[i] == ';') {
            buf[len] = '\n';
            len += 1;
            i += 1;
            while (i < raw.len and raw[i] == ' ') i += 1;
            continue;
        }
        if (raw[i] == ',' and i + 1 < raw.len and raw[i + 1] != ' ') {
            buf[len] = ',';
            buf[len + 1] = ' ';
            len += 2;
        } else if (raw[i] == '-') {
            // Between day names the dash gets hair spaces. GTK 4.24 with Adwaita Sans
            // shaves the top pixel row off a whole line that has an en dash right before a "T".
            const before_day = i + 1 < raw.len and std.ascii.isAlphabetic(raw[i + 1]);
            const dash = if (before_day) "\u{200A}\u{2013}\u{200A}" else "\u{2013}";
            @memcpy(buf[len..][0..dash.len], dash);
            len += dash.len;
        } else {
            buf[len] = raw[i];
            len += 1;
        }
        i += 1;
    }
    return buf[0..len];
}

test "opening hours read naturally" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("Mon\u{200A}\u{2013}\u{200A}Fri 07:00\u{2013}17:00\nSat, Sun 08:00\u{2013}16:00", formatHours(&buf, "Mo-Fr 07:00-17:00; Sa,Su 08:00-16:00"));
}

// ---------------------------------------------------------------------------

/// The small whole-area map with each open pane's viewport drawn on it.
const Overview = struct {
    app: *App,
    owner: g.Owner,
    root: *c.GtkWidget,
    area: *c.GtkWidget,
    /// The whole planet, painted once per size and look and reused every frame.
    base: ?*c.cairo_surface_t = null,
    base_size: geo.Size = .{},
    base_look: prefs.Look = .{},
    /// The planet's tile, which ships with the app. Null if it could not be read.
    planet: ?wt.mvt.Tile = null,
    signals: ui.Connections = .{},

    const height = 204;

    fn create(shell: *Shell) !*Overview {
        const self = try shell.gpa.create(Overview);
        errdefer shell.gpa.destroy(self);
        const owner = try shell.app.owner.child();
        errdefer owner.deinit();
        self.* = .{
            .app = shell.app,
            .owner = owner,
            .root = ui.widget(c.gtk_overlay_new()),
            .area = ui.widget(c.gtk_drawing_area_new()),
        };
        if (shell.app.world_hub) |hub| self.planet = hub.wholePlanet(shell.app.worker.io, shell.gpa) catch null;
        errdefer if (self.planet) |*planet| planet.deinit();
        ui.addClass(self.root, "card");
        ui.addClass(self.root, "overview");
        c.gtk_widget_set_overflow(self.root, c.GTK_OVERFLOW_HIDDEN);
        c.gtk_widget_set_size_request(self.area, -1, height);
        ui.a11yName(self.area, "Overview map");
        c.gtk_widget_set_tooltip_text(self.area, "Click or drag to move the map");
        c.gtk_widget_set_cursor_from_name(self.area, "crosshair");
        c.gtk_drawing_area_set_draw_func(@ptrCast(self.area), onDraw, self, null);
        c.gtk_overlay_set_child(@ptrCast(self.root), self.area);

        errdefer self.signals.disconnectAll();
        const drag = c.gtk_gesture_drag_new();
        self.signals.connect(drag, "drag-begin", onDragBegin, self);
        self.signals.connect(drag, "drag-update", onDragUpdate, self);
        c.gtk_widget_add_controller(self.area, @ptrCast(drag));

        const close = ui.widget(c.gtk_button_new_with_label("\u{2715}"));
        c.gtk_widget_set_halign(close, c.GTK_ALIGN_END);
        c.gtk_widget_set_valign(close, c.GTK_ALIGN_START);
        c.gtk_widget_set_tooltip_text(close, "Close the overview");
        ui.a11yName(close, "Close overview");
        self.signals.connect(close, "clicked", onClose, self);
        c.gtk_overlay_add_overlay(@ptrCast(self.root), close);

        // It sits under the place list, clear of both maps.
        _ = c.g_object_ref_sink(self.root);
        ui.append(shell.sidebar.root, self.root);
        errdefer {
            c.gtk_box_remove(@ptrCast(shell.sidebar.root), self.root);
            c.g_object_unref(self.root);
        }
        _ = try g.RenderEffect.new(owner, self, repaint);
        _ = try g.ImmediateEffect.new(owner, self, repaintLook);
        return self;
    }

    fn destroy(self: *Overview, shell: *Shell) void {
        self.owner.deinit();
        self.signals.disconnectAll();
        c.gtk_drawing_area_set_draw_func(@ptrCast(self.area), null, null, null);
        c.gtk_box_remove(@ptrCast(shell.sidebar.root), self.root);
        c.g_object_unref(self.root);
        if (self.base) |base| c.cairo_surface_destroy(base);
        if (self.planet) |*planet| planet.deinit();
        shell.gpa.destroy(self);
    }

    fn of(data: ?*anyopaque) *Overview {
        return @ptrCast(@alignCast(data.?));
    }

    // The window publishes this at the start of the frame. Invalidate this
    // view before the write returns, while GTK can still paint it this frame.
    fn repaintLook(self: *Overview) anyerror!void {
        _ = try self.app.look_shown.get();
        c.gtk_widget_queue_draw(self.area);
    }

    fn repaint(self: *Overview) anyerror!void {
        _ = try self.app.active_pane.get();
        for (self.app.panes) |slot| if (try slot.get()) |pane| {
            _ = try pane.viewport.get();
        };
        c.gtk_widget_queue_draw(self.area);
    }

    /// The overview shows the Mercator square across its width, cut to its
    /// height about the middle latitudes. This is how far down the square the top edge is.
    fn lift(size: geo.Size) f32 {
        return @max(0, (size.w - size.h) * 0.42);
    }

    /// A spot on the planet (as fractions of the Mercator square) in overview pixels.
    fn place(size: geo.Size, at: geo.World.Spot) geo.Point {
        return .{ .x = @floatCast(at.x * size.w), .y = @as(f32, @floatCast(at.y * size.w)) - lift(size) };
    }

    fn onDraw(_: [*c]c.GtkDrawingArea, cr: ?*c.cairo_t, w: c_int, h: c_int, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const size: geo.Size = .{ .w = @floatFromInt(w), .h = @floatFromInt(h) };
        const look = self.app.look_shown.getUntracked() catch prefs.Look{};
        if (self.base == null or !std.meta.eql(self.base_size, size) or !std.meta.eql(self.base_look, look)) {
            if (self.base) |old| c.cairo_surface_destroy(old);
            // Match the window's pixel density so the cached map stays sharp.
            const base = c.cairo_surface_create_similar(c.cairo_get_target(cr), c.CAIRO_CONTENT_COLOR, w, h).?;
            const paint = c.cairo_create(base).?;
            defer c.cairo_destroy(paint);
            const pal = carto.Palette.of(look);
            c.cairo_set_source_rgb(paint, pal.water.r, pal.water.g, pal.water.b);
            c.cairo_paint(paint);
            if (self.planet) |*planet| {
                c.cairo_translate(paint, 0, -lift(size));
                carto.draw(paint, planet, .{ .zoom = 0, .side = size.w, .look = look });
            }
            self.base = base;
            self.base_size = size;
            self.base_look = look;
        }
        c.cairo_set_source_surface(cr, self.base, 0, 0);
        c.cairo_paint(cr);
        const active = self.app.active_pane.getUntracked() catch 0;
        const world = self.app.map.world;
        // The active pane's box is drawn last so it stays on top.
        for ([_]bool{ false, true }) |active_pass| {
            for (self.app.panes, 0..) |slot, i| {
                const pane = (slot.getUntracked() catch null) orelse continue;
                if ((i == active) != active_pass) continue;
                const viewport = pane.viewport.getUntracked() catch continue;
                const a = place(size, world.unit(.{ .x = viewport.x0, .y = viewport.y0 }));
                const b = place(size, world.unit(.{ .x = viewport.x1, .y = viewport.y1 }));
                render.drawOverviewBox(cr.?, size, a, b, @intCast(i), i == active);
            }
        }
    }

    /// Centres the active pane on the overview point that was pressed or dragged to.
    /// A flight in progress stops: the hand on the overview wins.
    fn steer(self: *Overview, x: f64, y: f64) !void {
        const size: geo.Size = .{ .w = @floatFromInt(c.gtk_widget_get_width(self.area)), .h = @floatFromInt(c.gtk_widget_get_height(self.area)) };
        if (size.w < 1) return;
        const spot = self.app.map.world.fromUnit(.{
            .x = std.math.clamp(x / size.w, 0, 1),
            .y = std.math.clamp((y + lift(size)) / size.w, 0, 1),
        });
        const active = try self.app.active_pane.getUntracked();
        const pane = try self.app.panes[active].getUntracked() orelse return;
        const cam = try pane.camera.getUntracked();
        try pane.steer(.{ .x = spot.x, .y = spot.y, .zoom = cam.zoom });
    }

    fn onDragBegin(_: ?*c.GtkGestureDrag, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).steer(x, y));
    }

    fn onDragUpdate(gesture: ?*c.GtkGestureDrag, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) void {
        var x: f64 = 0;
        var y: f64 = 0;
        _ = c.gtk_gesture_drag_get_start_point(gesture, &x, &y);
        ui.report(of(data).steer(x + dx, y + dy));
    }

    fn onClose(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.show_overview.set(false));
    }
};
