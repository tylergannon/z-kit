//! Everything the Maps window knows, as reactive values. No GTK in here.
//!
//! Event handlers call the small `App`/`Pane` methods, which only write signals.
//! Every view reads these through its own effects; no view reaches into another.
const std = @import("std");
const g = @import("reactive_graph");
const geo = @import("geo.zig");
const mapdata = @import("portland/mapdata.zig");
const trip = @import("trips/trip.zig");
const search = @import("portland/search.zig");
const route = @import("trips/route.zig");
const Trail = @import("trips/trail.zig").Trail;
const areas = @import("offline/areas.zig");
const testing = @import("testing.zig");
const pins = @import("portland/pins.zig");
const prefs_mod = @import("prefs.zig");
pub const Prefs = prefs_mod.Prefs;
const Map = mapdata.Map;
const hours = @import("portland/hours.zig");
const PlaceSet = mapdata.PlaceSet;
const PlaceIndex = mapdata.PlaceIndex;
const Category = mapdata.Category;
const CategorySet = mapdata.CategorySet;
const Camera = geo.Camera;

pub const Query = search.Query;

/// Test knobs read from the environment by `main`; all zero in normal use.
/// `serial` makes asking for the same spot twice a new request.
pub const Jump = struct { lat: f64, lon: f64, level: f32, serial: u32 };
pub const Area = struct { rect: geo.Rect, serial: u32 };

pub const Config = struct {
    search_delay: search.Delay = .{},
    /// Makes every route take this much longer, so an edit or a closed pane mid-load can be tried.
    route_delay_ms: u32 = 0,
};

/// Streets the search found, small enough to copy into the views.
pub const Streets = struct {
    items: [search.max_streets]search.Street = @splat(.{ .line = 0, .at = .{ .x = 0, .y = 0 } }),
    len: u8 = 0,

    pub fn slice(s: *const Streets) []const search.Street {
        return s.items[0..s.len];
    }
};

pub const ListMode = enum { in_view, saved, guides };

pub const pane_count = 2;

/// One map view's own reactive state. Lives in that view's owner and dies with it.
pub const Pane = struct {
    app: *App,
    index: u8,
    owner: g.Owner,
    camera: g.RwSignal(Camera),
    size: g.RwSignal(geo.Size),
    /// Where the pointer is inside this view, in view pixels; null when it is elsewhere.
    /// The world position and the pin under it are derived, so they stay right when
    /// the map moves under a still pointer.
    pointer: g.RwSignal(?geo.Point),
    dragging: g.RwSignal(bool),
    /// Counts each time something outside the view took hold of the map, so
    /// the view stops whatever animation was moving it.
    steered: g.RwSignal(u32),
    /// This map's own report: the look it can show whole right now, when that
    /// is the look chosen; null while it cannot. The app's `looks_ready` is
    /// derived from these, so a change of look waits for every map on screen.
    look_ready: g.RwSignal(?prefs_mod.Look),
    viewport: g.Memo(geo.Rect),
    /// The place pin under the pointer, if any.
    pin_hover: g.Memo(?PlaceIndex),

    pub fn init(pane: *Pane, app: *App, index: u8, camera: Camera) !void {
        const owner = try app.owner.child();
        errdefer owner.deinit();
        pane.* = .{
            .app = app,
            .index = index,
            .owner = owner,
            .camera = try .new(owner, camera),
            .size = try .new(owner, .{}),
            .pointer = try .new(owner, null),
            .dragging = try .new(owner, false),
            .steered = try .new(owner, 0),
            .look_ready = try .new(owner, null),
            .viewport = undefined,
            .pin_hover = undefined,
        };
        pane.viewport = try .new(owner, pane, computeViewport);
        pane.pin_hover = try .new(owner, pane, computePinHover);
        // A set can publish and still return an error left by some earlier effect.
        // The caller then frees this pane, so the slot must not keep its address.
        app.panes[index].set(pane) catch |err| {
            pane.unpublish();
            return err;
        };
    }

    /// Takes this pane's address out of the app. What matters is the fact, not
    /// what `set` returned: the slot must be empty before the pane is freed.
    fn unpublish(pane: *Pane) void {
        const slot = pane.app.panes[pane.index];
        slot.set(null) catch |err| std.log.warn("unpublishing map pane {d}: {t}", .{ pane.index, err });
        const left = slot.getUntracked() catch |err| std.debug.panic("map pane {d} slot unreadable: {t}", .{ pane.index, err });
        if (left != null) std.debug.panic("map pane {d} is still published", .{pane.index});
    }

    /// Unpublishes the pane, then disposes everything created under its owner.
    pub fn deinit(pane: *Pane) void {
        const app = pane.app;
        pane.unpublish();
        if ((app.active_pane.getUntracked() catch 0) == pane.index) app.active_pane.set(0) catch {};
        pane.owner.deinit();
    }

    fn computeViewport(pane: *Pane) anyerror!geo.Rect {
        return (try pane.camera.get()).viewport(try pane.size.get());
    }

    /// Portland's pins and routes show from the city view inwards; farther out
    /// they would be one smudge on the planet.
    pub fn pinsVisible(world: geo.World, camera: Camera) bool {
        return world.level(camera.zoom) >= 12.5;
    }

    fn computePinHover(pane: *Pane) anyerror!?PlaceIndex {
        const pointer = try pane.pointer.get() orelse return null;
        if (try pane.dragging.get()) return null;
        const app = pane.app;
        if (!pinsVisible(app.map.world, try pane.camera.get())) return null;
        const layout: pins.Layout = .compute(.{
            .map = app.map,
            .cam = try pane.camera.get(),
            .size = try pane.size.get(),
            .shown = try app.matching.get(),
            .focused = try app.focused.get(),
            .riding = (try app.look_shown.get()).style == .transit,
            .selected = try app.selected.get(),
            .saved = try app.saved.get(),
            .in_trip = (try app.trips.sequence.get()).places(),
        });
        return layout.hit(pointer);
    }

    /// The nearest camera this pane may show: anywhere on the planet, zoom levels 2 to 19.
    pub fn limit(pane: *Pane, camera: Camera) !Camera {
        return pane.app.map.world.limit(camera, try pane.size.getUntracked());
    }

    pub fn moveTo(pane: *Pane, camera: Camera) !void {
        const next = try pane.limit(camera);
        if (!std.meta.eql(next, try pane.camera.getUntracked())) try pane.camera.set(next);
    }

    /// Puts the map here now, in place of wherever an animation was taking it.
    pub fn steer(pane: *Pane, camera: Camera) !void {
        try pane.steered.set(try pane.steered.getUntracked() +% 1);
        try pane.moveTo(camera);
    }

    /// A new size can leave the old camera showing blank land, so both change together.
    pub fn resize(pane: *Pane, size: geo.Size) !void {
        try pane.size.set(size);
        try pane.moveTo(try pane.camera.getUntracked());
    }
};

