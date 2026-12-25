//! Z-Kit Maps: an offline neighbourhood map of downtown Portland for GTK 4.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const mapdata = @import("mapdata.zig");
const state = @import("state.zig");
const areas = @import("areas.zig");
const route = @import("route.zig");
const wt = @import("world_tiles");
const ws = @import("world_services");
const carto = @import("carto.zig");
const worldview = @import("worldview.zig");
const Bridge = @import("bridge.zig").Bridge;
const Clock = @import("clock.zig").Clock;
const Session = @import("persist.zig").Session;
const Net = @import("netctl.zig").Net;
const Shell = @import("shell.zig").Shell;
const trip_file = @import("trip_file.zig");

fn onCloseRequest(_: ?*c.GtkWindow, data: ?*anyopaque) callconv(.c) c.gboolean {
    c.g_main_loop_quit(@ptrCast(data));
    return 1; // main() tears the window down in order
}

fn envNumber(name: [*:0]const u8) u32 {
    const raw = c.g_getenv(name) orelse return 0;
    return std.fmt.parseInt(u32, std.mem.span(raw), 10) catch 0;
}

/// Test knobs. `ZKIT_MAPS_SEARCH_DELAY_MS` makes every search wait that long;
/// with `ZKIT_MAPS_SEARCH_SLOW=<text>` only a search for exactly that text waits.
fn config() state.Config {
    var cfg: state.Config = .{};
    cfg.search_delay.ms = envNumber("ZKIT_MAPS_SEARCH_DELAY_MS");
    if (c.g_getenv("ZKIT_MAPS_SEARCH_SLOW")) |text| cfg.search_delay.only = .from(std.mem.span(text));
    cfg.route_delay_ms = envNumber("ZKIT_MAPS_ROUTE_DELAY_MS");
    return cfg;
}

/// The folder the world's tiles are kept in: `ZKIT_MAPS_CACHE`, else the user's cache folder.
/// `dir` is given the folder's path, the caller's to free; `closed` says why there is no store.
fn openStore(gpa: std.mem.Allocator, io: std.Io, dir: *?[*:0]u8, closed: *areas.Closed) ?wt.store.Store {
    const override = c.g_getenv("ZKIT_MAPS_CACHE");
    closed.* = .none;
    if (override != null and std.mem.eql(u8, std.mem.span(override), "none")) return null;
    const path: [*:0]u8 = if (override != null) c.g_strdup(override) else c.g_build_filename(c.g_get_user_cache_dir(), "z-kit-maps", "tiles", @as(?*anyopaque, null));
    dir.* = path;
    closed.* = .open;
    // For tests: a stand-in tile server on this computer. The store refuses any address that is not loopback.
    const tiles_url: ?[]const u8 = if (c.g_getenv("ZKIT_MAPS_TILES_URL")) |url| std.mem.span(url) else null;
    return wt.store.Store.init(gpa, io, .{ .cache_dir = std.mem.span(path), .tilejson_url = tiles_url }) catch |err| {
        // Another Maps on the same folder: said in the app, where offline areas would be.
        closed.* = if (err == error.CacheInUse) .in_use else .broken;
        std.log.warn("the map cache at {s} could not be opened ({t}); showing the bundled map only", .{ path, err });
        return null;
    };
}

/// The language place names are shown in: the desktop's.
fn language() carto.Language {
    const names = c.g_get_language_names();
    if (names == null or names[0] == null) return .en;
    return .from(std.mem.span(names[0]));
}

/// `ZKIT_MAPS_AT="35.68,139.77,14"` opens the map at that latitude, longitude
/// and zoom level instead of where it was left, for screenshots and tests.
fn startAt(map: *const mapdata.Map) ?@import("geo.zig").Camera {
    const raw = c.g_getenv("ZKIT_MAPS_AT") orelse return null;
    var parts = std.mem.tokenizeAny(u8, std.mem.span(raw), ", ");
    const lat = std.fmt.parseFloat(f64, parts.next() orelse return null) catch return null;
    const lon = std.fmt.parseFloat(f64, parts.next() orelse return null) catch return null;
    const level = std.fmt.parseFloat(f64, parts.next() orelse "12") catch return null;
    const at = map.world.fromLatLon(.{ .lat = lat, .lon = lon });
    return .{ .x = at.x, .y = at.y, .zoom = map.world.zoomOf(level) };
}

