//! Owns the Maps window: which parts it is made of, where they stand and which are open.
//!
//! Each part owns its widgets and follows the app's signals through its own
//! effects. Handlers only call `state.App` input methods.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const g = @import("reactive_graph");
const geo = @import("../geo.zig");
const render = @import("../portland/render.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const MapPane = @import("../pane/pane.zig").MapPane;
const TripPanel = @import("../trips/trip_panel.zig").TripPanel;
const prefs = @import("../prefs.zig");
const Header = @import("header.zig").Header;
const PrefsDialog = @import("prefs_dialog.zig").PrefsDialog;
const areas_ui = @import("../offline/areas_ui.zig");
const trip = @import("../trips/trip.zig");
const world_ui = @import("../places/world_ui.zig");
const tools_ui = @import("../points/tools_ui.zig");
const tools_mod = @import("../points/tools.zig");
const Overview = @import("overview.zig").Overview;
const SaveNotice = @import("save_notice.zig").SaveNotice;
const Bridge = @import("../bridge.zig").Bridge;
const Sidebar = @import("sidebar.zig").Sidebar;
const Details = @import("../portland/place_card.zig").Details;
const App = state.App;

/// Every view's styles, read as one sheet. The order is the cascade: where two
/// rules weigh the same the later one wins, so the shared theme comes first.
const stylesheet = @embedFile("../theme.css") ++
    @embedFile("shell.css") ++
    @embedFile("../pane/pane.css") ++
    @embedFile("../portland/portland.css") ++
    @embedFile("../offline/offline.css") ++
    @embedFile("../trips/trips.css") ++
    @embedFile("../places/places.css") ++
    @embedFile("../points/points.css") ++
    @embedFile("../guides/guides.css");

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
    save_notice: SaveNotice = .{},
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
        c.gtk_widget_set_vexpand(body, 1);
        ui.append(column, body);
        c.gtk_scrolled_window_set_child(@ptrCast(frame), column);
        c.gtk_window_set_child(window, frame);
        const notice = try self.save_notice.open(app);
        errdefer self.closeSaveNotice();
        c.gtk_box_prepend(@ptrCast(column), notice);
        Bridge.fromWorker(app.worker).document = &self.save_notice.doc;
        try self.sidebar.build(gpa, app, .{ .ctx = self, .call = closeCard });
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

        self.details.build(app, self.window);
        c.gtk_overlay_add_overlay(@ptrCast(self.main.root), self.details.root);
        self.world_card.build(app, self.window);
        c.gtk_overlay_add_overlay(@ptrCast(self.main.root), self.world_card.root);
        self.pin_card.build(app, self.window);
        c.gtk_overlay_add_overlay(@ptrCast(self.main.root), self.pin_card.root);
        self.measure_bar.build(app);
        c.gtk_overlay_add_overlay(@ptrCast(self.main.root), self.measure_bar.root);
        self.toast.build(app);
        c.gtk_overlay_add_overlay(@ptrCast(self.main.root), self.toast.root);
        self.main.motion.covered_left = Details.width + 24;
        self.main.motion.card_cover = world_ui.Card.width + 24;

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
        if (self.overview) |overview| overview.destroy();
        self.overview = null;
        if (self.compare) |compare| {
            c.gtk_paned_set_end_child(@ptrCast(self.paned), null);
            compare.destroy();
        }
        self.compare = null;
        c.gtk_paned_set_start_child(@ptrCast(self.paned), null);
        self.main.destroy();
        self.closeSaveNotice();
    }

    fn closeSaveNotice(self: *Shell) void {
        if (self.save_notice.host == null) return;
        Bridge.fromWorker(self.app.worker).document = null;
        self.save_notice.close();
    }

    /// Destroys the window and frees the shell. The app owner, which holds the
    /// shell's own effects, must already be disposed.
    pub fn destroy(self: *Shell) void {
        self.closeSaveNotice();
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
        c.gtk_css_provider_load_from_string(provider, stylesheet);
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
        const shown = (self.app.looks.shown.getUntracked() catch prefs.Look{}).dark;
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
        const width = try app.layout.width.get();
        const directions = try app.trips.show.get();
        var need: u16 = Sidebar.width + comfortable_map;
        if (directions) need += TripPanel.width;
        if (try app.layout.compare.get()) need += comfortable_map;
        const room = width == 0 or width >= need;
        try state.Prefs.choose(app.layout.room, room);
        // Insisting lasts while the window is narrow, and gives way to directions opened after it.
        if (try app.layout.forced.get() and (room or directions)) try app.layout.forced.set(false);
        c.gtk_widget_set_visible(self.sidebar.root, @intFromBool(try app.layout.sidebarOn()));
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
        ui.report(state.Prefs.choose(self.app.layout.width, @as(u16, @intFromFloat(std.math.clamp(inside, 0, 65535)))));
    }

    /// The window's own colours follow the map's: `theme.css` keys them on this class.
    ///
    /// The look on show changed. The maps draw it in the main window's next
    /// frame, so the colours change at the start of that same frame, not here:
    /// changed here, another window of the app (Preferences, which has its own
    /// frames) could repaint in the new colours before the map has.
    fn showDark(self: *Shell) anyerror!void {
        _ = try self.app.looks.due.get();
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
        const due = self.app.looks.due.getUntracked() catch return;
        const was = self.app.looks.shown.getUntracked() catch return;
        if (!std.meta.eql(due, was)) ui.report(self.app.looks.shown.set(due));
        self.readSystem();
        const dark = due.dark;
        if (dark) c.gtk_widget_add_css_class(self.window, "dark") else c.gtk_widget_remove_css_class(self.window, "dark");
        self.prefs_dialog.dress(dark);
    }

    /// The button is there when asked for in the menu, and whenever there is an area to look after.
    fn showAreasButton(self: *Shell) anyerror!void {
        const wanted = try self.app.layout.regions.get();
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
        const wanted = try self.app.layout.overview.get();
        if (wanted and self.overview == null) {
            self.overview = try Overview.create(self.gpa, self.app, self.sidebar.root);
        } else if (!wanted) if (self.overview) |overview| {
            self.overview = null;
            overview.destroy();
        };
    }

    /// Mounts the comparison map while its switch is on, starting from the main view.
    fn showCompare(self: *Shell) anyerror!void {
        const wanted = try self.app.layout.compare.get();
        if (wanted and self.compare == null) {
            const from = try self.main.state.camera.getUntracked();
            const pane = try MapPane.create(self.gpa, self.app, 1, .{ .x = from.x, .y = from.y, .zoom = from.zoom * 0.5 }, &self.fonts);
            self.compare = pane;
            pane.motion.card_cover = world_ui.Card.width + 24;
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
        if (!try self.app.layout.sidebarOn()) try self.app.toggleSidebar();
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
    fn closeCard(ctx: *anyopaque) bool {
        const self = of(ctx);
        if ((self.app.browse.selected.getUntracked() catch null) != null) {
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
        ui.report(of(data).app.layout.compare.set(false));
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
        if (ctrl and keyval == c.GDK_KEY_z and (self.app.browse.list_mode.getUntracked() catch .in_view) == .guides) {
            if (self.app.guides.undo() catch false) return 1;
        }
        if (ctrl and keyval == c.GDK_KEY_q) {
            c.gtk_window_close(@ptrCast(self.window));
            return 1;
        }
        if (keyval == c.GDK_KEY_Menu or (keyval == c.GDK_KEY_F10 and mods & c.GDK_SHIFT_MASK != 0)) {
            // Wherever the keyboard is: the menu for the map last touched.
            const active = self.app.active_pane.getUntracked() catch 0;
            (if (active == 1) self.compare orelse self.main else self.main).gestures.openMenuByKey();
            return 1;
        }
        if (keyval == c.GDK_KEY_Escape) {
            // First Esc puts out a lit turn; then it closes the card that is open; with none open it clears the search.
            if ((self.app.trips.turn.getUntracked() catch null) != null) {
                ui.report(self.app.trips.showTurn(null));
                return 1;
            }
            if (!closeCard(self)) c.gtk_editable_set_text(@ptrCast(self.sidebar.search), "");
            return 1;
        }
        return 0;
    }
};

test "GTK reads the whole stylesheet without a complaint" {
    const Complaints = struct {
        fn onError(_: ?*c.GtkCssProvider, _: ?*c.GtkCssSection, _: [*c]c.GError, data: ?*anyopaque) callconv(.c) void {
            const count: *usize = @ptrCast(@alignCast(data.?));
            count.* += 1;
        }
        fn in(css: [*:0]const u8) usize {
            var count: usize = 0;
            const provider = c.gtk_css_provider_new();
            defer c.g_object_unref(provider);
            ui.connect(provider, "parsing-error", onError, &count);
            c.gtk_css_provider_load_from_string(provider, css);
            return count;
        }
    };
    try std.testing.expect(Complaints.in("label { no-such-property: 1; }") != 0);
    try std.testing.expectEqual(0, Complaints.in(stylesheet));
}