/// What the tile store has been told about its size. `in_force_mb` is zero
/// until a limit has been taken; `refused_mb` is a limit it would not take.
pub const CacheLimit = struct { in_force_mb: u32 = 0, refused_mb: ?u32 = null };

/// Whether what the user keeps is being written to the session file, and if
/// not, why not. The one place that says so: the session sets it, the window shows it.
pub const Saving = enum {
    fine,
    /// The last write did not arrive. The next change tries again.
    not_written,
    /// The file is there and could not be opened.
    unreadable,
    /// The file, or something in it, could not be understood.
    damaged,
    /// The file was written by a later version.
    newer,
    /// The file is from an older version and no whole copy of it could be put beside it.
    no_copy,
    /// Somebody else wrote the file after this run read it.
    changed_elsewhere,

    /// Whether nothing more is written this run.
    pub fn locks(saving: Saving) bool {
        return saving != .fine and saving != .not_written;
    }

    /// What a Save button says of something saved. What the file already
    /// holds is saved whatever happens next. Something saved since is only
    /// "Saved" once it is written: while nothing is written it is kept until
    /// the window closes, and after a write that did not arrive it waits for the next.
    pub fn savedLabel(saving: Saving, in_file: bool) [*:0]const u8 {
        return if (in_file or saving == .fine) "\u{2605} Saved" else if (saving.locks()) "\u{2605} Not on disk" else "\u{2605} Not saved yet";
    }

    /// The same, for the line of a card that says what the thing is.
    pub fn keptWords(saving: Saving, in_file: bool, saved: [:0]const u8) [:0]const u8 {
        return if (in_file or saving == .fine) saved else if (saving.locks()) "Kept in this window only" else "Not saved yet";
    }

    pub fn tip(saving: Saving, in_file: bool, otherwise: [*:0]const u8) [*:0]const u8 {
        return if (in_file or saving == .fine) otherwise else if (saving.locks()) kept_here else waiting;
    }

    pub const kept_here = "Kept in this window only: saved places are not being written to disk. Click to remove";
    pub const waiting = "Not saved yet: the last write did not arrive. The next change tries again. Click to remove";
};

/// What the session file held when it was last read or written whole.
pub const InFile = struct {
    /// Dropped pins and kept world places with a number below these are in the file.
    pins: u32 = 0,
    places: u32 = 0,
    saved: PlaceSet = .empty,
};