/// Where place search, place details and directions are asked. `ZKIT_MAPS_PHOTON_URL`,
/// `ZKIT_MAPS_OVERPASS_URL` and `ZKIT_MAPS_OSRM_DRIVING_URL` / `_WALKING_URL` /
/// `_CYCLING_URL` point them somewhere else, which is how tests and
/// loops talk to a stand-in on this computer and never to the public services.
/// A bad address is refused by the client; it does not fall back to the public one.
fn serviceOptions(offline: bool) ws.Client.Options {
    var options: ws.Client.Options = .{ .offline_only = offline };
    if (c.g_getenv("ZKIT_MAPS_PHOTON_URL")) |url| options.photon_url = std.mem.span(url);
    if (c.g_getenv("ZKIT_MAPS_OVERPASS_URL")) |url| options.overpass_url = std.mem.span(url);
    if (c.g_getenv("ZKIT_MAPS_OSRM_DRIVING_URL")) |url| options.osrm_driving_url = std.mem.span(url);
    if (c.g_getenv("ZKIT_MAPS_OSRM_WALKING_URL")) |url| options.osrm_walking_url = std.mem.span(url);
    if (c.g_getenv("ZKIT_MAPS_OSRM_CYCLING_URL")) |url| options.osrm_cycling_url = std.mem.span(url);
    return options;
}

/// How many background jobs run at once.
const worker_limit = 8;

