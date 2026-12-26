//! Owns the Maps window: it makes what each part of `Shell.zui` is given, and
//! does what only GTK's own window can be asked for.
//!
//! Which parts there are and where they stand is `Shell.zui`'s. Handlers only
//! call `state.App` input methods.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const g = @import("reactive_graph");
const native = @import("z_kit").native;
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
const world_ui = @import("../places/world_ui.zig");
const tools_ui = @import("../points/tools_ui.zig");
const tools_mod = @import("../points/tools.zig");
const Overview = @import("overview.zig").Overview;
const SaveNotice = @import("save_notice.zig").SaveNotice;
const Bridge = @import("gtk_support").Bridge;
const Document = @import("z_kit").native.Document;
const Sidebar = @import("sidebar.zig").Sidebar;
const Details = @import("../portland/place_card.zig").Details;
const Window = @import("window.zig").Window;
const shortcuts = @import("shortcuts.zig");
const View = @import("shell/Shell.zui");
const App = state.App;

extern fn zv_gtk_style([*:0]const u8) void;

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

/// Keep it at one address: the document and GTK are given pointers into it.
pub const Shell = struct {
    gpa: std.mem.Allocator,
    app: *App,
    fonts: render.Fonts,
    window: Window = undefined,
    /// Holds the document's component, then what it is given to show.
    owner: g.Owner = undefined,
    open: g.RwSignal(bool) = undefined,
    main: *MapPane = undefined,
    comparison: ?*MapPane = null,
    /// A comparison map that is closed but may still be in the document. See `onRetired`.
    retired: ?*MapPane = null,
    retire_later: c.guint = 0,
    open_maps: [state.pane_count]View.Map = undefined,
    maps: g.RwSignal([]const View.Map) = undefined,
    divider: g.RwSignal(u32) = undefined,
    /// Whether the app, not the desktop, is setting GTK's colour scheme just now. See `readSystem`.
    scheme_held: bool = false,
    reading: bool = false,
    /// The pending call to `onDress`, if a change of look is waiting for the next frame.
    dress_tick: c.guint = 0,
    /// The handler on the window's surface that reports its size.
    surface_layout: c.gulong = 0,
    /// A pending handing of the keyboard to the search box.
    focus_later: c.guint = 0,

    header: Header,
    prefs_dialog: PrefsDialog,
    areas: areas_ui.Panel,
    frame_card: areas_ui.FrameCard,
    sidebar: Sidebar = undefined,
    details: Details,
    world_card: world_ui.Card,
    pin_card: tools_ui.PinCard,
    toast: tools_ui.Toast,
    trip: TripPanel = undefined,
    save_notice: SaveNotice = .{},

    pub fn create(gpa: std.mem.Allocator, app: *App, camera: geo.Camera) !*Shell {
        const self = try gpa.create(Shell);
        errdefer gpa.destroy(self);
        const window = &self.window;
        self.* = .{
            .gpa = gpa,
            .app = app,
            .fonts = .init(),
            .header = .{ .app = app, .window = window, .prefs = &self.prefs_dialog },
            .prefs_dialog = .{ .app = app, .window = window },
            .areas = .init(app, window),
            .frame_card = .{ .app = app, .window = window },
            .details = .{ .app = app, .window = window },
            .world_card = .{ .app = app, .window = window },
            .pin_card = .{ .app = app, .window = window },
            .toast = .{ .app = app },
        };
        errdefer self.fonts.deinit();
        try window.open(app.rt);
        {
            errdefer window.close();
            self.owner = try app.owner.child();
            errdefer self.owner.deinit();
            self.main = try MapPane.create(gpa, app, window, 0, camera, &self.fonts);
        }
        self.sidebar.init(gpa, app, window);
        self.trip.init(gpa, app, window);
        errdefer self.closeViews();
        try self.mount();
        return self;
    }

    fn mount(self: *Shell) !void {
        const app = self.app;
        // One plain theme everywhere, so the window looks the same on every desktop;
        // light or dark is chosen in `readSystem`.
        c.g_object_set(c.gtk_settings_get_default(), "gtk-theme-name", "Default", @as(?*anyopaque, null));
        zv_gtk_style(stylesheet);
        self.window.register("overview-canvas", Overview.surface(app));
        self.main.motion.covered_left = Details.width + 24;
        self.main.motion.card_cover = world_ui.Card.width + 24;

        const owner = self.owner;
        self.open = try .new(owner, true);
        self.divider = try .new(owner, 0);
        self.open_maps[0] = .{ .id = 0, .chrome = self.main.chrome };
        self.maps = try .new(owner, self.open_maps[0..1]);
        _ = try g.RenderEffect.new(owner, self, makeRoom);
        _ = try g.RenderEffect.new(owner, self, showLook);
        _ = try g.watch(owner, self, themeOf, applyTheme, true);
        const settings = c.gtk_settings_get_default();
        ui.connect(settings, "notify::gtk-interface-color-scheme", onSystemChanged, self);
        ui.connect(settings, "notify::gtk-enable-animations", onSystemChanged, self);
        self.readSystem();
        _ = try g.RenderEffect.new(owner, self, showCompare);

        const framing: g.Memo(bool) = try .new(owner, app, areas_ui.FrameCard.shown);
        const props: View.Props = .{
            .open = self.open,
            .dark = try .new(owner, app, PrefsDialog.darkShown),
            .on_key = try .init(owner, self, onKey),
            .areas = try self.areas.props(owner),
            .header = try self.header.props(owner),
            .notice = try self.save_notice.props(owner, app),
            .sidebar_width = Sidebar.width,
            .sidebar = try self.sidebar.props(owner),
            .maps = self.maps.split()[0],
            .divider = self.divider,
            .place_card = try self.details.props(owner),
            .world_card_over = try .new(owner, self, worldCardOver),
            .world_card = try self.world_card.props(owner),
            .pin_card_over = try .new(owner, self, pinCardOver),
            .pin_card = try self.pin_card.props(owner),
            .measure = try tools_ui.MeasureBar.props(owner, app),
            .toast = try self.toast.props(owner),
            .framing = framing,
            .frame_card = try self.frame_card.props(owner),
            .trip = try self.trip.props(owner),
            // Made before it is read here: `showing` is one of its own.
            .prefs = try self.prefs_dialog.props(owner),
            .prefs_open = self.prefs_dialog.showing,
        };
        const doc = &self.window.doc;
        try View.mountRoot(try owner.child(), doc, props);
        try doc.commit();
        Bridge.fromWorker(app.worker).setAfterTurn(doc, commitDocument);

        // These ask for something of elements that are there by now.
        try self.sidebar.watch(owner);
        _ = try g.RenderEffect.new(owner, &self.details, Details.show);
        try self.frame_card.watch(owner, framing);
        _ = try g.watch(owner, self, openCard, cardChanged, false);
        _ = try g.watch(owner, self, askedNearby, focusSearch, false);
        ui.connect(self.window.gtk().?, "realize", onRealize, self);
    }

    /// Shows the window and stays until it is closed.
    pub fn run(self: *Shell) !void {
        // Keys go to the map first, so + and the arrows work straight away. Named before the
        // window shows, so no text box is focused, and its text selected, even for a moment.
        c.gtk_window_set_focus(self.window.gtk().?, self.main.area);
        self.window.present();
        _ = c.gtk_widget_grab_focus(self.main.area);
        self.window.run();
        if (self.window.doc.failure) |err| return err;
    }

    /// Takes the window down and everything in it. Call before `App.deinit`,
    /// which owns the scope these views were created under.
    pub fn destroy(self: *Shell) void {
        self.closeViews();
        self.fonts.deinit();
        self.gpa.destroy(self);
    }

    fn closeViews(self: *Shell) void {
        if (c.g_getenv("ZKIT_MAPS_STATS") != null) {
            self.main.printStats("main map");
            if (self.comparison) |comparison| comparison.printStats("comparison map");
        }
        // First, while every container the keyboard's place is remembered in still stands.
        self.window.dropFocus();
        for ([_]*c.guint{ &self.focus_later, &self.retire_later }) |source| {
            if (source.* != 0) _ = c.g_source_remove(source.*);
            source.* = 0;
        }
        if (self.window.gtk()) |window| {
            if (self.surface_layout != 0) if (c.gtk_native_get_surface(@ptrCast(window))) |surface| {
                c.g_signal_handler_disconnect(surface, self.surface_layout);
            };
            if (self.dress_tick != 0) c.gtk_widget_remove_tick_callback(@ptrCast(window), self.dress_tick);
            _ = c.g_signal_handlers_disconnect_matched(window, c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);
        }
        self.surface_layout = 0;
        self.dress_tick = 0;
        _ = c.g_signal_handlers_disconnect_matched(c.gtk_settings_get_default(), c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);

        // The scopes that write to the document, the document, and then what it showed.
        self.owner.deinit();
        Bridge.fromWorker(self.app.worker).clearAfterTurn();
        self.window.close();
        self.prefs_dialog.deinit();
        self.details.deinit();
        self.world_card.deinit();
        self.toast.deinit();
        self.trip.deinit();
        self.sidebar.deinit();
        self.save_notice.close();
        for ([_]?*MapPane{ self.retired, self.comparison, self.main }) |pane| if (pane) |open| open.destroy();
    }

    /// A document that has failed once is not sent again: its host has stopped.
    fn commitDocument(doc: *Document) !void {
        if (doc.failure == null) try doc.commitPending();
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
    fn makeRoom(self: *Shell) anyerror!void {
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
    }

    /// The least width of map worth keeping a sidebar open beside.
    const comfortable_map = 350;

    /// The window's surface exists from here on; it reports every change of size.
    fn onRealize(window: ?*c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const surface = c.gtk_native_get_surface(@ptrCast(window)) orelse return;
        self.surface_layout = c.g_signal_connect_data(surface, "layout", @ptrCast(&onLayout), self, null, 0);
    }

    fn onLayout(_: ?*c.GdkSurface, width: c_int, _: c_int, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        // The surface is wider than the window by the room its shadow takes on each side.
        var left: f64 = 0;
        var top: f64 = 0;
        c.gtk_native_get_surface_transform(@ptrCast(self.window.gtk() orelse return), &left, &top);
        const inside = @as(f64, @floatFromInt(width)) - 2 * left;
        ui.report(state.Prefs.choose(self.app.layout.width, @as(u16, @intFromFloat(std.math.clamp(inside, 0, 65535)))));
    }

    /// The window's own colours follow the map's: `theme.css` keys them on a class.
    ///
    /// The look on show changed. The maps draw it in the main window's next
    /// frame, so the colours change at the start of that same frame, not here:
    /// changed here, another window of the app (Preferences, which has its own
    /// frames) could repaint in the new colours before the map has.
    fn showLook(self: *Shell) anyerror!void {
        _ = try self.app.looks.due.get();
        const window = ui.widget(self.window.gtk() orelse return self.dress());
        if (c.gtk_widget_get_mapped(window) == 0) return self.dress();
        if (self.dress_tick == 0) self.dress_tick = c.gtk_widget_add_tick_callback(window, onDress, self, null);
    }

    /// At the start of a frame of the main window, before it is laid out and painted.
    fn onDress(_: ?*c.GtkWidget, _: ?*c.GdkFrameClock, data: c.gpointer) callconv(.c) c.gboolean {
        const self = of(data);
        self.dress_tick = 0;
        self.dress();
        // The document's own colours have to be in this frame too, not a turn later.
        ui.report(self.window.flush(self.app.rt));
        return 0;
    }

    /// The one write of the look on show. The maps read it when they paint, so
    /// they are asked to paint; the document takes its class from it, and GTK
    /// is told which colours its own widgets wear.
    fn dress(self: *Shell) void {
        const due = self.app.looks.due.getUntracked() catch return;
        const was = self.app.looks.shown.getUntracked() catch return;
        if (!std.meta.eql(due, was)) ui.report(self.app.looks.shown.set(due));
        self.readSystem();
    }

    /// Opens the comparison map while its switch is on, starting from the main view.
    fn showCompare(self: *Shell) anyerror!void {
        const wanted = try self.app.layout.compare.get();
        if (wanted and self.comparison == null) {
            // One closed just now goes first; `onRetired` comes back here.
            if (self.retired != null) return;
            const from = try self.main.state.camera.getUntracked();
            const pane = try MapPane.create(self.gpa, self.app, &self.window, 1, .{ .x = from.x, .y = from.y, .zoom = from.zoom * 0.5 }, &self.fonts);
            self.comparison = pane;
            pane.motion.card_cover = world_ui.Card.width + 24;
            // Half of what the one map has now.
            try self.divider.set(@intFromFloat((try self.main.state.size.getUntracked()).w / 2));
            self.open_maps[1] = .{ .id = 1, .chrome = pane.chrome };
            try self.maps.set(self.open_maps[0..2]);
        } else if (!wanted) if (self.comparison) |pane| {
            self.comparison = null;
            self.retired = pane;
            // The keyboard may be in what is about to go: on the map, its card or the button that closed it.
            if (self.window.focusOnSide(pane.area)) _ = c.gtk_widget_grab_focus(self.main.area);
            try self.maps.set(self.open_maps[0..1]);
            self.retire_later = c.g_idle_add_full(c.G_PRIORITY_LOW, onRetired, self, null);
        };
    }

    /// The document has let go of the closed map: nothing is this idle until
    /// every effect has run and its changes are sent.
    fn onRetired(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        self.retire_later = 0;
        // A document that has failed lets go of nothing until it is closed.
        if (self.window.doc.failure != null) return 0;
        self.retired.?.destroy();
        self.retired = null;
        giveBack();
        ui.report(self.showCompare());
        return 0;
    }

    /// The card for a place of the world sits over the map it was opened from,
    /// so the click, the marker and the card read together.
    fn worldCardOver(self: *Shell) anyerror!?u8 {
        const card = try self.app.world.card.get() orelse return null;
        return try self.standing(card.pane);
    }

    /// The same for a dropped pin's card.
    fn pinCardOver(self: *Shell) anyerror!?u8 {
        const card = try self.app.tools.card.get() orelse return null;
        return try self.standing(card.pane);
    }

    /// A card outlives the comparison map it was opened from, over the main one.
    fn standing(self: *Shell, pane: u8) !u8 {
        return if (pane < (try self.maps.get()).len) pane else 0;
    }

    const OpenCard = struct { kind: enum { place, world, pin }, over: u8 };

    fn openCard(self: *Shell) anyerror!?OpenCard {
        if (try self.worldCardOver()) |pane| return .{ .kind = .world, .over = pane };
        if (try self.pinCardOver()) |pane| return .{ .kind = .pin, .over = pane };
        return if (try self.app.browse.selected.get() != null) .{ .kind = .place, .over = 0 } else null;
    }

    /// A card has closed. If the keyboard was on one of its buttons it goes to
    /// the map the card was over, not into the air, so the next key still means
    /// something. What has been closed is still on screen: this turn's changes are not sent yet.
    fn cardChanged(self: *Shell, now: ?OpenCard, before: ?(?OpenCard)) anyerror!void {
        const closed = (before orelse return) orelse return;
        if (std.meta.eql(now, closed) or !self.window.focusIn("details")) return;
        const pane = if (closed.over == 1) self.comparison orelse self.main else self.main;
        _ = c.gtk_widget_grab_focus(pane.area);
    }

    /// "Search Nearby" was chosen from a map's menu: the keyboard goes to the search box.
    fn askedNearby(self: *Shell) anyerror!u32 {
        const toast = try self.app.tools.toast.get() orelse return 0;
        return if (toast.kind == .search_near) toast.serial else 0;
    }

    fn focusSearch(self: *Shell, serial: u32, _: ?u32) anyerror!void {
        // Not this instant: the menu is still closing, and when it has closed
        // the keyboard is handed back to the map it was opened on.
        if (serial != 0) try self.revealSearch(c.G_PRIORITY_LOW);
    }

    /// Opens the sidebar if it is not on show, then gives its search box the keyboard.
    /// That waits for the main loop, since a box still hidden cannot take it.
    fn revealSearch(self: *Shell, priority: c_int) !void {
        if (!try self.app.layout.sidebarOn()) try self.app.toggleSidebar();
        if (self.focus_later == 0) self.focus_later = c.g_idle_add_full(priority, focusSearchNow, self, null);
    }

    fn focusSearchNow(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        self.focus_later = 0;
        self.sidebar.focusSearch();
        return 0;
    }

    /// A closed map view frees tens of megabytes of pictures. The C allocator
    /// keeps freed memory for reuse; this hands it back to the system, so
    /// closing a view shows in the system monitor too.
    fn giveBack() void {
        if (builtin.os.tag == .linux and builtin.abi.isGnu()) _ = malloc_trim(0);
    }

    extern "c" fn malloc_trim(pad: usize) c_int;

    // ---- keys ----

    fn onKey(self: *Shell, event: native.Event) anyerror!void {
        const app = self.app;
        switch (try shortcuts.of(&self.window.doc, event) orelse return) {
            // Ahead of the next key, which is the first letter of what to look for.
            .search => if (try app.layout.sidebarOn()) self.sidebar.focusSearch() else try self.revealSearch(c.G_PRIORITY_HIGH),
            .preferences => try self.prefs_dialog.open(),
            // On the Guides tab: puts back what was last taken out of a guide.
            .undo => if (try app.browse.list_mode.getUntracked() != .guides or !try app.guides.undo()) return,
            .quit => try self.open.set(false),
            // Wherever the keyboard is: the menu for the map last touched.
            .map_menu => {
                const active = try app.active_pane.getUntracked();
                (if (active == 1) self.comparison orelse self.main else self.main).gestures.openMenuByKey();
            },
            // First Esc puts out a lit turn; then it closes the card that is open; with none open it clears the search.
            .escape => if (try app.trips.turn.getUntracked() != null) {
                try app.trips.showTurn(null);
            } else if (!try self.closeCard()) self.sidebar.clearSearch(),
        }
        event.preventDefault();
    }

    /// Closes the card on show, Portland's or the world's. False when none was open.
    fn closeCard(self: *Shell) !bool {
        const app = self.app;
        const tools = &app.tools;
        if (try app.browse.selected.getUntracked() != null) {
            try app.select(null);
        } else if (try app.world.card.getUntracked() != null) {
            try app.world.close();
        } else if (try tools.card.getUntracked()) |card| {
            // A move not yet made is given up first; the card stays.
            try if (card.moving) tools.setMoving(false) else tools.closeCard();
        } else if ((try tools.measure.getUntracked()).on) {
            try tools.endMeasure();
        } else return false;
        return true;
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

test "a turn sends what its effects changed, and a refused batch is reported once" {
    const t = std.testing;
    const sdk = @import("z_kit").native.sdk;
    const Consumer = struct {
        batches: usize = 0,
        answer: c_int = 0,

        fn apply(raw: ?*anyopaque, _: u32, _: [*]const sdk.Op, _: usize) callconv(.c) c_int {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.batches += 1;
            return self.answer;
        }
    };
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var bridge: Bridge = .{ .rt = &rt, .worker = undefined, .source = undefined };
    try bridge.runAfterTurn();
    var consumer: Consumer = .{};
    var doc = Document.init(t.allocator);
    defer doc.deinit();
    try doc.bind(.{ .context = &consumer, .apply = Consumer.apply });
    const root = try doc.createElement(.column);
    try doc.mount(root);
    bridge.setAfterTurn(&doc, Shell.commitDocument);
    try bridge.runAfterTurn();
    try bridge.runAfterTurn();
    try t.expectEqual(1, consumer.batches);
    try doc.setAttribute(root, .hidden, true);
    consumer.answer = 1;
    try t.expectError(error.HostRejectedBatch, bridge.runAfterTurn());
    try bridge.runAfterTurn();
    try t.expectEqual(2, consumer.batches);
}