pub const App = struct {
    map: *const Map,
    owner: g.Owner,
    worker: *g.Worker,
    service_switching: g.RwSignal(bool),
    saving: g.RwSignal(Saving),
    /// What the session file holds, so a card can tell a thing saved there from one saved since.
    in_file: g.RwSignal(InFile),
    /// Where the session file is, for the window to say when it is not being
    /// written. Set once, before the window is built.
    session_file: ?[*:0]const u8 = null,
    /// Offline Only was turned on for this run because the session file could not say. Set once, likewise.
    offline_forced: bool = false,
    config: Config,
    /// What the user chose in Preferences.
    prefs: Prefs,

    /// Finds places and streets on a worker thread. `query` is the input; a watch
    /// dispatches it, and `matching`, `streets` and `searching` read what came back.
    search: search.Action,
    /// The dispatch for the text now in the box, kept so clearing the box can abort it.
    search_ticket: ?search.Action.Ticket = null,

    query: g.RwSignal(Query),
    /// Category chips that are switched on. None on means every category.
    categories: g.RwSignal(CategorySet),
    /// The time in Portland, refreshed by a timer; open/closed lines derive from it.
    /// Null when the time there cannot be worked out, and then nothing claims "open".
    now: g.RwSignal(?hours.Moment),
    /// Short confirmation after a copy action, cleared by a timer.
    notice: g.RwSignal(Notice),
    selected: g.RwSignal(?PlaceIndex),
    /// The sidebar row under the pointer, if any.
    row_hover: g.RwSignal(?PlaceIndex),
    saved: g.RwSignal(PlaceSet),
    list_mode: g.RwSignal(ListMode),
    show_readout: g.RwSignal(bool),
    show_overview: g.RwSignal(bool),
    show_compare: g.RwSignal(bool),
    /// Which pane the sidebar follows and "show on map" moves: the one last touched.
    active_pane: g.RwSignal(u8),
    panes: [pane_count]g.RwSignal(?*Pane),
    /// The place most recently asked to be brought into view. Each write is a new request.
    goto: g.RwSignal(?PlaceIndex),
    /// A spot on the map (a street, a turn) asked to be brought into view. Each write is a new request.
    look_at: g.RwSignal(?geo.Point),
    /// A part of the map asked to be fitted into view. The serial makes each ask a new one.
    show_area: g.RwSignal(?Area),
    /// The street just chosen from the search list (an index into `Map.lines`),
    /// drawn highlighted until the view that set it clears it.
    marked_street: g.RwSignal(?u32),

    /// The simulated GPS trail along the trip's route.
    trail: Trail,
    /// Where map views get the world's ground from. Set by `main`.
    world_hub: ?*@import("ground/worldview.zig").Hub = null,
    /// Carries the offline switch and the cache limit to the tile store. Set by
    /// `main` when there is a store.
    net: ?*@import("offline/netctl.zig").Net = null,
    /// Bytes of disk the temporary map cache holds, as last measured.
    cache_used: g.RwSignal(u64),
    /// The cache's last change (its limit, or emptying it) failed.
    cache_problem: g.RwSignal(bool),
    /// Counts each time a map view has had a picture arrive, which is when
    /// the cache on disk may have grown.
    cache_touched: g.RwSignal(u32),
    /// The look on screen: what the window, the Overview and every map are
    /// drawn in. It trails `prefs.look`, the look chosen, by the moment the
    /// maps need to have the new one whole. See `lookgate.zig`.
    look_shown: g.RwSignal(prefs_mod.Look),
    /// The look the maps are ready for and the window is to change to. The
    /// gate writes it; the window takes it up at the start of its next frame
    /// by writing `look_shown` and its own colours together, so the map and
    /// the window around it change in that one frame.
    look_due: g.RwSignal(prefs_mod.Look),
    /// Whether every map on screen reports itself ready for the look chosen.
    looks_ready: g.Memo(bool) = undefined,
    /// The cache limit the store has in force, and one it refused, told together.
    cache_limit: g.RwSignal(CacheLimit),
    gate: @import("ground/lookgate.zig").Gate = undefined,
    /// Counts each time the tile store has finished going online or offline.
    net_epoch: g.RwSignal(u32),
    /// Somewhere on the planet to fly the active map to: a typed city or coordinates.
    jump: g.RwSignal(?Jump),
    /// The header shows the Offline Areas button even when there are no areas yet.
    show_regions: g.RwSignal(bool),
    /// The sidebar is open.
    show_sidebar: g.RwSignal(bool),
    /// How wide the window is, in window units; zero until it is on screen.
    /// A narrow window folds the sidebar away to keep the map and its controls in reach.
    window_width: g.RwSignal(u16),
    /// The window has room for the sidebar beside a usable map and whatever else is open.
    sidebar_room: g.RwSignal(bool),
    /// The user opened the sidebar in a window too narrow for it; it shows anyway.
    sidebar_forced: g.RwSignal(bool),
    /// Offline region packs.
    /// The parts of the world map kept on this computer.
    areas: areas.Areas,

    /// The trip being planned, its panel switch and its directions.
    trips: trip.Trips,
    /// Places anywhere: world search, the card for one, the ones saved.
    world: @import("places/world.zig").World = undefined,
    /// What the user does to a point by hand: the menu there, pins, measuring.
    tools: @import("points/tools.zig").Tools = undefined,
    /// Guides, Home and Work: what points at the pins and places kept above.
    guides: @import("guides/guides.zig").Guides = undefined,
    rt: *g.Runtime = undefined,

    /// A search or a category chip is narrowing the map.
    focused: g.Memo(bool),
    /// The place to highlight everywhere: the hovered row, else the pin under the pointer.
    hovered: g.Memo(?PlaceIndex),
    /// Where "nearest first" is measured from.
    anchor: g.Memo(?PlaceIndex),
    /// Places matching the search text and the category chips. While a search
    /// is still running this holds the previous answer.
    matching: g.Memo(PlaceSet),
    /// Streets whose name matches the search text.
    streets: g.Memo(Streets),
    /// The answer on show is not yet the answer to what is typed.
    searching: g.Memo(bool),
    /// The newest search could not be started. Written only by `runSearch`.
    search_refused: g.RwSignal(bool),
    /// The typed text has no answer and none is on its way.
    search_failed: g.Memo(bool),
    /// Matching places inside the active pane's viewport.
    in_view: g.Memo(PlaceSet),
    /// What the sidebar lists: places in view while browsing (the best-known
    /// `list_cap` when there are more), every match while searching.
    listed: g.Memo(PlaceSet),

    /// Rows the sidebar shows at most while browsing; `in_view` has the full count.
    pub const list_cap = 80;

    pub const home: Camera = .{ .x = -330, .y = 60, .zoom = 1.25 };

    /// `app` must stay at this address: memos keep a pointer to it.
    pub fn init(app: *App, rt: *g.Runtime, map: *const Map, worker: *g.Worker, box: *route.Box, config: Config) !void {
        const owner = try g.Owner.new(rt);
        errdefer owner.deinit();
        app.* = .{
            .map = map,
            .owner = owner,
            .worker = worker,
            .service_switching = try .new(owner, false),
            .saving = try .new(owner, .fine),
            .in_file = try .new(owner, .{}),
            .config = config,
            .prefs = undefined,
            .search = try .new(owner, worker, search.find),
            .query = try .new(owner, .{}),
            .categories = try .new(owner, .empty),
            .now = try .new(owner, null),
            .notice = try .new(owner, .none),
            .focused = undefined,
            .selected = try .new(owner, null),
            .row_hover = try .new(owner, null),
            .saved = try .new(owner, .empty),
            .list_mode = try .new(owner, .in_view),
            .show_readout = try .new(owner, false),
            .show_overview = try .new(owner, false),
            .show_compare = try .new(owner, false),
            .cache_used = try .new(owner, 0),
            .net_epoch = try .new(owner, 0),
            .cache_problem = try .new(owner, false),
            .cache_touched = try .new(owner, 0),
            .look_shown = try .new(owner, .{}),
            .look_due = try .new(owner, .{}),
            .cache_limit = try .new(owner, .{}),
            .jump = try .new(owner, null),
            .show_regions = try .new(owner, false),
            .show_sidebar = try .new(owner, true),
            .window_width = try .new(owner, 0),
            .sidebar_room = try .new(owner, true),
            .sidebar_forced = try .new(owner, false),
            .active_pane = try .new(owner, 0),
            .panes = .{ try .new(owner, null), try .new(owner, null) },
            .goto = try .new(owner, null),
            .look_at = try .new(owner, null),
            .show_area = try .new(owner, null),
            .marked_street = try .new(owner, null),
            .streets = undefined,
            .searching = undefined,
            .search_refused = try .new(owner, false),
            .search_failed = undefined,
            .trips = undefined,
            .areas = undefined,
            .trail = undefined,
            .hovered = undefined,
            .anchor = undefined,
            .matching = undefined,
            .in_view = undefined,
            .listed = undefined,
        };
        try app.prefs.init(owner);
        app.looks_ready = try .new(owner, app, computeLooksReady);
        try app.gate.start(owner, app.prefs.look, app.looks_ready, app.look_due);
        app.focused = try .new(owner, app, computeFocused);
        app.hovered = try .new(owner, app, computeHovered);
        app.matching = try .new(owner, app, computeMatching);
        app.streets = try .new(owner, app, computeStreets);
        app.searching = try .new(owner, app, computeSearching);
        app.search_failed = try .new(owner, app, computeSearchFailed);
        _ = try g.watch(owner, app, queryOf, runSearch, true);
        app.in_view = try .new(owner, app, computeInView);
        app.listed = try .new(owner, app, computeListed);
        try app.areas.init(app, owner);
        try app.trips.init(rt.allocator, owner, map, .{ .worker = worker, .box = box, .route_delay_ms = config.route_delay_ms, .offline = app.prefs.offline_only, .service_switching = app.service_switching });
        _ = try g.watch(owner, app, routeLanded, frameRoute, false);
        try app.trail.init(rt.allocator, owner, map, &app.trips);
        app.anchor = try .new(owner, app, computeAnchor);
        app.rt = rt;
        try app.guides.init(app, owner);
        try app.world.init(app, owner, worker);
        try app.tools.init(app, owner, worker);
    }

    /// Every published pane has reported the chosen look. A pane that closes
    /// leaves `panes`, and with that this stops depending on it.
    fn computeLooksReady(app: *App) anyerror!bool {
        const want = try app.prefs.look.get();
        var all = true;
        for (app.panes) |slot| if (try slot.get()) |pane| {
            const can = try pane.look_ready.get() orelse {
                all = false;
                continue;
            };
            if (!std.meta.eql(can, want)) all = false;
        };
        return all;
    }

    pub fn deinit(app: *App) void {
        app.tools.deinit();
        app.world.deinit();
        app.gate.deinit();
        app.trips.deinit();
        app.owner.deinit();
        app.areas.deinit();
        app.trail.deinit();
    }

    /// While a trip is being planned the list is ranked from its last visit, so
    /// opening one candidate after another does not reshuffle it. Otherwise from the open place.
    fn computeAnchor(app: *App) anyerror!?PlaceIndex {
        if (try app.trips.show.get()) {
            const seq = try app.trips.sequence.get();
            var i: usize = seq.len;
            while (i != 0) {
                i -= 1;
                if (seq.place[i]) |place| return place;
            }
        }
        return app.selected.get();
    }

    fn computeHovered(app: *App) anyerror!?PlaceIndex {
        if (try app.row_hover.get()) |place| return place;
        for (app.panes) |slot| {
            const pane = try slot.get() orelse continue;
            if (try pane.pin_hover.get()) |place| return place;
        }
        return null;
    }

    fn computeFocused(app: *App) anyerror!bool {
        return (try app.query.get()).len != 0 or (try app.categories.get()).count() != 0;
    }

    fn queryOf(app: *App) anyerror!Query {
        return app.query.get();
    }

    /// Sends each new search text to a worker. Older searches may still be running;
    /// the Action lets only the newest one publish. Clearing the box aborts.
    fn runSearch(app: *App, query: Query, _: ?Query) anyerror!void {
        if (query.len == 0) {
            const ticket = app.search_ticket orelse return;
            app.search_ticket = null;
            return ticket.abort();
        }
        // A search that cannot start (out of memory, say) is a state to show, not a crash.
        const ticket = app.search.dispatch(.{ .map = app.map, .query = query, .delay_ms = app.config.search_delay.of(query) }) catch |err| switch (err) {
            error.Disposed => return err,
            else => {
                if (!try app.search_refused.getUntracked()) try app.search_refused.set(true);
                return;
            },
        };
        app.search_ticket = ticket;
        if (try app.search_refused.getUntracked()) try app.search_refused.set(false);
    }

    /// The answer to show for the typed text: the current one, or while a new one is
    /// on its way the previous one if it was for an earlier stage of the same typing
    /// (one text begins with the other). An answer to something else is not shown.
    fn shown(app: *App) !?search.Results {
        const query = try app.query.get();
        if (query.len == 0 or try app.answer() == .failed) return null;
        const results = try app.found() orelse return null;
        const old = results.query.text();
        const new = query.text();
        if (!std.mem.startsWith(u8, new, old) and !std.mem.startsWith(u8, old, new)) return null;
        return results;
    }

    const Answer = enum { none, current, waiting, failed };

    /// Where the typed text stands: answered, on its way, or given up on. Older
    /// searches still running do not count as "on its way" when the newest one
    /// was refused.
    fn answer(app: *App) !Answer {
        const query = try app.query.get();
        if (query.len == 0) return .none;
        if (try app.found()) |results| {
            if (std.mem.eql(u8, results.query.text(), query.text())) return .current;
        }
        if (try app.search_refused.get()) return .failed;
        return if (try app.search.pending()) .waiting else .failed;
    }

    /// The newest published answer, copied out so no guard outlives this call.
    fn found(app: *App) !?search.Results {
        var guard = try (try app.search.value()).read();
        defer guard.deinit();
        const outcome = guard.value.* orelse return null;
        return switch (outcome) {
            .ok => |results| results,
            .err => null,
        };
    }

    fn computeMatching(app: *App) anyerror!PlaceSet {
        const query = try app.query.get();
        // Typed words look in every category; the chips only narrow browsing.
        if (query.len != 0) {
            // The old answer stays while the new one is on its way, but not once that failed.
            return if (try app.shown()) |results| results.places else .empty;
        }
        const categories = try app.categories.get();
        const any_category = categories.count() == 0;
        var set: PlaceSet = .empty;
        for (app.map.places, 0..) |place, i| {
            if (any_category or categories.contains(place.category)) set.set(i);
        }
        return set;
    }

    fn computeStreets(app: *App) anyerror!Streets {
        var streets: Streets = .{};
        const results = try app.shown() orelse return streets;
        for (results.streetList(), 0..) |street, i| streets.items[i] = street;
        streets.len = results.street_count;
        return streets;
    }

    fn computeSearching(app: *App) anyerror!bool {
        return try app.answer() == .waiting;
    }

    fn computeSearchFailed(app: *App) anyerror!bool {
        return try app.answer() == .failed;
    }

    fn computeInView(app: *App) anyerror!PlaceSet {
        var set: PlaceSet = .empty;
        const active = try app.active_pane.get();
        const pane = try app.panes[active].get() orelse try app.panes[0].get() orelse return set;
        // Zoomed out past where pins show, nothing is "on the map" to list.
        if (!Pane.pinsVisible(app.map.world, try pane.camera.get())) return set;
        const rect = try pane.viewport.get();
        const matching = try app.matching.get();
        for (app.map.places, 0..) |place, i| {
            if (matching.isSet(i) and rect.contains(place.at)) set.set(i);
        }
        return set;
    }

    fn computeListed(app: *App) anyerror!PlaceSet {
        if (try app.list_mode.get() == .saved) {
            // Everything you saved, whatever the category chips say; only the search narrows it.
            var set = try app.saved.get();
            const query = try app.query.get();
            if (query.len == 0) return set;
            var saved = set.iterator(.{});
            while (saved.next()) |i| {
                if (i >= app.map.places.len or !matches(app.map.places[i], query.text())) set.unset(i);
            }
            return set;
        }
        // A search lists every match, wherever it is.
        if ((try app.query.get()).len != 0) return try app.matching.get();
        const in_view = try app.in_view.get();
        if (in_view.count() <= list_cap) return in_view;
        // Too many to scan in a list: keep the best-known, a whole rank at a time.
        var set: PlaceSet = .empty;
        var left: usize = list_cap;
        for (0..4) |rank| {
            for (app.map.places, 0..) |place, i| {
                if (left == 0) return set;
                if (place.rank == rank and in_view.isSet(i)) {
                    set.set(i);
                    left -= 1;
                }
            }
        }
        return set;
    }

    // ---- what event handlers are allowed to do: write inputs ----

    /// Flies the active map to a spot anywhere on the planet.
    pub fn jumpTo(app: *App, lat: f64, lon: f64, level: f32) !void {
        const serial = if (try app.jump.getUntracked()) |last| last.serial +% 1 else 0;
        try app.jump.set(.{ .lat = lat, .lon = lon, .level = level, .serial = serial });
    }

    /// The middle of the map in front, as a point on the earth.
    pub fn middle(app: *App) !?@import("world_services").LatLon {
        const pane = try app.panes[try app.active_pane.getUntracked()].getUntracked() orelse try app.panes[0].getUntracked() orelse return null;
        const cam = try pane.camera.getUntracked();
        const at = app.map.world.latLon(.{ .x = cam.x, .y = cam.y });
        return .{ .lat = at.lat, .lon = at.lon };
    }

    /// Whether the sidebar is on show: switched on, and either fitting or insisted on.
    pub fn sidebarOn(app: *App) !bool {
        return try app.show_sidebar.get() and (try app.sidebar_room.get() or try app.sidebar_forced.get());
    }

    /// The header's sidebar button. In a window too narrow for the sidebar it
    /// opens over the directions, which close to make the room.
    pub fn toggleSidebar(app: *App) !void {
        const room = try app.sidebar_room.getUntracked();
        const open = try app.show_sidebar.getUntracked() and (room or try app.sidebar_forced.getUntracked());
        if (open) {
            if (room) try app.show_sidebar.set(false) else try app.sidebar_forced.set(false);
            return;
        }
        try Prefs.choose(app.show_sidebar, true);
        if (!room) {
            try Prefs.choose(app.trips.show, false);
            try app.sidebar_forced.set(true);
        }
    }

    /// Only one card is open at a time: a Portland place closes a world place's card.
    pub fn select(app: *App, place: ?PlaceIndex) !void {
        if (place != null) {
            try app.world.close();
            try app.tools.closeCard();
        }
        if (try app.selected.getUntracked() != place) try app.selected.set(place);
    }

    pub fn hoverRow(app: *App, place: ?PlaceIndex) !void {
        if (try app.row_hover.getUntracked() != place) try app.row_hover.set(place);
    }

    /// Selects a place and asks the active pane to bring it into view.
    /// Asks the active pane to bring a spot on the map into view.
    pub fn lookAt(app: *App, at: geo.Point) !void {
        try app.look_at.set(at);
    }

    /// Goes to a street from the search list and marks it.
    pub fn showStreet(app: *App, street: search.Street) !void {
        try app.marked_street.set(street.line);
        try app.look_at.set(street.at);
    }

    /// The directions of a trip beyond the bundled map, each time new ones land
    /// after the visits changed. Null while there are none to show.
    fn routeLanded(app: *App) anyerror!?u32 {
        const legs = try app.trips.legs.get();
        if (legs.source != .service or legs.none or legs.stale) return null;
        return legs.generation / 2;
    }

    /// Brings the new route into view, once, when it is the answer to a change
    /// of visits made here. A trip reopened from last time leaves the map where it was.
    fn frameRoute(app: *App, landed: ?u32, _: ??u32) anyerror!void {
        if (landed == null or !app.trips.frame_next) return;
        app.trips.frame_next = false;
        try app.showTrip();
    }

    /// Adds a point anywhere on the planet to the trip, as where it starts or
    /// where it ends, and opens the trip panel. Nothing in the trip is replaced.
    pub fn directions(app: *App, end: trip.Trips.End, lat: f64, lon: f64, name: []const u8) !void {
        const id = app.trips.addSpot(.{ .lat = lat, .lon = lon }, name, end) catch |err| switch (err) {
            // The panel says so, by the visits there is no room among.
            error.TripFull => return app.trips.setShown(true),
            else => return err,
        };
        try app.trips.setShown(true);
        try app.trips.inspect(id);
    }

    /// Asks the active pane to fit every visit of the trip, and its line, into view.
    pub fn showTrip(app: *App) !void {
        const seq = try app.trips.sequence.getUntracked();
        const world = app.map.world;
        var box: ?[4]f64 = null;
        for (seq.place[0..seq.len], seq.at[0..seq.len]) |place, maybe| {
            var at: geo.World.Spot = undefined;
            if (place) |index| {
                at = .{ .x = app.map.places[index].at.x, .y = app.map.places[index].at.y };
            } else if (maybe) |here| {
                at = world.fromLatLon(.{ .lat = here.lat, .lon = here.lon });
            } else continue;
            if (box) |*b| {
                // Round the planet the short way from the visits before.
                at.x = world.nearest((b[0] + b[2]) / 2, at.x);
                b.* = .{ @min(b[0], at.x), @min(b[1], at.y), @max(b[2], at.x), @max(b[3], at.y) };
            } else box = .{ at.x, at.y, at.x, at.y };
        }
        var whole = box orelse return;
        // The line can swing wider than its visits.
        const legs = try app.trips.legs.getUntracked();
        if (seq.far and legs.source == .service and !legs.none and !legs.stale) {
            var guard = try (try app.trips.service.value()).readUntracked();
            defer guard.deinit();
            if (guard.value.*) |*outcome| switch (outcome.*) {
                .ok => |*plan| {
                    const way = plan.choice(legs.alternate);
                    const shift = world.nearest((whole[0] + whole[2]) / 2, (way.x0 + way.x1) / 2) - (way.x0 + way.x1) / 2;
                    if (way.line.len != 0) whole = .{ @min(whole[0], way.x0 + shift), @min(whole[1], way.y0), @max(whole[2], way.x1 + shift), @max(whole[3], way.y1) };
                },
                .err => {},
            };
        }
        try app.showArea(.{ .x0 = @floatCast(whole[0]), .y0 = @floatCast(whole[1]), .x1 = @floatCast(whole[2]), .y1 = @floatCast(whole[3]) });
    }

    /// Asks the active pane to fit a box of the map into view.
    pub fn showArea(app: *App, whole: geo.Rect) !void {
        const serial = if (try app.show_area.getUntracked()) |last| last.serial +% 1 else 0;
        try app.show_area.set(.{ .rect = whole, .serial = serial });
    }

    pub fn showOnMap(app: *App, place: PlaceIndex) !void {
        try app.select(place);
        try app.goto.set(place);
    }

    pub fn toggleSaved(app: *App, place: PlaceIndex) !void {
        var guard = try app.saved.write();
        defer guard.deinit();
        guard.value.toggle(place);
        try guard.commit();
    }

    pub fn activate(app: *App, pane: u8) !void {
        if (try app.active_pane.getUntracked() != pane) try app.active_pane.set(pane);
    }

    pub fn toggleCategory(app: *App, category: Category) !void {
        var guard = try app.categories.write();
        defer guard.deinit();
        guard.value.toggle(category);
        try guard.commit();
    }

    /// Adds a visit to the trip, opens the trip panel and points the inspector at it.
    pub fn addToTrip(app: *App, place: PlaceIndex) !void {
        const id = app.trips.addStop(place) catch |err| switch (err) {
            error.TripFull => return app.trips.setShown(true),
            else => return err,
        };
        try app.trips.setShown(true);
        try app.trips.inspect(id);
    }

    pub fn setCategory(app: *App, category: Category, on: bool) !void {
        if ((try app.categories.getUntracked()).contains(category) != on) try app.toggleCategory(category);
    }
};