pub fn main() !void {
    var debug: std.heap.DebugAllocator(.{}) = .init;
    defer if (debug.deinit() == .leak) std.process.exit(1);
    const gpa = debug.allocator();

    c.g_set_prgname("z-kit-maps");
    if (c.gtk_init_check() == 0) {
        std.log.err("could not open a display", .{});
        return error.NoDisplay;
    }

    var map = try mapdata.Map.load(gpa, mapdata.Map.embedded);
    defer map.deinit();
    // Background work: route finding, search, tile drawing. The pool itself is
    // unlimited so a retiring job can overlap its successor; `limit` is the real cap.
    // The street network for directions, loaded by a worker and freed after the last one has stopped.
    var box: route.Box = .{};
    defer box.deinit();
    // Where the world's ground comes back to. It outlives the worker too.
    var world_hub: worldview.Hub = .{};
    defer world_hub.deinit();
    var pool = std.Io.Threaded.init(gpa, .{ .concurrent_limit = .unlimited });
    defer pool.deinit();
    // The world's vector tiles: fetched from OpenFreeMap, kept on disk. Without a
    // cache folder the app still runs, on the bundled map alone.
    var cache_dir: ?[*:0]u8 = null;
    defer if (cache_dir) |path| c.g_free(path);
    var cache_closed: areas.Closed = .none;
    var store: ?wt.store.Store = openStore(gpa, pool.io(), &cache_dir, &cache_closed);
    defer if (store) |*open| open.deinit();
    // What the offline areas' jobs share. It outlives the worker, like the store.
    var area_base: areas.Base = undefined;
    var area_base_set = false;
    // After the worker below has joined every job: an area the user said to delete
    // or cancel just before closing is discarded now, not left for the next start.
    defer if (area_base_set) area_base.finish(gpa);
    // Place search and details. Opened once the session says whether the app is
    // offline; closed after the worker has joined every job that could be using it.
    var services: ?ws.Client = null;
    defer if (services) |*open| open.deinit();
    var rt = g.Runtime.init(gpa);
    defer rt.deinit();
    var bridge: Bridge = undefined;
    var worker: g.Worker = .{ .rt = &rt, .io = pool.io(), .gpa = gpa, .limit = worker_limit, .host = &bridge, .wake = Bridge.wakeFromPool };
    // Joins every job. Runs after the owners are closed below and before the runtime goes.
    defer worker.deinit();
    bridge.attach(&rt, &worker);
    defer bridge.detach();

    var app: state.App = undefined;
    world_hub.open(&worker, if (store) |*open| open else null, language(), envNumber("ZKIT_MAPS_TILE_DELAY_MS"));
    try app.init(&rt, &map, &worker, &box, config());
    world_hub.bundled = &map;
    app.world_hub = &world_hub;
    var app_open = true;
    defer if (app_open) app.deinit();
    var session = Session.init(&app);
    const camera = try session.restore();
    {
        const offline = try app.prefs.offline_only.getUntracked();
        services = .init(gpa, pool.io(), serviceOptions(offline));
        app.world.attach(&services.?, offline, envNumber("ZKIT_MAPS_SERVICE_DELAY_MS"));
        try app.trips.attach(.{ .client = &services.?, .delay_ms = envNumber("ZKIT_MAPS_SERVICE_DELAY_MS") });
    }
    var net: Net = undefined;
    app.areas.closed = cache_closed;
    if (store) |*open| {
        try net.start(&app, open);
        app.net = &net;
        area_base = .{ .store = open, .dir = if (cache_dir) |path| std.mem.span(path) else "", .delay_ms = envNumber("ZKIT_MAPS_AREA_DELAY_MS") };
        area_base_set = true;
        try app.areas.attach(&area_base);
    }
    // The saved trip, if there is one, is what you were planning last time.
    if (trip_file.defaultPath()) |path| {
        defer c.g_free(path);
        // The draft beside it, when there is one, is that trip as it stood when the app last closed.
        if (trip_file.open(path)) |found| {
            app.trips.file_base = found.base;
            if (found.trip) |saved| try app.trips.open(saved);
        } else |err| std.log.warn("the saved trip was not opened: {t}", .{err});
    }
    var draft = trip_file.Draft.init(&app.trips);
    try draft.watch(app.owner);
    var clock: Clock = undefined;
    try clock.start(&app);

    const shell = try Shell.create(gpa, &app, startAt(&map) orelse camera);
    try session.watch();

    const loop = c.g_main_loop_new(null, 0);
    defer c.g_main_loop_unref(loop);
    _ = c.g_signal_connect_data(shell.window, "close-request", @ptrCast(&onCloseRequest), loop, null, 0);
    // Keys go to the map first, so + and the arrows work straight away. Named before the
    // window shows, so no text box is focused, and its text selected, even for a moment.
    c.gtk_window_set_focus(@ptrCast(shell.window), shell.main.area);
    c.gtk_window_present(@ptrCast(shell.window));
    _ = c.gtk_widget_grab_focus(shell.main.area);
    c.g_main_loop_run(loop);

    // Teardown order: save, stop every effect, then widgets, then the state they pointed at.
    session.deinit();
    draft.deinit();
    clock.deinit();
    shell.closeViews();
    app.deinit();
    app_open = false;
    shell.destroy();
    try rt.executor.runUntilIdle();
    if (c.g_getenv("ZKIT_MAPS_STATS") != null) {
        std.debug.print("reactive stats at exit: owners={d} effects={d} guards={d} nodes={d} tasks={d}; executor dispatches={d}, {d} ms in effects\n", .{
            rt.stats.owners, rt.stats.effects, rt.stats.guards, rt.stats.nodes, rt.stats.tasks, bridge.dispatches, @divTrunc(bridge.micros, 1000),
        });
    }
}

test {
    try @import("discovery.zig").check();
    _ = @import("geo.zig");
    _ = @import("prefs.zig");
    _ = @import("netctl.zig");
    _ = @import("jump.zig");
    _ = @import("landmarks.zig");
    _ = @import("marks.zig");
    _ = @import("lookgate.zig");
    _ = @import("header.zig");
    _ = @import("carto.zig");
    _ = @import("worldview.zig");
    _ = @import("hours.zig");
    _ = @import("clock.zig");
    _ = @import("mapdata.zig");
    _ = @import("state.zig");
    _ = @import("pins.zig");
    _ = @import("shell.zig");
    _ = @import("trip.zig");
    _ = @import("trip_panel.zig");
    _ = @import("trip_file.zig");
    _ = @import("persist.zig");
    _ = @import("search.zig");
    _ = @import("areas.zig");
    _ = @import("route.zig");
    _ = @import("trail.zig");
    _ = @import("world.zig");
    _ = @import("tools.zig");
    _ = @import("guides.zig");
    _ = @import("guide_file.zig");
    _ = @import("ui.zig");
    _ = g;
}
