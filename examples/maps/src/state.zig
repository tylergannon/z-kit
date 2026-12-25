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
const Browse = @import("portland/browse.zig").Browse;
const Trail = @import("trips/trail.zig").Trail;
const areas = @import("offline/areas.zig");
const pins = @import("portland/pins.zig");
const prefs_mod = @import("prefs.zig");
pub const Prefs = prefs_mod.Prefs;
const Map = mapdata.Map;
const PlaceSet = mapdata.PlaceSet;
const PlaceIndex = mapdata.PlaceIndex;
const Camera = geo.Camera;

/// Test knobs read from the environment by `main`; all zero in normal use.
/// `serial` makes asking for the same spot twice a new request.
pub const Jump = struct { lat: f64, lon: f64, level: f32, serial: u32 };
pub const Area = struct { rect: geo.Rect, serial: u32 };

pub const Config = struct {
    search_delay: search.Delay = .{},
    /// Makes every route take this much longer, so an edit or a closed pane mid-load can be tried.
    route_delay_ms: u32 = 0,
};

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
            .shown = try app.browse.matching.get(),
            .focused = try app.browse.focused.get(),
            .riding = (try app.look_shown.get()).style == .transit,
            .selected = try app.browse.selected.get(),
            .saved = try app.browse.saved.get(),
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
    /// What of downtown Portland is looked for, listed and picked.
    browse: Browse,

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
            .browse = undefined,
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
            .trips = undefined,
            .areas = undefined,
            .trail = undefined,
        };
        try app.prefs.init(owner);
        app.looks_ready = try .new(owner, app, computeLooksReady);
        try app.gate.start(owner, app.prefs.look, app.looks_ready, app.look_due);
        try app.browse.init(app, owner, worker, config.search_delay);
        try app.areas.init(app, owner);
        try app.trips.init(rt.allocator, owner, map, .{ .worker = worker, .box = box, .route_delay_ms = config.route_delay_ms, .offline = app.prefs.offline_only, .service_switching = app.service_switching });
        _ = try g.watch(owner, app, routeLanded, frameRoute, false);
        try app.trail.init(rt.allocator, owner, map, &app.trips);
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
        if (try app.browse.selected.getUntracked() != place) try app.browse.selected.set(place);
    }

    /// Selects a place and asks the active pane to bring it into view.
    /// Asks the active pane to bring a spot on the map into view.
    pub fn lookAt(app: *App, at: geo.Point) !void {
        try app.look_at.set(at);
    }

    /// Goes to a street from the search list and marks it.
    pub fn showStreet(app: *App, street: search.Street) !void {
        try app.browse.marked_street.set(street.line);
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

    pub fn activate(app: *App, pane: u8) !void {
        if (try app.active_pane.getUntracked() != pane) try app.active_pane.set(pane);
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
};