pub const Notice = enum { none, address, coordinates };

const matches = search.matches;

test "the sidebar follows the active pane and survives that pane closing" {
    const gpa = std.testing.allocator;
    var map = try Map.load(gpa, Map.embedded);
    defer map.deinit();
    var box: route.Box = .{};
    defer box.deinit();
    var host: testing.Host = undefined;
    host.init();
    defer host.deinit();
    const rt = &host.rt;
    var app: App = undefined;
    try app.init(rt, &map, &host.worker, &box, .{});
    defer app.deinit();

    var main: Pane = undefined;
    try main.init(&app, 0, App.home);
    try main.size.set(.{ .w = 900, .h = 700 });
    const near = (try app.in_view.get()).count();
    try std.testing.expect(near > 0 and near < map.places.len);

    var other: Pane = undefined;
    try other.init(&app, 1, .{ .x = 0, .y = 0, .zoom = 0.2 });
    try other.size.set(.{ .w = 900, .h = 700 });
    try app.activate(1);
    try std.testing.expectEqual(map.places.len, (try app.in_view.get()).count());

    other.deinit();
    try rt.executor.runUntilIdle();
    try std.testing.expectEqual(near, (try app.in_view.get()).count());

    try app.query.set(.from("  STUMPTOWN "));
    try std.testing.expectEqual(0, (try app.matching.get()).count());
    try host.settle();
    try std.testing.expect(!try app.searching.get());
    const hits = try app.matching.get();
    try std.testing.expect(hits.count() >= 1 and hits.count() < 10);

    // Category chips narrow the same derived list, and a long list is capped.
    try app.query.set(.{});
    try app.toggleCategory(.food);
    for (map.places, 0..) |place, i| try std.testing.expectEqual(place.category == .food, (try app.matching.get()).isSet(i));
    try std.testing.expect(try app.focused.get());
    try app.toggleCategory(.food);
    try main.moveTo(.{ .x = 0, .y = 0, .zoom = 0.3 });
    try std.testing.expect((try app.in_view.get()).count() > App.list_cap);
    try std.testing.expectEqual(App.list_cap, (try app.listed.get()).count());

    // A pin stays hovered while the pointer is on it, and stops when the map slides away.
    try main.moveTo(.{ .x = App.home.x, .y = App.home.y, .zoom = 2.5 });
    const cam = try main.camera.get();
    const size = try main.size.get();
    const first = map.places[(try app.in_view.get()).findFirstSet().?];
    const pointer = cam.toScreen(size, first.at);
    try main.pointer.set(pointer);
    const under = (try app.hovered.get()).?;
    const at = cam.toScreen(size, map.places[under].at);
    try std.testing.expect(std.math.hypot(at.x - pointer.x, at.y - pointer.y) < 16);
    try main.moveTo(.{ .x = cam.x + 300, .y = cam.y, .zoom = cam.zoom });
    try std.testing.expect(try app.hovered.get() != under);
    try app.hoverRow(3);
    try std.testing.expectEqual(3, try app.hovered.get());
    main.deinit();
}

test "overlapping searches: the newest text wins, and aborting it does not revive an older one" {
    const gpa = std.testing.allocator;
    var map = try Map.load(gpa, Map.embedded);
    defer map.deinit();
    var box: route.Box = .{};
    defer box.deinit();
    var host: testing.Host = undefined;
    host.init();
    defer host.deinit();

    // The older search finishes last. The newer one still stands.
    {
        var app: App = undefined;
        try app.init(&host.rt, &map, &host.worker, &box, .{ .search_delay = .{ .ms = 40, .only = .from("po") } });
        defer app.deinit();
        try app.query.set(.from("po"));
        try host.turn();
        try app.query.set(.from("powell"));
        try host.turn();
        try std.testing.expect(try app.searching.get());
        try host.settle();
        try std.testing.expect(!try app.searching.get());
        try std.testing.expectEqualStrings("powell", (try app.found()).?.query.text());
        const hits = try app.matching.get();
        try std.testing.expect(hits.count() >= 1 and hits.count() < 10);
        try std.testing.expect(!try app.search.pending());
    }

    // Two slow searches, then the box is cleared: the newer is aborted and the
    // older one, still running, never publishes.
    {
        var app: App = undefined;
        try app.init(&host.rt, &map, &host.worker, &box, .{ .search_delay = .{ .ms = 30 } });
        defer app.deinit();
        try app.query.set(.from("po"));
        try host.turn();
        try app.query.set(.from("powell"));
        try host.turn();
        try app.query.set(.{});
        try host.settle();
        try std.testing.expectEqual(null, try app.found());
        try std.testing.expect(!try app.search.pending());
        try std.testing.expectEqual(map.places.len, (try app.matching.get()).count());
    }
    try std.testing.expectEqual(0, host.rt.stats.owners);
}

test "a search that cannot start says so instead of searching for ever" {
    const gpa = std.testing.allocator;
    var map = try Map.load(gpa, Map.embedded);
    defer map.deinit();
    var box: route.Box = .{};
    defer box.deinit();
    var host: testing.Host = undefined;
    host.init();
    defer host.deinit();
    var app: App = undefined;
    try app.init(&host.rt, &map, &host.worker, &box, .{});
    defer app.deinit();
    try host.settle();

    host.flaky.left.store(0, .monotonic);
    try app.query.set(.from("powell"));
    try host.turn();
    host.flaky.left.store(std.math.maxInt(i64), .monotonic);
    try host.settle();
    try std.testing.expect(!try app.searching.get());
    try std.testing.expect(try app.search_failed.get());
    try std.testing.expectEqual(0, (try app.matching.get()).count());
    // Changing the text searches again.
    try app.query.set(.from("powel"));
    try host.settle();
    try std.testing.expect(!try app.searching.get());
    try std.testing.expect(!try app.search_failed.get());
    try std.testing.expect((try app.matching.get()).count() > 0);
}

test "an answer to an unrelated earlier search is not shown while the new one is on its way" {
    const gpa = std.testing.allocator;
    var map = try Map.load(gpa, Map.embedded);
    defer map.deinit();
    var box: route.Box = .{};
    defer box.deinit();
    var host: testing.Host = undefined;
    host.init();
    defer host.deinit();
    var app: App = undefined;
    try app.init(&host.rt, &map, &host.worker, &box, .{ .search_delay = .{ .ms = 40, .only = .from("po") } });
    defer app.deinit();

    try app.query.set(.from("burnside"));
    try host.settle();
    try std.testing.expect((try app.streets.get()).len != 0);
    try app.query.set(.from(""));
    try host.settle();
    try app.query.set(.from("po"));
    try host.turn();
    try std.testing.expect(try app.searching.get());
    try std.testing.expectEqual(0, (try app.streets.get()).len);
    try std.testing.expectEqual(0, (try app.matching.get()).count());
    try host.settle();
    try std.testing.expect((try app.matching.get()).count() != 0);
    // Typing on keeps the earlier stage's answer in place until the new one lands.
    try app.query.set(.from("pow"));
    try host.settle();
    const pow = (try app.matching.get()).count();
    try app.query.set(.from("po"));
    try host.turn();
    try std.testing.expect(try app.searching.get());
    try std.testing.expectEqual(pow, (try app.matching.get()).count());
    try host.settle();
}
