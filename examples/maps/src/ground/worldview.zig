//! The world under one map view: pictures of the ground kept as GPU textures,
//! and the names placed over them.
//!
//! The ground is cut into square pictures, 256 window pixels a side, at whole
//! zoom steps. Each is drawn once by a worker thread (fetch or read the vector
//! tile, draw it with Cairo, pick out its names) and handed back as plain
//! memory; this thread wraps it in a `GdkTexture` and from then on a frame only
//! tells the GPU where each picture goes. Nothing is drawn with Cairo per frame.
//!
//! Where a picture is not here yet, the same ground is shown from the nearest
//! coarser picture that is, stretched, and from finer ones left over from
//! zooming out. A two-by-two picture of the whole planet is kept for good, so
//! once it has arrived there is always something to show.
//!
//! Orders belong to the view's owner (`Worker.submitScoped`): closing the view
//! cancels them and nothing is delivered late. A view asks for what it shows
//! now, or while it is flying somewhere, for where it will land.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const wt = @import("world_tiles");
const geo = @import("../geo.zig");
const carto = @import("carto.zig");
const prefs = @import("../prefs.zig");
const mapdata = @import("../portland/mapdata.zig");
const render = @import("../portland/render.zig");
const Look = prefs.Look;
const Camera = geo.Camera;
const TileCoord = wt.mercator.TileCoord;

/// Side of one picture in window units.
pub const edge = 256;

/// What reaching the map server looks like right now.
pub const Trouble = enum {
    none,
    /// Offline-only is on and some of this ground was never saved.
    offline,
    /// Offline-only is on, and the map that came with the app fills in for all of it.
    offline_own,
    /// The server could not be reached, or asked us to slow down.
    no_server,
};

/// Room on the map that something of the app's own (a pin) has taken: the
/// world's names keep off it. A square, `half` window pixels each way from a
/// spot given as fractions of the planet, moved `dy` pixels down the window.
/// A name of the world's on the map, and the place it names.
pub const Named = struct {
    kind: carto.LabelKind,
    group: carto.PoiGroup,
    /// Where the place is, as fractions of the planet.
    u: f64,
    v: f64,
    name: [72]u8,
    name_len: u8,

    pub fn text(n: *const Named) []const u8 {
        return n.name[0..n.name_len];
    }

    /// What kind of place it is, in a word or two.
    pub fn word(n: *const Named) []const u8 {
        return switch (n.kind) {
            .country => "Country",
            .state => "Region",
            .city => "City",
            .town => "Town",
            .village => "Village",
            .suburb => "Neighbourhood",
            .water => "Water",
            .park => "Park",
            .peak => "Peak",
            .airport => "Airport",
            .station => "Station",
            .landmark => "Landmark",
            .poi => switch (n.group) {
                .none => "Place",
                .food => "Food and drink",
                .shop => "Shop",
                .lodging => "Place to stay",
                .culture => "Culture",
                .park => "Park",
                .transit => "Transit",
                .health => "Health",
                .learning => "School",
                .civic => "Public building",
            },
            .continent, .ocean, .shield, .highway, .road, .street => "",
        };
    }
};

pub const Claim = struct { u: f64, v: f64, dy: f32 = 0, half: f32 };

/// Shared by every view: where the vector tiles come from and which language names are in.
pub const Hub = struct {
    worker: ?*g.Worker = null,
    store: ?*wt.store.Store = null,
    lang: carto.Language = .en,
    /// The map that ships with the app. Where the world's tile cannot be had and
    /// this covers the ground, workers draw the picture from it instead.
    bundled: ?*const mapdata.Map = null,
    /// A made-up wait per picture, for seeing the stand-ins (`ZKIT_MAPS_TILE_DELAY_MS`).
    delay_ms: u32 = 0,
    /// Vector tiles decoded lately, shared between the workers: close in, dozens
    /// of pictures are cut from the same tile, and decoding it once is enough.
    mutex: std.Io.Mutex = .init,
    recent: [recent_max]?Recent = @splat(null),
    recent_clock: u64 = 0,
    /// The whole planet's tile, which ships with the app: decoded on first use, kept for good.
    planet: ?wt.mvt.Tile = null,

    const recent_max = 6;
    /// Most decoded-tile memory kept between jobs. One tile is always allowed.
    const recent_budget = 24 << 20;
    const Recent = struct { coord: TileCoord, tile: wt.mvt.Tile, used: u64 };

    pub fn open(hub: *Hub, worker: *g.Worker, store: ?*wt.store.Store, lang: carto.Language, delay_ms: u32) void {
        hub.worker = worker;
        hub.store = store;
        hub.lang = lang;
        hub.delay_ms = delay_ms;
    }

    /// Call after `Worker.deinit`: no job is left to hold a tile.
    pub fn deinit(hub: *Hub) void {
        for (&hub.recent) |*slot| if (slot.*) |*recent| {
            recent.tile.deinit();
            slot.* = null;
        };
        if (hub.planet) |*planet| planet.deinit();
        hub.planet = null;
        hub.worker = null;
        hub.store = null;
    }

    /// The planet at zoom 0 never comes from the network: it is in the app, so
    /// the first frame has real ground under it and offline never shows a bare sea.
    pub fn wholePlanet(hub: *Hub, io: std.Io, gpa: std.mem.Allocator) !wt.mvt.Tile {
        hub.mutex.lockUncancelable(io);
        defer hub.mutex.unlock(io);
        if (hub.planet == null) {
            const code: []const u8 = if (hub.lang.key_len > 5) hub.lang.key_buf[5..hub.lang.key_len] else "en";
            hub.planet = try wt.mvt.decodeForMap(gpa, @embedFile("planet.pbf"), code);
        }
        return hub.planet.?.retain();
    }

    /// Worker threads. The caller owns the returned handle.
    fn tile(hub: *Hub, io: std.Io, gpa: std.mem.Allocator, source: TileCoord, flag: *const std.atomic.Value(bool)) !wt.mvt.Tile {
        if (source.z == 0) return hub.wholePlanet(io, gpa);
        {
            hub.mutex.lockUncancelable(io);
            defer hub.mutex.unlock(io);
            for (&hub.recent) |*slot| if (slot.*) |*recent| {
                if (std.meta.eql(recent.coord, source)) {
                    hub.recent_clock += 1;
                    recent.used = hub.recent_clock;
                    return recent.tile.retain();
                }
            };
        }
        const store = hub.store orelse return error.Offline;
        var loaded = try store.load(source, flag);
        errdefer loaded.deinit();
        hub.mutex.lockUncancelable(io);
        defer hub.mutex.unlock(io);
        hub.remember(source, loaded);
        return loaded;
    }

    /// Keeps a handle on `loaded`, letting go of the least recently used to stay in budget.
    fn remember(hub: *Hub, source: TileCoord, loaded: wt.mvt.Tile) void {
        var total: usize = loaded.byteSize();
        var free: ?*?Recent = null;
        var oldest: ?*?Recent = null;
        for (&hub.recent) |*slot| {
            if (slot.*) |*recent| {
                if (std.meta.eql(recent.coord, source)) return;
                total += recent.tile.byteSize();
                if (oldest == null or recent.used < oldest.?.*.?.used) oldest = slot;
            } else if (free == null) free = slot;
        }
        while (total > recent_budget or free == null) {
            const victim = oldest orelse break;
            total -= victim.*.?.tile.byteSize();
            victim.*.?.tile.deinit();
            victim.* = null;
            free = victim;
            oldest = null;
            for (&hub.recent) |*slot| if (slot.*) |*recent| {
                if (oldest == null or recent.used < oldest.?.*.?.used) oldest = slot;
            };
        }
        const slot = free orelse return;
        hub.recent_clock += 1;
        slot.* = .{ .coord = source, .tile = loaded.retain(), .used = hub.recent_clock };
    }
};

/// One picture: which square of ground, at which step, in which look and sharpness.
pub const Key = struct {
    /// The step: the planet is `2^rank` pictures across.
    rank: u8,
    x: u32,
    y: u32,
    look: u8,
    /// The picture's side in device pixels.
    device: u16,

    fn ground(a: Key, b: Key) bool {
        return a.rank == b.rank and a.x == b.x and a.y == b.y;
    }

    fn eql(a: Key, b: Key) bool {
        return a.ground(b) and a.look == b.look and a.device == b.device;
    }

    /// The vector tile this picture is cut from, and which part of it.
    fn source(key: Key) struct { coord: TileCoord, fx: f64, fy: f64, frac: f64 } {
        // A picture is half a vector tile's side at the tile's own zoom.
        const z: u8 = @min(wt.mercator.source_zoom, key.rank -| 1);
        const shift: u5 = @intCast(key.rank - z);
        const per: f64 = @floatFromInt(@as(u32, 1) << shift);
        return .{
            .coord = .{ .z = z, .x = key.x >> shift, .y = key.y >> shift },
            .fx = @as(f64, @floatFromInt(key.x & ((@as(u32, 1) << shift) - 1))) / per,
            .fy = @as(f64, @floatFromInt(key.y & ((@as(u32, 1) << shift) - 1))) / per,
            .frac = 1 / per,
        };
    }

    fn parent(key: Key) ?Key {
        if (key.rank <= base_rank) return null;
        return .{ .rank = key.rank - 1, .x = key.x >> 1, .y = key.y >> 1, .look = key.look, .device = key.device };
    }
};

fn lookCode(look: Look) u8 {
    return @as(u8, @backingInt(look.style)) * 2 + @intFromBool(look.dark);
}

fn lookOf(code: u8) Look {
    return .{ .style = @fromBackingInt(@intCast(code / 2)), .dark = code % 2 == 1 };
}

/// The whole planet in four pictures. Kept for good as the stand-in of last resort.
const base_rank = 1;
const max_rank = 20;
/// Up to this step (country scale), a flight orders the ground it passes over.
const passing_rank = 7;

const Order = struct {
    hub: *Hub,
    key: Key,
    /// Set when the world's tile is already known to be out of reach for this
    /// reason: the picture is drawn from what ships with the app, and the
    /// network and the cache are not asked at all.
    refused: ?anyerror = null,
};

/// A finished picture as plain memory, with its names. Owned by whoever holds it.
pub const Drawn = struct {
    /// From `g_malloc`, so GDK can take it over without a copy.
    pixels: [*]u8,
    side: u32,
    names: carto.Labels,
    /// Set when this was drawn from data that ships with the app, in place of
    /// the world's own tile, which could not be had for `refused`.
    instead: Instead = .no,
    refused: anyerror = error.Unexpected,

    pub fn deinit(d: *Drawn) void {
        c.g_free(d.pixels);
        d.names.deinit();
    }
};

/// What a picture was drawn from when the world's own tile could not be had.
const Instead = enum {
    no,
    /// The bundled Portland map: see-through outside the ground it covers.
    bundled,
    /// The planet's tile, far coarser than the picture asks for.
    planet,
};

/// Runs on a worker thread. Touches only its order, the hub's shared tiles and memory it allocated.
fn work(control: g.Control, order: *const Order) anyerror!Drawn {
    const hub = order.hub;
    var waited: u32 = 0;
    while (waited < hub.delay_ms) : (waited += 10) {
        try control.check();
        try control.io.sleep(.fromMilliseconds(10), .awake);
    }
    try control.check();
    if (order.refused) |err| return standby(control, order, err);
    const key = order.key;
    const src = key.source();
    var tile = hub.tile(control.io, control.gpa, src.coord, control.flag) catch |err| return standby(control, order, err);
    defer tile.deinit();
    try control.check();
    return cut(control, hub, key, &tile, src.coord, .{ .fx = src.fx, .fy = src.fy, .frac = src.frac });
}

/// Which square of a vector tile a picture shows: its corner and side, as fractions of the tile.
const Part = struct { fx: f64, fy: f64, frac: f64 };

/// Draws the picture for `key` from that part of `tile`, and picks out its names.
fn cut(control: g.Control, hub: *Hub, key: Key, tile: *const wt.mvt.Tile, coord: TileCoord, part: Part) anyerror!Drawn {
    const spec: carto.Spec = .{
        .zoom = @floatFromInt(key.rank - 1),
        .fx = part.fx,
        .fy = part.fy,
        .frac = part.frac,
        .side = edge,
        .look = lookOf(key.look),
    };
    var names = try carto.labels(control.gpa, tile, coord, spec, &hub.lang);
    errdefer names.deinit();
    const side: c_int = key.device;
    const stride = side * 4;
    const raw = c.g_try_malloc(@intCast(stride * side)) orelse return error.OutOfMemory;
    const pixels: [*]u8 = @ptrCast(raw);
    errdefer c.g_free(pixels);
    const surface = c.cairo_image_surface_create_for_data(pixels, c.CAIRO_FORMAT_RGB24, side, side, stride) orelse return error.OutOfMemory;
    defer c.cairo_surface_destroy(surface);
    if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return error.OutOfMemory;
    {
        const cr = c.cairo_create(surface) orelse return error.OutOfMemory;
        defer c.cairo_destroy(cr);
        const sharp = @as(f64, @floatFromInt(side)) / edge;
        c.cairo_scale(cr, sharp, sharp);
        carto.draw(cr, tile, spec);
        if (c.cairo_status(cr) != c.CAIRO_STATUS_SUCCESS) return error.OutOfMemory;
    }
    c.cairo_surface_flush(surface);
    try control.check();
    return .{ .pixels = pixels, .side = @intCast(side), .names = names };
}

/// The coarsest step at which the bundled map stands in: about a 27 km
/// picture, in which downtown Portland is still a patch worth showing.
const bundled_rank = 10;
/// Up to this step (about a continent across the window) the planet's tile still
/// draws the ground truly; closer in its coastlines are too crude, and a soft
/// stretched picture says "no detail here" more honestly than sharp wrong lines.
const planet_rank = 6;

/// The picture for `key` cut from the planet's tile: real ground, far coarser than asked.
fn fromPlanet(control: g.Control, order: *const Order, err: anyerror) anyerror!Drawn {
    const key = order.key;
    if (key.rank > planet_rank) return err;
    var planet = order.hub.wholePlanet(control.io, control.gpa) catch return err;
    defer planet.deinit();
    const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(key.rank));
    var drawn = try cut(control, order.hub, key, &planet, .{ .z = 0, .x = 0, .y = 0 }, .{
        .fx = @as(f64, @floatFromInt(key.x)) / n,
        .fy = @as(f64, @floatFromInt(key.y)) / n,
        .frac = 1 / n,
    });
    drawn.instead = .planet;
    drawn.refused = err;
    return drawn;
}

/// The corners of a picture's ground, in the bundled map's own coordinates.
fn corners(map: *const mapdata.Map, key: Key) [2]geo.World.Spot {
    const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(key.rank));
    return .{
        map.world.fromUnit(.{ .x = @as(f64, @floatFromInt(key.x)) / n, .y = @as(f64, @floatFromInt(key.y)) / n }),
        map.world.fromUnit(.{ .x = @as(f64, @floatFromInt(key.x + 1)) / n, .y = @as(f64, @floatFromInt(key.y + 1)) / n }),
    };
}

/// Whether the bundled map has any of this picture's ground.
fn covers(map: *const mapdata.Map, key: Key) bool {
    const a, const b = corners(map, key);
    const on = map.bounds;
    return !(b.x <= on.x0 or a.x >= on.x1 or b.y <= on.y0 or a.y >= on.y1);
}

/// Whether a picture can be drawn from what ships with the app when the
/// world's tile cannot be had: the planet far out, the bundled map close in.
/// Must agree with `standby`.
fn shipped(hub: *const Hub, key: Key) bool {
    if (key.rank <= planet_rank) return true;
    const map = hub.bundled orelse return false;
    return key.rank >= bundled_rank and covers(map, key);
}

/// The world's tile could not be had for `err`. Where the bundled map covers
/// this picture's ground it is drawn from that, see-through outside the ground
/// it covers and with no names of its own (the view lays the bundled map's
/// names over it); elsewhere the refusal stands.
fn standby(control: g.Control, order: *const Order, err: anyerror) anyerror!Drawn {
    if (err == error.Canceled or err == error.OutOfMemory) return err;
    const map = order.hub.bundled orelse return fromPlanet(control, order, err);
    const key = order.key;
    if (key.rank < bundled_rank) return fromPlanet(control, order, err);
    const a, const b = corners(map, key);
    const on = map.bounds;
    if (!covers(map, key)) return fromPlanet(control, order, err);
    try control.check();
    const side: c_int = key.device;
    const stride = side * 4;
    const raw = c.g_try_malloc0(@intCast(stride * side)) orelse return error.OutOfMemory;
    const pixels: [*]u8 = @ptrCast(raw);
    errdefer c.g_free(pixels);
    const surface = c.cairo_image_surface_create_for_data(pixels, c.CAIRO_FORMAT_ARGB32, side, side, stride) orelse return error.OutOfMemory;
    defer c.cairo_surface_destroy(surface);
    if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return error.OutOfMemory;
    {
        const cr = c.cairo_create(surface) orelse return error.OutOfMemory;
        defer c.cairo_destroy(cr);
        const sharp = @as(f64, @floatFromInt(side)) / edge;
        c.cairo_scale(cr, sharp, sharp);
        const cam: Camera = .{ .x = (a.x + b.x) / 2, .y = (a.y + b.y) / 2, .zoom = @floatCast(edge / (b.x - a.x)) };
        // The bundled map stops at a straight edge. Past it the picture is left
        // clear, so whatever the view has of that ground shows through.
        const size: geo.Size = .{ .w = edge, .h = edge };
        const nw = cam.toScreen(size, .{ .x = on.x0, .y = on.y0 });
        const se = cam.toScreen(size, .{ .x = on.x1, .y = on.y1 });
        c.cairo_rectangle(cr, nw.x, nw.y, se.x - nw.x, se.y - nw.y);
        c.cairo_clip(cr);
        render.drawBase(cr, map, cam, .{ .w = edge, .h = edge }, lookOf(key.look).dark);
        if (c.cairo_status(cr) != c.CAIRO_STATUS_SUCCESS) return error.OutOfMemory;
    }
    c.cairo_surface_flush(surface);
    try control.check();
    return .{ .pixels = pixels, .side = @intCast(side), .names = .{ .arena = .init(control.gpa) }, .instead = .bundled, .refused = err };
}

/// A view's window onto the world: the camera, in the numbers pictures are laid out with.
const Sight = struct {
    /// The planet's width in window pixels at this zoom.
    span: f64,
    /// The window's top-left corner, as fractions of the planet.
    u0: f64,
    v0: f64,
    w: f64,
    h: f64,
    /// Device pixels per window unit.
    sharp: f64,

    fn of(world: geo.World, cam: Camera, size: geo.Size, sharp: f64) Sight {
        const span = @as(f64, cam.zoom) * world.width();
        const centre = world.unit(.{ .x = cam.x, .y = cam.y });
        return .{ .span = span, .u0 = centre.x - size.w / 2 / span, .v0 = centre.y - size.h / 2 / span, .w = size.w, .h = size.h, .sharp = sharp };
    }

    /// The map zoom as web maps count it.
    fn zoom(s: Sight) f64 {
        return @log2(s.span / 512.0);
    }

    /// The step whose pictures are nearest their natural size at this zoom.
    fn rank(s: Sight) u8 {
        return @intFromFloat(std.math.clamp(@floor(s.zoom() + 0.5) + 1, base_rank, max_rank));
    }

    /// Where line `i` of the picture grid at `r` falls, in whole device pixels.
    /// Neighbours share the rounded line, so they meet exactly: no gap, no overlap.
    fn lineX(s: Sight, r: u8, i: i64) f64 {
        const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(r));
        return @round((@as(f64, @floatFromInt(i)) / n - s.u0) * s.span * s.sharp);
    }

    fn lineY(s: Sight, r: u8, i: i64) f64 {
        const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(r));
        return @round((@as(f64, @floatFromInt(i)) / n - s.v0) * s.span * s.sharp);
    }

    const Range = struct {
        rank: u8,
        x0: i64,
        y0: i64,
        x1: i64,
        y1: i64,

        fn count(r: Range) usize {
            if (r.x1 < r.x0 or r.y1 < r.y0) return 0;
            return @intCast((r.x1 - r.x0 + 1) * (r.y1 - r.y0 + 1));
        }

        /// The column, wrapped round the planet.
        fn column(r: Range, x: i64) u32 {
            return @intCast(@mod(x, @as(i64, 1) << @intCast(r.rank)));
        }

        fn has(r: Range, key: Key) bool {
            if (key.rank != r.rank or key.y < r.y0 or key.y > r.y1) return false;
            const n = @as(i64, 1) << @intCast(r.rank);
            if (r.x1 - r.x0 + 1 >= n) return true;
            const first = @mod(r.x0, n);
            const last = @mod(r.x1, n);
            return if (first <= last) key.x >= first and key.x <= last else key.x >= first or key.x <= last;
        }

        fn grown(r: Range, by: i64) Range {
            const n = @as(i64, 1) << @intCast(r.rank);
            return .{ .rank = r.rank, .x0 = r.x0 - by, .y0 = @max(0, r.y0 - by), .x1 = r.x1 + by, .y1 = @min(n - 1, r.y1 + by) };
        }
    };

    /// The pictures at step `r` that the window touches. Columns run on past the
    /// date line; rows stop at the poles.
    fn range(s: Sight, r: u8) Range {
        const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(r));
        const last: i64 = @intFromFloat(n - 1);
        return .{
            .rank = r,
            .x0 = @intFromFloat(@floor(s.u0 * n)),
            .y0 = std.math.clamp(@as(i64, @intFromFloat(@floor(s.v0 * n))), 0, last),
            .x1 = @intFromFloat(@floor((s.u0 + (s.w - 0.01) / s.span) * n)),
            .y1 = std.math.clamp(@as(i64, @intFromFloat(@floor((s.v0 + (s.h - 0.01) / s.span) * n))), 0, last),
        };
    }
};

/// One map view's pictures and names. UI thread only.
pub const Layer = struct {
    gpa: std.mem.Allocator,
    hub: ?*Hub = null,
    owner: g.Owner = undefined,
    world: geo.World,
    /// Fires when something new is ready to show. The view's repaint effect tracks it.
    arrived: g.Trigger = undefined,
    /// Whether the map server can be reached, for the view's notice.
    trouble: g.RwSignal(Trouble) = undefined,

    slots: [capacity]?Tile = @splat(null),
    held: usize = 0,
    frame: u32 = 0,
    flying: [max_flying]?Flight = @splat(null),
    flying_count: usize = 0,
    /// Orders sent to workers so far; the last one's number.
    ordered: u64 = 0,
    /// Callbacks from orders that had already been called back and replaced.
    retired: u64 = 0,
    /// Pictures that could not be had, and when to try again.
    /// Pictures that could not be had, by their ground, and when to ask again.
    misses: std.AutoHashMapUnmanaged(Ground, Miss) = .empty,
    /// Counts each time the misses were wiped. An order sent before a wipe
    /// may not record a miss after it: going online must not be undone by a
    /// refusal from when the map was offline.
    wipes: u32 = 0,
    /// One timer for the earliest moment a missed picture on show may be asked
    /// for again, so the retry happens with no hand on the map.
    wake: c.guint = 0,
    wake_at: i64 = 0,
    /// Bumped whenever the set of pictures changes, so names are placed afresh.
    generation: u64 = 0,

    names: Names,
    /// The look and sharpness of the last frame.
    look: u8 = 0,
    device: u16 = edge,
    /// The window's pictures as last painted: what a change of look has to fill. See `ready`.
    window: ?Sight.Range = null,
    /// Whether the last frame showed ground drawn from the bundled map.
    bundled_shown: bool = false,

    // Counters for the stats line and the tests.
    rendered: u64 = 0,
    soft_frames: u64 = 0,
    frames: u64 = 0,
    canceled: u64 = 0,
    announced: u64 = 0,

    const capacity = 384;
    const max_flying = 6;
    /// Far more than any window shows; past this the oldest refusals are let go.
    const max_misses = 4096;
    const Ground = struct { rank: u8, x: u32, y: u32 };
    /// Most pixel memory one view's pictures may hold. Up to `max_flying` more
    /// can be with the workers at any moment. The GPU keeps its own copy.
    pub const budget = 64 << 20;

    const Tile = struct {
        key: Key,
        texture: *c.GdkTexture,
        bytes: usize,
        names: carto.Labels,
        used: u32,
        /// Drawn from data that ships with the app, until the world's own picture can be had.
        instead: Instead = .no,
    };
    /// `serial` names this one submission: the same picture can be ordered,
    /// called back and ordered again before the first order's callback arrives.
    const Flight = struct { key: Key, token: g.CancelToken, serial: u64 };
    /// `err` is why; `dry` that drawing it from what ships with the app failed too.
    const Miss = struct { again: i64, tries: u8, offline: bool, lasting: bool, err: anyerror, dry: bool = false };

    /// `layer` must stay at this address until `deinit`. `owner` is the view's.
    pub fn init(layer: *Layer, gpa: std.mem.Allocator, owner: g.Owner, hub: ?*Hub, world: geo.World) !void {
        layer.* = .{ .gpa = gpa, .hub = hub, .owner = owner, .world = world, .names = .init(gpa) };
        layer.arrived = try g.Trigger.new(owner);
        layer.trouble = try .new(owner, .none);
    }

    /// Call after the view's owner is disposed: that cancels every order still out.
    pub fn deinit(layer: *Layer) void {
        if (layer.wake != 0) _ = c.g_source_remove(layer.wake);
        layer.wake = 0;
        layer.misses.deinit(layer.gpa);
        layer.flying = @splat(null);
        layer.flying_count = 0;
        layer.names.deinit();
        for (&layer.slots) |*slot| if (slot.*) |*tile| {
            c.g_object_unref(tile.texture);
            tile.names.deinit();
            slot.* = null;
        };
        layer.held = 0;
        layer.hub = null;
    }

    fn tileBytes(device: u16) usize {
        return @as(usize, device) * device * 4;
    }

    fn find(layer: *Layer, key: Key) ?*Tile {
        for (&layer.slots) |*slot| if (slot.*) |*tile| {
            if (tile.key.eql(key)) return tile;
        };
        return null;
    }

    /// The picture of this ground in any look or sharpness, the current one for preference.
    /// A picture of this ground in this look, at any sharpness. A stand-in is
    /// never taken from another look: one frame holds one look.
    fn findLook(layer: *Layer, key: Key) ?*Tile {
        var other: ?*Tile = null;
        for (&layer.slots) |*slot| if (slot.*) |*tile| {
            if (!tile.key.ground(key) or tile.key.look != key.look) continue;
            if (tile.key.device == key.device) return tile;
            other = tile;
        };
        return other;
    }

    fn findGround(layer: *Layer, key: Key) ?*Tile {
        var other: ?*Tile = null;
        for (&layer.slots) |*slot| if (slot.*) |*tile| {
            if (!tile.key.ground(key)) continue;
            if (tile.key.look == key.look and tile.key.device == key.device) return tile;
            if (other == null or tile.key.look == key.look) other = tile;
        };
        return other;
    }

    fn inFlight(layer: *Layer, key: Key) bool {
        for (layer.flying) |slot| if (slot) |flight| {
            if (flight.key.eql(key)) return true;
        };
        return false;
    }

    fn groundOf(key: Key) Ground {
        return .{ .rank = key.rank, .x = key.x, .y = key.y };
    }

    /// The refusal still in force for this ground, if there is one.
    fn refusal(layer: *Layer, key: Key, now: i64) ?Miss {
        const old = layer.misses.get(groundOf(key)) orelse return null;
        return if (now < old.again) old else null;
    }

    fn missed(layer: *Layer, key: Key, now: i64) bool {
        return layer.refusal(key, now) != null;
    }

    /// The device picture side for this display: 256 window pixels, in whole device pixels.
    /// Three quarters of a picture's full side, in whole sixteens, never under 192.
    fn softerSide(full: u16) u16 {
        return @min(full, @max(192, (full * 3 / 4 + 8) / 16 * 16));
    }

    fn deviceSide(sharp: f64) u16 {
        return @intFromFloat(std.math.clamp(@round(edge * sharp), 64, 1024));
    }

    /// Lays this frame's ground into `snapshot` and orders what is missing.
    /// `ahead` is where a running animation will end; while it runs, pictures
    /// are ordered for there, not for the ground passing underneath.
    /// The snapshot must already be in whole device pixels: scaled by one over
    /// the display's sharpness, with the view's corner on a pixel.
    pub fn paint(layer: *Layer, snapshot: ?*c.GtkSnapshot, cam: Camera, size: geo.Size, sharp: f64, look: Look, ahead: ?Camera) void {
        layer.paintAs(snapshot, cam, size, sharp, look, look, ahead);
    }

    /// As `paint`, with the look on show and the look chosen told apart. They
    /// differ for a moment after the user picks another: this frame is drawn in
    /// `shown`, whole, while the workers are asked for what `chosen` needs to
    /// take over all at once. Whoever owns the look on show asks `ready` when
    /// pictures arrive, and changes `shown` for every map and the window together.
    pub fn paintAs(layer: *Layer, snapshot: ?*c.GtkSnapshot, cam: Camera, size: geo.Size, sharp: f64, shown: Look, chosen: Look, ahead: ?Camera) void {
        if (size.w < 1 or size.h < 1) return;
        layer.frame +%= 1;
        layer.frames += 1;
        const sight: Sight = .of(layer.world, cam, size, sharp);
        const full = deviceSide(sharp);
        const softer = softerSide(full);
        var device = full;
        var rank = sight.rank();
        var range = sight.range(rank);
        // Most of the budget may go to the window; the rest is for stand-ins and the ring.
        const room = budget * 3 / 4;
        const count = range.count();
        if (layer.device == softer and softer < full and count * tileBytes(softer) <= room and count * (tileBytes(full) + tileBytes(softer)) > budget) {
            // Already softer, and sharp pictures would not yet fit beside these while
            // they take over: stay, rather than go over the budget or flip back and forth.
            device = softer;
        } else if (count * tileBytes(full) <= room) {
            device = full;
        } else if (softer < full and count * tileBytes(softer) <= room) {
            // A big sharp window, in the half of a zoom step where pictures are shown
            // smaller than they were drawn: pictures three quarters the size still
            // land about one to one on the screen, and cost little more than half.
            device = softer;
        } else {
            // A window too big even for those gets a coarser step, then pictures at
            // one device pixel per window unit, rather than going over.
            if (rank > base_rank + 1) {
                rank -= 1;
                range = sight.range(rank);
            }
            if (range.count() * tileBytes(device) > room) device = edge;
        }
        const now = c.g_get_monotonic_time();
        // The look the workers are asked for, and the look this frame shows.
        const code = lookCode(chosen);
        const show = lookCode(shown);
        if (show != layer.look or device != layer.device) layer.generation += 1;
        layer.look = show;
        layer.device = device;
        layer.window = range;

        // The ground colour first: the open sea, which is most of what is ever missing.
        const pal = carto.Palette.of(lookOf(show));
        if (snapshot) |s| {
            const rgba: c.GdkRGBA = .{ .red = @floatCast(pal.water.r), .green = @floatCast(pal.water.g), .blue = @floatCast(pal.water.b), .alpha = 1 };
            const all: c.graphene_rect_t = rect(0, 0, @ceil(size.w * sharp) + 1, @ceil(size.h * sharp) + 1);
            c.gtk_snapshot_append_color(s, &rgba, &all);
        }

        var missing: usize = 0;
        // What the pictures on show were refused for, and when the first may be asked for again.
        var tally: Tally = .{};
        var y = range.y0;
        while (y <= range.y1) : (y += 1) {
            var x = range.x0;
            while (x <= range.x1) : (x += 1) {
                const key: Key = .{ .rank = rank, .x = range.column(x), .y = @intCast(y), .look = show, .device = device };
                const x0 = sight.lineX(rank, x);
                const y0 = sight.lineY(rank, y);
                const x1 = sight.lineX(rank, x + 1);
                const y1 = sight.lineY(rank, y + 1);
                if (layer.find(key)) |tile| {
                    tile.used = layer.frame;
                    if (tile.instead != .no) tally.add(layer.refusal(key, now), tile.instead == .bundled);
                    // The bundled map may not cover its whole square: the coarser ground goes under it.
                    if (tile.instead == .bundled) if (snapshot) |s| layer.standIn(s, sight, key, x, y, .{ x0, y0, x1, y1 }, false);
                    if (snapshot) |s| put(s, tile.texture, x0, y0, x1 - x0, y1 - y0);
                    continue;
                }
                missing += 1;
                tally.add(layer.refusal(key, now), false);
                if (snapshot) |s| layer.standIn(s, sight, key, x, y, .{ x0, y0, x1, y1 }, true);
            }
        }
        if (missing != 0) layer.soft_frames += 1;
        // After a zoom out the pictures from before are several steps finer than
        // this window's. Over the coarse stand-ins they keep the ground that was
        // just on show sharp, shrunk, until the window's own pictures arrive.
        if (missing != 0) if (snapshot) |s| {
            const n = @as(i64, 1) << @intCast(rank);
            var deeper: u8 = 2;
            while (deeper <= 4 and rank + deeper <= max_rank) : (deeper += 1) {
                for (&layer.slots) |*slot| if (slot.*) |*tile| {
                    if (tile.key.rank != rank + deeper or tile.key.look != show or tile.instead == .bundled) continue;
                    const over: Key = .{ .rank = rank, .x = tile.key.x >> @intCast(deeper), .y = tile.key.y >> @intCast(deeper), .look = show, .device = device };
                    if (over.y < range.y0 or over.y > range.y1) continue;
                    // The copy of that column inside the window, if there is one.
                    const col = @as(i64, over.x) + n * @divFloor(range.x1 - @as(i64, over.x), n);
                    if (col < range.x0 or layer.find(over) != null) continue;
                    const fine_n = @as(i64, 1) << @intCast(deeper);
                    const cx = col * fine_n + (@as(i64, tile.key.x) & (fine_n - 1));
                    const cy: i64 = tile.key.y;
                    const x0 = sight.lineX(tile.key.rank, cx);
                    const y0 = sight.lineY(tile.key.rank, cy);
                    put(s, tile.texture, x0, y0, sight.lineX(tile.key.rank, cx + 1) - x0, sight.lineY(tile.key.rank, cy + 1) - y0);
                };
            }
        };

        // What to have the workers draw, most wanted first: this window (or where the
        // animation ends), then a few far coarser pictures of the same ground so
        // that zooming out shows a soft map at once rather than a flat colour,
        // then the ring just outside the window, ready for the next slide.
        var wanted: [5]?Sight.Range = @splat(null);
        if (code != show) {
            // Another look is on its way in: only what it needs to take over.
            const need = layer.takeover(range, device, now);
            wanted[0] = need.cover;
            if (need.full) wanted[1] = range;
        } else if (ahead) |to| {
            const there: Sight = .of(layer.world, to, size, sharp);
            var r = there.rank();
            var to_range = there.range(r);
            if (to_range.count() * tileBytes(device) > budget * 3 / 4 and r > base_rank + 1) {
                r -= 1;
                to_range = there.range(r);
            }
            // First a picture or two of the whole landing ground, three steps coarser:
            // one fetch gives the window a soft real map, which then sharpens, rather
            // than sharp squares arriving one by one on a flat colour.
            if (r > base_rank + 3) wanted[0] = there.range(r - 3);
            wanted[1] = to_range;
            // On the way, the ground passing under is asked for coarsely: far out, as it
            // is; closer in, a few steps coarser and in steps of three, so that an order
            // stays wanted long enough to arrive and a handful of pictures fill the window.
            if (rank != r) {
                const under: u8 = if (rank <= passing_rank) rank else @max(base_rank + 1, (rank - 2) / 3 * 3);
                wanted[2] = sight.range(under);
            }
        } else if (missing != 0) {
            // New ground with no hand moving it there: the same soft cover first.
            if (rank > base_rank + 3) wanted[0] = sight.range(rank - 3);
            wanted[1] = range;
        } else {
            wanted[0] = range;
            for ([_]u8{ 3, 6 }, 2..) |up, i| {
                if (rank > base_rank + up) wanted[i] = sight.range(rank - up).grown(1);
            }
            wanted[4] = range.grown(1);
        }
        layer.cancelUnwanted(&wanted, device, code);
        // The planet in four pictures, once, for good.
        layer.order(whole_planet, device, code, now, true);
        for (wanted, 0..) |maybe, i| if (maybe) |want| layer.order(want, device, code, now, i < 4);
        layer.trim(budget);
        layer.bundled_shown = tally.bundled;
        layer.note(tally.trouble());
        layer.wakeAt(tally.next_try, now);
    }

    /// Whether every picture of `range` is here in this look and sharpness.
    fn has(layer: *Layer, range: Sight.Range, code: u8, device: u16) bool {
        var y = range.y0;
        while (y <= range.y1) : (y += 1) {
            var x = range.x0;
            while (x <= range.x1) : (x += 1) {
                if (layer.find(.{ .rank = range.rank, .x = range.column(x), .y = @intCast(y), .look = code, .device = device }) == null) return false;
            }
        }
        return true;
    }

    /// Whether nothing more of `range` is to come: every picture is here, or
    /// cannot be had from anywhere for now (refused, and not ground that ships
    /// with the app). A picture merely not asked for yet, or in the air, is to come.
    fn settled(layer: *Layer, hub: *const Hub, range: Sight.Range, code: u8, device: u16, now: i64) bool {
        var y = range.y0;
        while (y <= range.y1) : (y += 1) {
            var x = range.x0;
            while (x <= range.x1) : (x += 1) {
                const key: Key = .{ .rank = range.rank, .x = range.column(x), .y = @intCast(y), .look = code, .device = device };
                if (layer.find(key) != null) continue;
                const old = layer.refusal(key, now) orelse return false;
                if (!old.dry and shipped(hub, key)) return false;
            }
        }
        return true;
    }

    /// What of another look must be here before the window changes to it.
    const Takeover = struct {
        /// The window's ground two steps coarser, a sixteenth of the pictures:
        /// asked for first, so whatever else is late, the new look has real
        /// ground under every part of the window. Null where the planet's four
        /// pictures are cover enough.
        cover: ?Sight.Range,
        /// Whether the window's own pictures are waited for too: when it is as
        /// whole now as it can be (nothing of it still to come; a square that
        /// cannot be had at all, like ground past the edge of the bundled map
        /// offline, does not count against it) and both looks, the cover and
        /// the planet fit in memory side by side. Then the change is from sharp to sharp. Otherwise it is to
        /// the cover, a soft whole map in the new look, which then sharpens.
        full: bool,
    };

    fn takeover(layer: *Layer, range: Sight.Range, device: u16, now: i64) Takeover {
        const cover: ?Sight.Range = if (range.rank <= base_rank + 2) null else .{
            .rank = range.rank - 2,
            .x0 = @divFloor(range.x0, 4),
            .y0 = @divFloor(range.y0, 4),
            .x1 = @divFloor(range.x1, 4),
            .y1 = @divFloor(range.y1, 4),
        };
        // Both looks of the window, the cover, and the planet in both looks.
        const pictures = range.count() * 2 + (if (cover) |cv| cv.count() else 0) + 2 * whole_planet.count();
        const hub = layer.hub orelse return .{ .cover = cover, .full = false };
        return .{ .cover = cover, .full = pictures * tileBytes(device) <= budget and layer.settled(hub, range, layer.look, device, now) };
    }

    const whole_planet: Sight.Range = .{ .rank = base_rank, .x0 = 0, .y0 = 0, .x1 = 1, .y1 = 1 };

    /// Whether the window as last painted can change to `look` in one frame with
    /// no hole and nothing of the old look left in it, or has nothing more to
    /// wait for: a picture it needs cannot be had from anywhere for now. A lull
    /// between orders is neither. Not on the frame's path: asked when pictures arrive.
    pub fn ready(layer: *Layer, look: Look, now: i64) bool {
        const code = lookCode(look);
        if (code == layer.look) return true;
        const range = layer.window orelse return true;
        const hub = layer.hub orelse return true;
        if (hub.worker == null) return true;
        // The planet is in the app, so its pictures in the new look always come.
        if (!layer.has(whole_planet, code, layer.device)) return false;
        const need = layer.takeover(range, layer.device, now);
        if (need.cover) |cover| if (!layer.settled(hub, cover, code, layer.device, now)) return false;
        return !need.full or layer.settled(hub, range, code, layer.device, now);
    }

    /// What the refusals of the pictures on show add up to.
    const Tally = struct {
        /// Squares refused offline with nothing of the app's own to show, and with the bundled map.
        gap: u32 = 0,
        own: u32 = 0,
        no_server: bool = false,
        bundled: bool = false,
        next_try: ?i64 = null,

        fn add(tally: *Tally, refused: ?Miss, bundled: bool) void {
            if (bundled) tally.bundled = true;
            const old = refused orelse return;
            if (old.offline) {
                if (bundled) tally.own += 1 else tally.gap += 1;
            } else if (!old.lasting) {
                if (old.tries >= 2) tally.no_server = true;
                if (tally.next_try == null or old.again < tally.next_try.?) tally.next_try = old.again;
            }
        }

        fn trouble(tally: Tally) Trouble {
            if (tally.no_server) return .no_server;
            // With the bundled map filling a good part of the window, that is what there
            // is to say, even if its edge is in view. As a patch in a window of unsaved
            // ground, the unsaved ground is the news, and the way back is offered.
            if (tally.own != 0 and tally.own * 3 >= tally.gap) return .offline_own;
            return if (tally.gap + tally.own != 0) .offline else .none;
        }
    };

    /// Arms the one timer for `at`, the earliest retry among the pictures on show.
    fn wakeAt(layer: *Layer, at: ?i64, now: i64) void {
        const when = at orelse {
            if (layer.wake != 0) _ = c.g_source_remove(layer.wake);
            layer.wake = 0;
            return;
        };
        if (layer.wake != 0) {
            if (layer.wake_at == when) return;
            _ = c.g_source_remove(layer.wake);
        }
        layer.wake_at = when;
        const ms: c.guint = @intCast(std.math.clamp(@divTrunc(when - now, 1000) + 20, 20, 3_600_000));
        layer.wake = c.g_timeout_add(ms, onWake, layer);
    }

    /// The wait is over: a new frame asks again. Removed in `deinit`, so the view is alive.
    fn onWake(data: ?*anyopaque) callconv(.c) c.gboolean {
        const layer: *Layer = @ptrCast(@alignCast(data.?));
        layer.wake = 0;
        layer.announce() catch {};
        return 0;
    }

    fn rect(x: f64, y: f64, w: f64, h: f64) c.graphene_rect_t {
        return .{ .origin = .{ .x = @floatCast(x), .y = @floatCast(y) }, .size = .{ .width = @floatCast(w), .height = @floatCast(h) } };
    }

    fn put(snapshot: *c.GtkSnapshot, texture: *c.GdkTexture, x: f64, y: f64, w: f64, h: f64) void {
        if (w <= 0 or h <= 0) return;
        const where = rect(x, y, w, h);
        c.gtk_snapshot_append_scaled_texture(snapshot, texture, c.GSK_SCALING_FILTER_LINEAR, &where);
    }

    /// Shows the ground of a missing picture from what is on hand: the nearest
    /// coarser picture, then any finer ones over it.
    /// `same` allows the same square in another look; false when that square is itself being shown.
    fn standIn(layer: *Layer, snapshot: *c.GtkSnapshot, sight: Sight, key: Key, x: i64, y: i64, box: [4]f64, same: bool) void {
        const clip = rect(box[0], box[1], box[2] - box[0], box[3] - box[1]);
        if (clip.size.width <= 0 or clip.size.height <= 0) return;
        // The same ground at another sharpness is the best stand-in of all.
        if (same) if (layer.findLook(key)) |other| {
            other.used = layer.frame;
            return put(snapshot, other.texture, box[0], box[1], box[2] - box[0], box[3] - box[1]);
        };
        var up = key;
        var steps: u6 = 0;
        while (up.parent()) |parent| {
            up = parent;
            steps += 1;
            const tile = layer.findLook(up) orelse continue;
            tile.used = layer.frame;
            // The coarser picture's own square, by the same rounded lines, cut to this one's.
            const ax = x >> steps;
            const ay = y >> steps;
            const x0 = sight.lineX(up.rank, ax);
            const y0 = sight.lineY(up.rank, ay);
            c.gtk_snapshot_push_clip(snapshot, &clip);
            put(snapshot, tile.texture, x0, y0, sight.lineX(up.rank, ax + 1) - x0, sight.lineY(up.rank, ay + 1) - y0);
            c.gtk_snapshot_pop(snapshot);
            break;
        }
        // Finer pictures left from before a zoom out, over whatever is underneath.
        if (!same or key.rank >= max_rank) return;
        for (0..4) |i| {
            const dx: i64 = @intCast(i & 1);
            const dy: i64 = @intCast(i >> 1);
            const child: Key = .{ .rank = key.rank + 1, .x = key.x * 2 + @as(u32, @intCast(dx)), .y = key.y * 2 + @as(u32, @intCast(dy)), .look = key.look, .device = key.device };
            const tile = layer.findLook(child) orelse continue;
            tile.used = layer.frame;
            const cx = x * 2 + dx;
            const cy = y * 2 + dy;
            const x0 = sight.lineX(child.rank, cx);
            const y0 = sight.lineY(child.rank, cy);
            put(snapshot, tile.texture, x0, y0, sight.lineX(child.rank, cx + 1) - x0, sight.lineY(child.rank, cy + 1) - y0);
        }
    }

    /// Orders out for ground no longer wanted are called back: a fling across a
    /// continent leaves nothing queued behind it.
    fn cancelUnwanted(layer: *Layer, wanted: []const ?Sight.Range, device: u16, code: u8) void {
        for (&layer.flying) |*slot| if (slot.*) |flight| {
            const key = flight.key;
            if (key.rank == base_rank) continue;
            if (key.look == code and key.device == device) {
                const still = for (wanted) |maybe| {
                    if (maybe) |want| if (want.grown(1).has(key)) break true;
                } else false;
                if (still) continue;
            }
            flight.token.cancel();
            slot.* = null;
            layer.flying_count -= 1;
            layer.canceled += 1;
        };
    }

    /// Sends orders for the missing pictures of `range`, nearest its middle first,
    /// while there is room in the air. Extras (`must` false) only while they fit the budget.
    fn order(layer: *Layer, range: Sight.Range, device: u16, code: u8, now: i64, must: bool) void {
        const hub = layer.hub orelse return;
        const worker = hub.worker orelse return;
        if (range.count() == 0 or range.count() > 1024) return;
        const mid_x = @as(f64, @floatFromInt(range.x0 + range.x1)) / 2;
        const mid_y = @as(f64, @floatFromInt(range.y0 + range.y1)) / 2;
        if (must and layer.flying_count >= max_flying) {
            var ty = range.y0;
            while (ty <= range.y1) : (ty += 1) {
                var tx = range.x0;
                while (tx <= range.x1) : (tx += 1) {
                    if (layer.find(.{ .rank = range.rank, .x = range.column(tx), .y = @intCast(ty), .look = code, .device = device })) |have| have.used = layer.frame;
                }
            }
        }
        while (layer.flying_count < max_flying) {
            // The nearest missing one not already asked for.
            var best: ?Key = null;
            var best_refused: ?anyerror = null;
            var best_far: f64 = std.math.floatMax(f64);
            var y = range.y0;
            while (y <= range.y1) : (y += 1) {
                var x = range.x0;
                while (x <= range.x1) : (x += 1) {
                    const far = std.math.hypot(@as(f64, @floatFromInt(x)) - mid_x, @as(f64, @floatFromInt(y)) - mid_y);
                    if (far >= best_far) continue;
                    const key: Key = .{ .rank = range.rank, .x = range.column(x), .y = @intCast(y), .look = code, .device = device };
                    var here = false;
                    if (layer.find(key)) |have| {
                        // Wanted and here: it stays, even if it is not on show this frame.
                        if (must) have.used = layer.frame;
                        // One from the bundled map is asked for again once its refusal lapses.
                        if (have.instead == .no) continue;
                        here = true;
                    }
                    if (layer.inFlight(key)) continue;
                    var refused: ?anyerror = null;
                    if (layer.refusal(key, now)) |old| {
                        // The refusal is for the ground, whatever the look or sharpness. It
                        // holds the network off; it does not stop this look's picture being
                        // drawn from what ships with the app, which asks nothing of anyone.
                        if (here or old.dry or !shipped(hub, key)) continue;
                        refused = old.err;
                    }
                    best = key;
                    best_refused = refused;
                    best_far = far;
                }
            }
            const key = best orelse return;
            if (!must and layer.held + (layer.flying_count + 1) * tileBytes(device) > budget) return;
            const free = for (&layer.flying) |*slot| {
                if (slot.* == null) break slot;
            } else return;
            const serial = layer.ordered + 1;
            const token = worker.submitScoped(layer.owner, Order, Drawn, .{ .hub = hub, .key = key, .refused = best_refused }, Landing{ .layer = layer, .key = key, .serial = serial, .wipes = layer.wipes, .local = best_refused != null }, work, Landing.land) catch return;
            layer.ordered = serial;
            free.* = .{ .key = key, .token = token, .serial = serial };
            layer.flying_count += 1;
        }
    }

    const Landing = struct {
        layer: *Layer,
        key: Key,
        serial: u64,
        /// `Layer.wipes` when the order was sent.
        wipes: u32,
        /// Sent only to draw from what ships with the app: the refusal it rests on stands as it is.
        local: bool = false,

        /// Runs on the UI thread, once per order, while the view is alive. An
        /// order that was called back still lands here, with `error.Canceled`,
        /// and by then the same picture may have been ordered again: only the
        /// submission this callback belongs to is taken off the list.
        fn land(l: Landing, result: anyerror!Drawn) anyerror!void {
            const layer = l.layer;
            const mine = for (&layer.flying) |*slot| {
                if (slot.*) |flight| if (flight.serial == l.serial) break slot;
            } else null;
            const slot = mine orelse {
                // Called back earlier and its place given away: nothing of it is wanted.
                layer.retired += 1;
                var late = result catch return;
                return late.deinit();
            };
            slot.* = null;
            layer.flying_count -= 1;
            var drawn = result catch |err| {
                // A refusal from before the misses were wiped says nothing about now.
                if (l.local) {
                    // Nothing shipped could be drawn either: not tried again while the refusal lasts.
                    if (err != error.Canceled) if (layer.misses.getPtr(groundOf(l.key))) |old| {
                        old.dry = true;
                    };
                } else if (l.wipes == layer.wipes) layer.miss(l.key, err);
                // Something else may be waiting for the place in the air this one held.
                return layer.announce();
            };
            if (drawn.instead != .no) {
                if (!l.local and l.wipes == layer.wipes) layer.miss(l.key, drawn.refused);
            } else layer.forgive(l.key);
            for (&layer.slots) |*held| if (held.*) |*have| {
                if (!have.key.eql(l.key)) continue;
                // The world's own picture takes the place of one from the bundled map; nothing else is replaced.
                if (have.instead != .no and drawn.instead == .no) {
                    layer.release(held);
                    break;
                }
                drawn.deinit();
                // A refusal has a new wait: the next frame arms the timer for it.
                return layer.announce();
            };
            try layer.keep(l.key, &drawn);
            try layer.announce();
        }
    };

    /// Remembers that a picture could not be had, so it is not asked for again at once.
    fn miss(layer: *Layer, key: Key, err: anyerror) void {
        if (err == error.Canceled) return;
        const now = c.g_get_monotonic_time();
        const offline = err == error.Offline;
        const lasting = err == error.NotFound;
        if (layer.misses.count() >= max_misses) layer.prune(now);
        const entry = layer.misses.getOrPut(layer.gpa, groundOf(key)) catch return;
        const tries: u8 = if (entry.found_existing) entry.value_ptr.tries else 0;
        // Not saved and offline: nothing changes until the switch does. A place with no
        // tile at all stays empty. Anything else is tried again, a little later each time.
        const wait_s: i64 = if (offline) 3600 else if (lasting) 600 else switch (tries) {
            0 => 2,
            1 => 5,
            2 => 15,
            else => 45,
        };
        entry.value_ptr.* = .{ .again = now + wait_s * std.time.us_per_s, .tries = tries +| 1, .offline = offline, .lasting = lasting, .err = err };
        if (!offline and !lasting) std.log.info("map picture {d}/{d}/{d}: {t}; trying again in {d} s", .{ key.rank, key.x, key.y, err, wait_s });
    }

    /// Lets go of refusals whose wait is over; if every one is still in force, of all of them.
    fn prune(layer: *Layer, now: i64) void {
        var it = layer.misses.iterator();
        var kept: usize = 0;
        while (it.next()) |entry| {
            if (now >= entry.value_ptr.again) layer.misses.removeByPtr(entry.key_ptr) else kept += 1;
        }
        if (kept >= max_misses) layer.misses.clearRetainingCapacity();
    }

    fn forgive(layer: *Layer, key: Key) void {
        _ = layer.misses.remove(groundOf(key));
    }

    /// Forgets what could not be had, so everything is tried again now: the user
    /// asked to retry, or the offline switch changed.
    pub fn retry(layer: *Layer) !void {
        layer.misses.clearRetainingCapacity();
        layer.wipes +%= 1;
        try layer.announce();
    }

    /// Tells the view what the refusals of the pictures now on show add up to.
    /// Ground that is off screen, or that was refused long ago, says nothing.
    fn note(layer: *Layer, trouble: Trouble) void {
        const was = layer.trouble.getUntracked() catch return;
        if (was != trouble) layer.trouble.set(trouble) catch {};
    }

    fn announce(layer: *Layer) !void {
        layer.announced += 1;
        layer.arrived.notify() catch |err| switch (err) {
            error.Disposed => {},
            else => return err,
        };
    }

    /// Stores a finished picture as a texture. Takes it either way.
    fn keep(layer: *Layer, key: Key, drawn: *Drawn) !void {
        const need = @as(usize, drawn.side) * drawn.side * 4;
        layer.trim(budget -| need);
        const free = for (&layer.slots) |*slot| {
            if (slot.* == null) break slot;
        } else null;
        if (free == null or layer.held + need > budget) return drawn.deinit();
        const bytes = c.g_bytes_new_take(drawn.pixels, need) orelse return drawn.deinit();
        defer c.g_bytes_unref(bytes);
        // The same texture object from now on, so the GPU is sent these pixels once.
        const format: c.GdkMemoryFormat = if (drawn.instead == .bundled) c.GDK_MEMORY_B8G8R8A8_PREMULTIPLIED else c.GDK_MEMORY_B8G8R8X8;
        const texture = c.gdk_memory_texture_new(@intCast(drawn.side), @intCast(drawn.side), format, bytes, drawn.side * 4) orelse {
            drawn.names.deinit();
            return;
        };
        free.?.* = .{ .key = key, .texture = @ptrCast(texture), .bytes = need, .names = drawn.names, .used = layer.frame, .instead = drawn.instead };
        layer.held += need;
        layer.rendered += 1;
        layer.generation += 1;
    }

    /// Lets go of pictures until at most `most` bytes are held, those unused
    /// longest first. Pictures in this frame stay, and so does the whole planet.
    fn trim(layer: *Layer, most: usize) void {
        while (layer.held > most) {
            var victim: ?*?Tile = null;
            var age: u32 = 0;
            for (&layer.slots) |*slot| if (slot.*) |*tile| {
                if (tile.used == layer.frame) continue;
                if (tile.key.rank == base_rank and tile.key.look == layer.look and tile.key.device == layer.device) continue;
                const idle = layer.frame -% tile.used;
                if (victim == null or idle > age) {
                    victim = slot;
                    age = idle;
                }
            };
            layer.release(victim orelse return);
        }
    }

    fn release(layer: *Layer, slot: *?Tile) void {
        layer.held -= slot.*.?.bytes;
        c.g_object_unref(slot.*.?.texture);
        // Names placed from this picture point into it.
        layer.names.forget();
        slot.*.?.names.deinit();
        slot.* = null;
        layer.generation += 1;
    }

    /// Where the world's names on show sit, in window units, within `within`.
    pub fn nameBoxes(layer: *const Layer, cam: Camera, size: geo.Size, sharp: f64, within: geo.Rect, out: []geo.Rect) []const geo.Rect {
        return out[0..layer.names.boxes(.of(layer.world, cam, size, sharp), within, out)];
    }

    /// The named place under a point of the window, if a name of the world's is drawn there.
    pub fn nameAt(layer: *const Layer, cam: Camera, size: geo.Size, sharp: f64, point: geo.Point) ?Named {
        return layer.names.under(.of(layer.world, cam, size, sharp), point);
    }

    /// The look the last frame was drawn in: names and pins over it should match.
    pub fn shownLook(layer: *const Layer) Look {
        return lookOf(layer.look);
    }

    /// Every picture on show is in place, in the current look.
    pub fn whole(layer: *Layer, cam: Camera, size: geo.Size, sharp: f64) bool {
        const sight: Sight = .of(layer.world, cam, size, sharp);
        const range = sight.range(sight.rank());
        var y = range.y0;
        while (y <= range.y1) : (y += 1) {
            var x = range.x0;
            while (x <= range.x1) : (x += 1) {
                if (layer.find(.{ .rank = range.rank, .x = range.column(x), .y = @intCast(y), .look = layer.look, .device = layer.device }) == null) return false;
            }
        }
        return true;
    }

    // ---- names ----

    /// Lays the names over the ground. Call after `paint`, in the same device-pixel space.
    /// `own_places` is ground (in world units) where the app shows places of its
    /// own, so the world's are left out there.
    /// Returns true when there are names still to draw: ask for another frame.
    /// `claims` is room the app's own pins have taken; no name is put over them.
    pub fn paintNames(layer: *Layer, snapshot: *c.GtkSnapshot, cam: Camera, size: geo.Size, sharp: f64, look: Look, moving: bool, own_places: ?geo.Rect, claims: []const Claim) bool {
        const sight: Sight = .of(layer.world, cam, size, sharp);
        const now = c.g_get_monotonic_time();
        // The same ground as fractions of the planet, which is how names are kept.
        var skip: ?[4]f64 = null;
        if (own_places) |r| {
            const a = layer.world.unit(.{ .x = r.x0, .y = r.y0 });
            const b = layer.world.unit(.{ .x = r.x1, .y = r.y1 });
            skip = .{ a.x, a.y, b.x, b.y };
        }
        if ((skip == null) != (layer.names.skip == null)) layer.names.forget();
        layer.names.skip = skip;
        layer.names.claim(claims);
        if (layer.names.stale(layer.generation, sight, lookCode(look), now, moving)) layer.place(sight, look, now);
        layer.names.draw(snapshot, sight);
        return layer.names.unfinished;
    }

    /// Chooses which names to show: the most important first, none overlapping,
    /// none said twice close together.
    fn place(layer: *Layer, sight: Sight, look: Look, now: i64) void {
        const names = &layer.names;
        names.begin(layer.generation, sight, lookCode(look), now);
        const rank = sight.rank();
        const range = sight.range(rank).grown(1);
        // Names come from the pictures on show; where one is missing, from the coarser one under it.
        var from: [160]*Tile = undefined;
        var from_len: usize = 0;
        var y = range.y0;
        while (y <= range.y1) : (y += 1) {
            var x = range.x0;
            while (x <= range.x1) : (x += 1) {
                var key: Key = .{ .rank = rank, .x = range.column(x), .y = @intCast(y), .look = layer.look, .device = layer.device };
                var under: ?*Tile = layer.findGround(key);
                while (under == null) {
                    key = key.parent() orelse break;
                    under = layer.findGround(key);
                }
                const tile = under orelse continue;
                if (std.mem.findScalar(*Tile, from[0..from_len], tile) != null or from_len == from.len) continue;
                from[from_len] = tile;
                from_len += 1;
            }
        }
        for (from[0..from_len]) |tile| {
            const natural = @exp2(sight.zoom() - @as(f64, @floatFromInt(tile.key.rank - 1)));
            for (tile.names.items) |*label| names.offer(label, sight, natural);
        }
        names.settle(sight, look);
    }
};

/// The names on show over one view, as ready-made textures.
const Names = struct {
    gpa: std.mem.Allocator,
    /// What was offered this round, then what was chosen.
    offered: std.ArrayList(Offer) = .empty,
    placed: std.ArrayList(Placed) = .empty,
    sprites: std.AutoHashMapUnmanaged(SpriteKey, Sprite) = .empty,
    sizes: std.AutoHashMapUnmanaged(SpriteKey, ?Sprite) = .empty,
    sprite_bytes: usize = 0,
    round: u32 = 0,
    /// For measuring and drawing text.
    scratch: ?*c.cairo_surface_t = null,
    layout: ?*c.PangoLayout = null,
    fonts: [font_count]?*c.PangoFontDescription = @splat(null),

    /// The last placing ran out of its time for drawing new names; the rest come next frame.
    unfinished: bool = false,
    fresh: u32 = 0,
    /// Ground where places are someone else's to show.
    skip: ?[4]f64 = null,
    /// Room the app's pins hold, and a number that changes when they do.
    claims: std.ArrayList(Claim) = .empty,
    claims_mark: u64 = 0,
    claims_new: bool = false,

    // What the placing on show was worked out for.
    generation: u64 = std.math.maxInt(u64),
    look: u8 = 0,
    span: f64 = 0,
    u0: f64 = 0,
    v0: f64 = 0,
    when: i64 = 0,
    made: u64 = 0,

    /// Most pixel memory the name textures may hold.
    pub const budget = 16 << 20;
    /// Names drawn for the first time in one frame, at most: each costs a
    /// fraction of a millisecond, and a frame has sixteen in all.
    const fresh_per_frame = 10;
    const font_count = @typeInfo(Face).@"enum".field_names.len;
    const max_pois = 25;

    const Offer = struct { label: *carto.Label, x: f32, y: f32, natural: f32 };
    const Placed = struct {
        /// Where it sits, as fractions of the planet, and the picture to put there.
        u: f64,
        v: f64,
        texture: *c.GdkTexture,
        w: f32,
        h: f32,
        /// How far the picture's centre is from the spot, in device pixels.
        dy: f32,
        angle: f32,
        id: u64,
        /// What it names, and where that is: a click on the name is a click on the place.
        kind: carto.LabelKind = .poi,
        group: carto.PoiGroup = .none,
        at_u: f64 = 0,
        at_v: f64 = 0,
        name: [72]u8 = undefined,
        name_len: u8 = 0,
    };
    const SpriteKey = struct { id: u64, look: u8, sharp: u16 };
    const Sprite = struct { texture: *c.GdkTexture, w: f32, h: f32, dy: f32, bytes: usize, used: u32 };
    const Face = enum { country, city, city_small, town, small, water, park, station, poi, highway, road, shield };

    fn init(gpa: std.mem.Allocator) Names {
        return .{ .gpa = gpa };
    }

    fn deinit(names: *Names) void {
        var it = names.sprites.valueIterator();
        while (it.next()) |held| c.g_object_unref(held.texture);
        names.sprites.deinit(names.gpa);
        names.sizes.deinit(names.gpa);
        names.offered.deinit(names.gpa);
        names.placed.deinit(names.gpa);
        names.claims.deinit(names.gpa);
        if (names.layout) |layout| c.g_object_unref(layout);
        if (names.scratch) |surface| c.cairo_surface_destroy(surface);
        for (names.fonts) |maybe| if (maybe) |f| c.pango_font_description_free(f);
    }

    /// Takes the room pins hold this frame. A different set means placing again.
    fn claim(names: *Names, claims: []const Claim) void {
        var hash = std.hash.Wyhash.init(claims.len);
        hash.update(std.mem.sliceAsBytes(claims));
        const mark = hash.final();
        if (mark == names.claims_mark) return;
        names.claims.clearRetainingCapacity();
        names.claims.appendSlice(names.gpa, claims) catch {};
        names.claims_mark = mark;
        // Like a slide: placed again soon, but not on every frame of a drag.
        names.claims_new = true;
    }

    /// Where the names on show sit, in window units, as squares along each one
    /// (a slanted street name is not its whole bounding box). Only those touching
    /// `within`. Returns how many squares were written.
    fn boxes(names: *const Names, sight: Sight, within: geo.Rect, out: []geo.Rect) usize {
        var n: usize = 0;
        const sharp: f32 = @floatCast(sight.sharp);
        for (names.placed.items) |p| {
            const cx: f32 = @floatCast((p.u - sight.u0) * sight.span);
            const cy: f32 = @floatCast((p.v - sight.v0) * sight.span);
            const w = p.w / sharp;
            const h = p.h / sharp;
            if (p.angle == 0) {
                const box: geo.Rect = .{ .x0 = cx - w / 2, .y0 = cy + p.dy / sharp - h / 2, .x1 = cx + w / 2, .y1 = cy + p.dy / sharp + h / 2 };
                if (!box.overlaps(within)) continue;
                if (n == out.len) return n;
                out[n] = box;
                n += 1;
                continue;
            }
            const steps: usize = @intFromFloat(@max(2, @ceil(w / h)));
            for (0..steps) |i| {
                const along = (@as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps - 1)) - 0.5) * (w - h);
                const x = cx + @cos(p.angle) * along;
                const y = cy + @sin(p.angle) * along;
                const box: geo.Rect = .{ .x0 = x - h / 2, .y0 = y - h / 2, .x1 = x + h / 2, .y1 = y + h / 2 };
                if (!box.overlaps(within)) continue;
                if (n == out.len) return n;
                out[n] = box;
                n += 1;
            }
        }
        return n;
    }

    /// A picture is going away: nothing placed may point into it any more.
    /// The named place whose name (or the spot it names) is under a point of
    /// the window. Roads, seas and continents are not places to open a card for.
    fn under(names: *const Names, sight: Sight, point: geo.Point) ?Named {
        const sharp: f32 = @floatCast(sight.sharp);
        var i: usize = names.placed.items.len;
        while (i != 0) {
            i -= 1;
            const p = &names.placed.items[i];
            if (p.name_len == 0) continue;
            switch (p.kind) {
                .continent, .ocean, .shield, .highway, .road, .street => continue,
                else => {},
            }
            const cx: f32 = @floatCast((p.u - sight.u0) * sight.span);
            const cy: f32 = @floatCast((p.v - sight.v0) * sight.span);
            const w = p.w / sharp;
            const h = p.h / sharp;
            const box: geo.Rect = .{ .x0 = cx - w / 2 - 3, .y0 = cy + p.dy / sharp - h / 2 - 3, .x1 = cx + w / 2 + 3, .y1 = cy + p.dy / sharp + h / 2 + 3 };
            if (!box.contains(point) and std.math.hypot(cx - point.x, cy - point.y) > 9) continue;
            return .{ .kind = p.kind, .group = p.group, .u = p.at_u, .v = p.at_v, .name = p.name, .name_len = p.name_len };
        }
        return null;
    }

    fn forget(names: *Names) void {
        names.offered.clearRetainingCapacity();
        names.generation = std.math.maxInt(u64);
    }

    /// Whether the names need placing again: new ground, a new look, a zoom, or
    /// a slide far enough that new names have come into the window. While the
    /// map is moving this is checked a few times a second, not every frame;
    /// between times the names ride along with the ground.
    fn stale(names: *Names, generation: u64, sight: Sight, look: u8, now: i64, moving: bool) bool {
        if (names.generation == std.math.maxInt(u64) or names.unfinished) return true;
        const changed = names.generation != generation or names.look != look or names.claims_new;
        const zoomed = @abs(@log2(sight.span / names.span)) > 0.04;
        const slid = @max(@abs(sight.u0 - names.u0), @abs(sight.v0 - names.v0)) * sight.span > 96;
        if (!changed and !zoomed and !slid) return false;
        return !moving or now - names.when > 90 * std.time.us_per_ms;
    }

    fn begin(names: *Names, generation: u64, sight: Sight, look: u8, now: i64) void {
        names.offered.clearRetainingCapacity();
        names.placed.clearRetainingCapacity();
        names.generation = generation;
        names.look = look;
        names.span = sight.span;
        names.u0 = sight.u0;
        names.v0 = sight.v0;
        names.when = now;
        names.round +%= 1;
        names.claims_new = false;
        names.unfinished = false;
        names.fresh = 0;
    }

    fn offer(names: *Names, label: *carto.Label, sight: Sight, natural: f64) void {
        if (names.skip) |r| {
            // A name's middle may sit outside and its letters reach in: keep a margin clear.
            const m = 80 / sight.span;
            if (label.x >= r[0] - m and label.x <= r[2] + m and label.y >= r[1] - m and label.y <= r[3] + m) return;
        }
        // The copy of the planet nearest the window's middle.
        var u = label.x;
        const mid = sight.u0 + sight.w / 2 / sight.span;
        u += @round(mid - u);
        const x = (u - sight.u0) * sight.span;
        const y = (label.y - sight.v0) * sight.span;
        if (x < -200 or y < -100 or x > sight.w + 200 or y > sight.h + 100) return;
        names.offered.append(names.gpa, .{ .label = label, .x = @floatCast(x), .y = @floatCast(y), .natural = @floatCast(natural) }) catch {};
    }

    fn settle(names: *Names, sight: Sight, look: Look) void {
        std.mem.sort(Offer, names.offered.items, {}, struct {
            fn before(_: void, a: Offer, b: Offer) bool {
                const ka = a.label.kind.order();
                const kb = b.label.kind.order();
                if (ka != kb) return ka < kb;
                if (a.label.rank != b.label.rank) return a.label.rank < b.label.rank;
                if (a.label.id != b.label.id) return a.label.id < b.label.id;
                // The same name twice: the one nearer the top-left, always, so it does not hop.
                return if (a.y != b.y) a.y < b.y else a.x < b.x;
            }
        }.before);
        var taken: [512]geo.Rect = undefined;
        var taken_len: usize = 0;
        // Pins first: they were there before any name is chosen.
        for (names.claims.items) |held| {
            if (taken_len == taken.len / 2) break;
            const x: f32 = @floatCast((held.u - sight.u0) * sight.span);
            const y: f32 = @as(f32, @floatCast((held.v - sight.v0) * sight.span)) + held.dy;
            if (x < -held.half or y < -held.half or x > sight.w + held.half or y > sight.h + held.half) continue;
            taken[taken_len] = .{ .x0 = x - held.half, .y0 = y - held.half, .x1 = x + held.half, .y1 = y + held.half };
            taken_len += 1;
        }
        var pois: usize = 0;
        const sharp_code: u16 = @intFromFloat(@round(sight.sharp * 120));
        const code = lookCode(look);
        for (names.offered.items) |o| {
            const label = o.label;
            if (label.kind == .poi and pois >= max_pois) continue;
            if (taken_len == taken.len) break;
            // Every name's box covers its own spot, so a spot already covered can never fit.
            const covered = for (taken[0..taken_len]) |b| {
                if (o.x > b.x0 and o.x < b.x1 and o.y > b.y0 and o.y < b.y1) break true;
            } else false;
            if (covered) continue;
            const pic = names.sizeOf(label, look, code, sight.sharp, sharp_code) orelse continue;
            const w = pic.w / @as(f32, @floatCast(sight.sharp));
            const h = pic.h / @as(f32, @floatCast(sight.sharp));
            const dy = pic.dy / @as(f32, @floatCast(sight.sharp));
            var box: geo.Rect = undefined;
            if (label.kind.along()) {
                // A street's name must fit on the street.
                if (w > label.room * o.natural * 0.9) continue;
                const cos = @abs(@cos(label.angle));
                const sin = @abs(@sin(label.angle));
                const bw = (w * cos + h * sin) / 2;
                const bh = (w * sin + h * cos) / 2;
                box = .{ .x0 = o.x - bw, .y0 = o.y - bh, .x1 = o.x + bw, .y1 = o.y + bh };
            } else box = .{ .x0 = o.x - w / 2, .y0 = o.y + dy - h / 2, .x1 = o.x + w / 2, .y1 = o.y + dy + h / 2 };
            // Half a name at the window's edge is worse than none.
            if (box.x1 < 0 or box.y1 < 0 or box.x0 > sight.w or box.y0 > sight.h) continue;
            const roomy = box.grow(if (label.kind == .poi or label.kind == .station) 6 else 3);
            const clear = for (taken[0..taken_len]) |r| {
                if (r.overlaps(roomy)) break false;
            } else true;
            if (!clear) continue;
            // The same name again only a good way off: a long street is named every so often, not every block.
            const apart: f32 = if (label.kind.along()) 420 else 260;
            const repeated = for (names.placed.items) |p| {
                if (p.id != label.id) continue;
                const px = (p.u - sight.u0) * sight.span;
                const py = (p.v - sight.v0) * sight.span;
                if (std.math.hypot(px - o.x, py - o.y) < apart) break true;
            } else false;
            if (repeated) continue;
            // Only a name that will be shown is worth drawing. One still waiting for its
            // turn keeps its place, so a lesser name does not flash up there meanwhile.
            const art = names.spriteOf(label, look, code, sight.sharp, sharp_code) orelse {
                taken[taken_len] = box;
                taken_len += 1;
                if (label.kind == .poi) pois += 1;
                continue;
            };
            taken[taken_len] = box;
            taken_len += 1;
            if (label.kind == .poi) pois += 1;
            names.placed.append(names.gpa, .{
                .u = sight.u0 + @as(f64, o.x) / sight.span,
                .v = sight.v0 + @as(f64, o.y) / sight.span,
                .texture = art.texture,
                .w = pic.w,
                .h = pic.h,
                .dy = pic.dy,
                .angle = if (label.kind.along()) label.angle else 0,
                .id = label.id,
                .kind = label.kind,
                .group = label.group,
                .at_u = label.x,
                .at_v = label.y,
            }) catch break;
            // The text is copied: the picture it came from can go before the name does.
            const kept = &names.placed.items[names.placed.items.len - 1];
            var keep = @min(label.text.len, kept.name.len);
            while (keep > 0 and keep < label.text.len and label.text[keep] & 0xC0 == 0x80) keep -= 1;
            @memcpy(kept.name[0..keep], label.text[0..keep]);
            kept.name_len = @intCast(keep);
        }
        names.offered.clearRetainingCapacity();
        names.sweep();
    }

    /// Drops name textures not used for a while once they pass the budget.
    fn sweep(names: *Names) void {
        if (names.sprite_bytes <= budget) return;
        var it = names.sprites.iterator();
        while (it.next()) |entry| {
            if (names.round -% entry.value_ptr.used < 2) continue;
            // A texture on show this round is never dropped: `placed` holds it.
            names.sprite_bytes -= entry.value_ptr.bytes;
            c.g_object_unref(entry.value_ptr.texture);
            names.sprites.removeByPtr(entry.key_ptr);
        }
    }

    fn draw(names: *Names, snapshot: *c.GtkSnapshot, sight: Sight) void {
        for (names.placed.items) |p| {
            // Whole device pixels, so the text is copied, never resampled.
            const cx = @round((p.u - sight.u0) * sight.span * sight.sharp);
            const cy = @round((p.v - sight.v0) * sight.span * sight.sharp);
            if (p.angle == 0) {
                const where = Layer.rect(cx - @floor(p.w / 2), cy + p.dy - @floor(p.h / 2), p.w, p.h);
                c.gtk_snapshot_append_texture(snapshot, p.texture, &where);
            } else {
                c.gtk_snapshot_save(snapshot);
                const at: c.graphene_point_t = .{ .x = @floatCast(cx), .y = @floatCast(cy) };
                c.gtk_snapshot_translate(snapshot, &at);
                c.gtk_snapshot_rotate(snapshot, std.math.radiansToDegrees(p.angle));
                const where = Layer.rect(-@floor(p.w / 2), -@floor(p.h / 2), p.w, p.h);
                c.gtk_snapshot_append_texture(snapshot, p.texture, &where);
                c.gtk_snapshot_restore(snapshot);
            }
        }
    }

    fn font(names: *Names, face: Face) *c.PangoFontDescription {
        const i = @backingInt(face);
        if (names.fonts[i]) |f| return f;
        const family = "Adwaita Sans, Inter, Cantarell, Noto Sans, Noto Sans CJK JP, Noto Sans Arabic, sans-serif";
        const spec: struct { [*:0]const u8, f64 } = switch (face) {
            .country => .{ family ++ " Semi-Bold", 13.5 },
            .city => .{ family ++ " Bold", 15 },
            .city_small => .{ family ++ " Semi-Bold", 13 },
            .town => .{ family ++ " Semi-Bold", 12 },
            .small => .{ family ++ " Medium", 11 },
            .water => .{ family ++ " Medium Italic", 11.5 },
            .park => .{ family ++ " Medium", 11 },
            .station => .{ family ++ " Semi-Bold", 11 },
            .poi => .{ family ++ " Medium", 10.5 },
            .highway => .{ family ++ " Semi-Bold", 11 },
            .road => .{ family ++ " Medium", 10.5 },
            .shield => .{ family ++ " Bold", 9.5 },
        };
        const made: *c.PangoFontDescription = c.pango_font_description_from_string(spec[0]).?;
        c.pango_font_description_set_absolute_size(made, spec[1] * c.PANGO_SCALE);
        names.fonts[i] = made;
        return made;
    }

    /// What a name's picture is remembered by. A name's `id` is who it is; the
    /// picture also depends on whether its second line, in its own script, is
    /// drawn, and that comes and goes with the zoom. One id for both would fit
    /// the two-line picture into the one-line box, or the other way round.
    fn pictureId(label: *const carto.Label) u64 {
        return if (label.local.len == 0) label.id else label.id ^ std.hash.Wyhash.hash(0x6c6f63616c, label.local);
    }

    /// How big a name's picture will be, measured once. Null when it cannot be drawn.
    fn sizeOf(names: *Names, label: *const carto.Label, look: Look, code: u8, sharp: f64, sharp_code: u16) ?Sprite {
        const key: SpriteKey = .{ .id = pictureId(label), .look = 0, .sharp = sharp_code };
        if (names.sizes.get(key)) |known| return known;
        if (names.sizes.count() > 32768) names.sizes.clearRetainingCapacity();
        const found = names.make(label, look, code, sharp, sharp_code, true);
        names.sizes.put(names.gpa, key, found) catch {};
        return found;
    }

    /// The texture of one name in this look, drawn now if it is new. Null when
    /// it cannot be drawn: no memory, or no font on this computer has its letters.
    fn spriteOf(names: *Names, label: *const carto.Label, look: Look, code: u8, sharp: f64, sharp_code: u16) ?Sprite {
        const key: SpriteKey = .{ .id = pictureId(label), .look = code, .sharp = sharp_code };
        if (names.sprites.getPtr(key)) |found| {
            found.used = names.round;
            return found.*;
        }
        if (names.fresh >= fresh_per_frame) {
            names.unfinished = true;
            return null;
        }
        names.fresh += 1;
        return names.make(label, look, code, sharp, sharp_code, false);
    }

    fn make(names: *Names, label: *const carto.Label, look: Look, code: u8, sharp: f64, sharp_code: u16, only_size: bool) ?Sprite {
        const key: SpriteKey = .{ .id = pictureId(label), .look = code, .sharp = sharp_code };
        if (names.scratch == null) {
            names.scratch = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 1, 1);
            const cr = c.cairo_create(names.scratch) orelse return null;
            defer c.cairo_destroy(cr);
            names.layout = c.pango_cairo_create_layout(cr);
        }
        const layout = names.layout orelse return null;
        const pal = carto.Palette.of(look);
        const face: Face, const rgb: carto.Rgb = switch (label.kind) {
            .continent, .country => .{ .country, pal.text },
            .state => .{ .small, pal.text_minor },
            .city => .{ if (label.rank < 12) .city else .city_small, pal.text },
            .town => .{ .town, pal.text },
            .village, .suburb => .{ .small, pal.text_minor },
            .ocean, .water => .{ .water, pal.text_water },
            .park, .peak => .{ .park, pal.text_park },
            .airport, .station => .{ .station, pal.text_transit },
            .landmark => .{ .station, poiText(pal, label.group) },
            .poi => .{ .poi, poiText(pal, label.group) },
            .shield => .{ .shield, pal.text_road },
            .highway => .{ .highway, pal.text_road },
            .road, .street => .{ .road, pal.text_road },
        };
        c.pango_layout_set_font_description(layout, names.font(face));
        c.pango_layout_set_alignment(layout, c.PANGO_ALIGN_CENTER);
        c.pango_layout_set_width(layout, if (label.kind.along()) -1 else 150 * c.PANGO_SCALE);
        c.pango_layout_set_wrap(layout, c.PANGO_WRAP_WORD);
        // The name in the user's language, with the local script under it where
        // that differs and this computer can show it.
        var buf: [320]u8 = undefined;
        var text = label.text;
        if (label.kind == .state or label.kind == .country or label.kind == .continent) text = upper(&buf, text);
        var with_local = false;
        if (label.local.len != 0 and text.len + label.local.len + 1 <= buf.len) {
            var both: [320]u8 = undefined;
            const joined = std.fmt.bufPrint(&both, "{s}\n{s}", .{ text, label.local }) catch text;
            c.pango_layout_set_text(layout, joined.ptr, @intCast(joined.len));
            with_local = c.pango_layout_get_unknown_glyphs_count(layout) == 0;
        }
        if (!with_local) {
            c.pango_layout_set_text(layout, text.ptr, @intCast(text.len));
            if (c.pango_layout_get_unknown_glyphs_count(layout) != 0) return null;
        }
        if (label.kind == .country or label.kind == .state or label.kind == .ocean) {
            const attrs = c.pango_attr_list_new();
            defer c.pango_attr_list_unref(attrs);
            c.pango_attr_list_insert(attrs, c.pango_attr_letter_spacing_new(@intFromFloat(1.2 * @as(f64, c.PANGO_SCALE))));
            c.pango_layout_set_attributes(layout, attrs);
        } else c.pango_layout_set_attributes(layout, null);
        var ink: c.PangoRectangle = undefined;
        var logical: c.PangoRectangle = undefined;
        c.pango_layout_get_pixel_extents(layout, &ink, &logical);
        const dotted = label.kind == .poi or label.kind == .station or label.kind == .airport or label.kind == .peak or label.kind == .landmark;
        if (label.kind == .shield) return names.plate(key, layout, pal, look, sharp, logical, only_size);
        const dot: f64 = if (!dotted) 0 else if (label.kind == .poi) 4 else 4.5;
        const pad = 3.0;
        const text_w: f64 = @floatFromInt(logical.width);
        const text_h: f64 = @floatFromInt(logical.height);
        const w = @ceil((text_w + 2 * pad) * sharp);
        const top = if (dotted) dot * 2 + 3 else 0;
        const h = @ceil((text_h + 2 * pad + top) * sharp);
        if (w < 1 or h < 1 or w > 2048 or h > 512) return null;
        if (only_size) return .{ .texture = undefined, .w = @floatCast(w), .h = @floatCast(h), .dy = if (dotted) @floatCast(@round(h / 2 - (dot + 1.5) * sharp)) else 0, .bytes = 0, .used = 0 };
        const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, @intFromFloat(w), @intFromFloat(h)) orelse return null;
        defer c.cairo_surface_destroy(surface);
        if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return null;
        {
            const cr = c.cairo_create(surface) orelse return null;
            defer c.cairo_destroy(cr);
            c.cairo_scale(cr, sharp, sharp);
            c.pango_cairo_update_layout(cr, layout);
            if (dotted) {
                // The spot itself: a small disc in the kind's colour, ringed so it reads on any ground.
                const cx = (text_w + 2 * pad) / 2;
                const cy = dot + 1.5;
                c.cairo_arc(cr, cx, cy, dot + 1.2, 0, 2 * std.math.pi);
                c.cairo_set_source_rgba(cr, pal.halo.r, pal.halo.g, pal.halo.b, 0.95);
                c.cairo_fill(cr);
                c.cairo_arc(cr, cx, cy, dot, 0, 2 * std.math.pi);
                c.cairo_set_source_rgba(cr, rgb.r, rgb.g, rgb.b, 1);
                c.cairo_fill(cr);
            }
            // An outline in the ground's colour, then the letters: readable over anything.
            c.cairo_move_to(cr, pad - @as(f64, @floatFromInt(logical.x)), pad + top - @as(f64, @floatFromInt(logical.y)));
            c.pango_cairo_layout_path(cr, layout);
            c.cairo_set_line_join(cr, c.CAIRO_LINE_JOIN_ROUND);
            c.cairo_set_line_width(cr, 3.2);
            c.cairo_set_source_rgba(cr, pal.halo.r, pal.halo.g, pal.halo.b, if (look.dark) 0.85 else 0.92);
            c.cairo_stroke_preserve(cr);
            c.cairo_set_source_rgba(cr, rgb.r, rgb.g, rgb.b, 1);
            c.cairo_fill(cr);
        }
        c.cairo_surface_flush(surface);
        const stride: usize = @intCast(c.cairo_image_surface_get_stride(surface));
        const size = stride * @as(usize, @intFromFloat(h));
        const bytes = c.g_bytes_new(c.cairo_image_surface_get_data(surface), size) orelse return null;
        defer c.g_bytes_unref(bytes);
        const texture = c.gdk_memory_texture_new(@intFromFloat(w), @intFromFloat(h), c.GDK_MEMORY_B8G8R8A8_PREMULTIPLIED, bytes, stride) orelse return null;
        const made: Sprite = .{
            .texture = @ptrCast(texture),
            .w = @floatCast(w),
            .h = @floatCast(h),
            // A dotted name hangs under its spot; the others sit centred on theirs.
            .dy = if (dotted) @floatCast(@round(h / 2 - (dot + 1.5) * sharp)) else 0,
            .bytes = size,
            .used = names.round,
        };
        names.sprites.put(names.gpa, key, made) catch {
            c.g_object_unref(texture);
            return null;
        };
        names.sprite_bytes += size;
        names.made += 1;
        return made;
    }

    /// A road number: dark figures on a pale rounded plate with a thin rim (pale on dark at night).
    fn plate(names: *Names, key: SpriteKey, layout: *c.PangoLayout, pal: *const carto.Palette, look: Look, sharp: f64, logical: c.PangoRectangle, only_size: bool) ?Sprite {
        const text_w: f64 = @floatFromInt(logical.width);
        const text_h: f64 = @floatFromInt(logical.height);
        const side = 4.5;
        const w = @ceil((@max(text_w, text_h - 2) + 2 * side + 2) * sharp);
        const h = @ceil((text_h + 4) * sharp);
        if (w < 1 or h < 1 or w > 512 or h > 256) return null;
        if (only_size) return .{ .texture = undefined, .w = @floatCast(w), .h = @floatCast(h), .dy = 0, .bytes = 0, .used = 0 };
        const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, @intFromFloat(w), @intFromFloat(h)) orelse return null;
        defer c.cairo_surface_destroy(surface);
        if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return null;
        {
            const cr = c.cairo_create(surface) orelse return null;
            defer c.cairo_destroy(cr);
            c.cairo_scale(cr, sharp, sharp);
            c.pango_cairo_update_layout(cr, layout);
            const bw = w / sharp - 2;
            const bh = h / sharp - 2;
            const r = 3.5;
            c.cairo_new_sub_path(cr);
            c.cairo_arc(cr, 1 + bw - r, 1 + r, r, -std.math.pi / 2.0, 0);
            c.cairo_arc(cr, 1 + bw - r, 1 + bh - r, r, 0, std.math.pi / 2.0);
            c.cairo_arc(cr, 1 + r, 1 + bh - r, r, std.math.pi / 2.0, std.math.pi);
            c.cairo_arc(cr, 1 + r, 1 + r, r, std.math.pi, 1.5 * std.math.pi);
            c.cairo_close_path(cr);
            const face: carto.Rgb = if (look.dark) .{ .r = 0.24, .g = 0.25, .b = 0.29 } else .{ .r = 1, .g = 1, .b = 1 };
            c.cairo_set_source_rgba(cr, face.r, face.g, face.b, 0.96);
            c.cairo_fill_preserve(cr);
            c.cairo_set_source_rgba(cr, pal.text_road.r, pal.text_road.g, pal.text_road.b, 0.55);
            c.cairo_set_line_width(cr, 1);
            c.cairo_stroke(cr);
            c.cairo_move_to(cr, (w / sharp - text_w) / 2 - @as(f64, @floatFromInt(logical.x)), (h / sharp - text_h) / 2 - @as(f64, @floatFromInt(logical.y)));
            c.cairo_set_source_rgba(cr, pal.text_road.r, pal.text_road.g, pal.text_road.b, 1);
            c.pango_cairo_show_layout(cr, layout);
        }
        c.cairo_surface_flush(surface);
        const stride: usize = @intCast(c.cairo_image_surface_get_stride(surface));
        const size = stride * @as(usize, @intFromFloat(h));
        const bytes = c.g_bytes_new(c.cairo_image_surface_get_data(surface), size) orelse return null;
        defer c.g_bytes_unref(bytes);
        const texture = c.gdk_memory_texture_new(@intFromFloat(w), @intFromFloat(h), c.GDK_MEMORY_B8G8R8A8_PREMULTIPLIED, bytes, stride) orelse return null;
        const made: Sprite = .{ .texture = @ptrCast(texture), .w = @floatCast(w), .h = @floatCast(h), .dy = 0, .bytes = size, .used = names.round };
        names.sprites.put(names.gpa, key, made) catch {
            c.g_object_unref(texture);
            return null;
        };
        names.sprite_bytes += size;
        names.made += 1;
        return made;
    }

    fn poiText(pal: *const carto.Palette, group: carto.PoiGroup) carto.Rgb {
        return switch (group) {
            .park => pal.text_park,
            .transit => pal.text_transit,
            else => pal.text_poi,
        };
    }

    /// ASCII letters in capitals; other scripts as they are.
    fn upper(buf: []u8, text: []const u8) []const u8 {
        if (text.len > buf.len) return text;
        for (text, 0..) |ch, i| buf[i] = std.ascii.toUpper(ch);
        return buf[0..text.len];
    }
};

// ---------------------------------------------------------------------------

const t = std.testing;
const Host = @import("../testing.zig").Host;

const portland: geo.World = .init(45.52, -122.675);

test "a picture's key names the vector tile it is cut from" {
    // Step 15 at zoom 14: a quarter of the z14 tile.
    const k: Key = .{ .rank = 15, .x = 29105, .y = 12903, .look = 0, .device = 256 };
    const s = k.source();
    try t.expectEqual(TileCoord{ .z = 14, .x = 14552, .y = 6451 }, s.coord);
    try t.expectEqual(0.5, s.frac);
    try t.expectEqual(0.5, s.fx);
    try t.expectEqual(0.5, s.fy);
    // Close in, many pictures share one z14 tile.
    const deep: Key = .{ .rank = 18, .x = 29105 * 8 + 3, .y = 12903 * 8, .look = 0, .device = 256 };
    const d = deep.source();
    try t.expectEqual(TileCoord{ .z = 14, .x = 14552, .y = 6451 }, d.coord);
    try t.expectEqual(1.0 / 16.0, d.frac);
    // The whole planet: four pictures from the one z0 tile.
    const base: Key = .{ .rank = 1, .x = 1, .y = 0, .look = 0, .device = 256 };
    try t.expectEqual(TileCoord{ .z = 0, .x = 0, .y = 0 }, base.source().coord);
    try t.expectEqual(null, base.parent());
}

test "pictures meet exactly at every pan offset and display sharpness, and wrap at the date line" {
    const size: geo.Size = .{ .w = 1000, .h = 700 };
    for ([_]f64{ 1, 1.25, 1.5, 2 }) |sharp| {
        var i: usize = 0;
        while (i < 40) : (i += 1) {
            const cam: Camera = .{ .x = 1234.567 + @as(f64, @floatFromInt(i)) * 0.37, .y = -300.1 + @as(f64, @floatFromInt(i)) * 0.21, .zoom = portland.zoomOf(13.3 + @as(f64, @floatFromInt(i)) * 0.11) };
            const sight: Sight = .of(portland, cam, size, sharp);
            const rank = sight.rank();
            const range = sight.range(rank);
            // The first line is at or before the window's edge, the last at or past the far one.
            try t.expect(sight.lineX(rank, range.x0) <= 0 and sight.lineX(rank, range.x1 + 1) >= @floor(size.w * sharp));
            try t.expect(sight.lineY(rank, range.y0) <= 0 and sight.lineY(rank, range.y1 + 1) >= @floor(size.h * sharp));
            // A coarser picture's lines are among the finer ones': stand-ins line up.
            try t.expectEqual(sight.lineX(rank - 1, range.x0 >> 1), sight.lineX(rank, (range.x0 >> 1) * 2));
            // Pictures are close to their natural size.
            const side = (sight.lineX(rank, range.x0 + 1) - sight.lineX(rank, range.x0)) / sharp;
            try t.expect(side > edge * 0.7 and side < edge * 1.42);
        }
    }
    // Looking at the date line from Fiji: columns either side of it, wrapped.
    const fiji = portland.fromLatLon(.{ .lat = -17.7, .lon = 179.9 });
    const sight: Sight = .of(portland, .{ .x = fiji.x, .y = fiji.y, .zoom = portland.zoomOf(5) }, size, 1);
    const range = sight.range(sight.rank());
    try t.expectEqual(6, range.rank);
    try t.expect(range.x1 >= 64 and range.x0 < 64);
    try t.expectEqual(0, range.column(64));
    try t.expect(range.has(.{ .rank = 6, .x = 0, .y = @intCast(range.y0), .look = 0, .device = 256 }));
    try t.expect(range.has(.{ .rank = 6, .x = 63, .y = @intCast(range.y0), .look = 0, .device = 256 }));
    try t.expect(!range.has(.{ .rank = 6, .x = 30, .y = @intCast(range.y0), .look = 0, .device = 256 }));
}

test "with nowhere to fetch from, a view says it is offline, asks once, and leaves nothing behind" {
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    hub.open(&host.worker, null, .en, 0);
    const size: geo.Size = .{ .w = 640, .h = 480 };
    const cam: Camera = .{ .x = 0, .y = 0, .zoom = portland.zoomOf(14) };
    {
        const owner = try g.Owner.new(&host.rt);
        var layer: Layer = undefined;
        try layer.init(t.allocator, owner, &hub, portland);
        layer.paint(null, cam, size, 1, .{}, null);
        try t.expect(layer.flying_count > 0);
        try host.settle();
        try t.expectEqual(0, layer.flying_count);
        // Only the planet, which ships with the app, could be drawn: its four pictures.
        try t.expectEqual(4, layer.rendered);
        for (layer.slots) |slot| if (slot) |tile| try t.expectEqual(base_rank, tile.key.rank);
        // The soft cover is asked for first, then the window: a few frames, each
        // woken by the last one's answers, and the view knows.
        for (0..4) |_| {
            layer.paint(null, cam, size, 1, .{}, null);
            try host.settle();
        }
        try t.expectEqual(Trouble.offline, try layer.trouble.get());
        const asked = layer.announced;
        for (0..5) |_| {
            layer.paint(null, cam, size, 1, .{}, null);
            try host.settle();
        }
        try t.expect(layer.announced - asked <= 12);
        try t.expect(!layer.whole(cam, size, 1));
        // A view closed with orders out: the owner calls them back.
        try layer.retry();
        layer.paint(null, .{ .x = 5000, .y = 0, .zoom = cam.zoom }, size, 1, .{}, null);
        try t.expect(layer.flying_count > 0);
        owner.deinit();
        layer.deinit();
    }
    try host.settle();
    try t.expectEqual(0, host.rt.stats.owners);
}

test "an order called back and placed again is tracked once, whatever the first one does later" {
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    // Every order takes a while, so the first ones are still running when they are called back.
    hub.open(&host.worker, null, .en, 60);
    const size: geo.Size = .{ .w = 640, .h = 480 };
    const here: Camera = .{ .x = 0, .y = 0, .zoom = portland.zoomOf(14) };
    const away: Camera = .{ .x = 900_000, .y = 0, .zoom = here.zoom };
    const owner = try g.Owner.new(&host.rt);
    var layer: Layer = undefined;
    try layer.init(t.allocator, owner, &hub, portland);

    // Here, away, and back here before anything has returned.
    layer.paint(null, here, size, 1, .{}, null);
    const first = layer.flying;
    const first_count = layer.flying_count;
    try t.expect(first_count > 1);
    layer.paint(null, away, size, 1, .{}, null);
    const called_back = layer.canceled;
    try t.expect(called_back > 0);
    layer.paint(null, here, size, 1, .{}, null);
    const second = layer.flying;
    const second_count = layer.flying_count;
    const ordered = layer.ordered;

    // One picture ordered both times, under two different numbers.
    const pair = for (first) |a| {
        const old = a orelse continue;
        if (old.key.rank == base_rank) continue;
        const again = for (second) |b| {
            if (b) |new| if (new.key.eql(old.key) and new.serial != old.serial) break new;
        } else continue;
        break .{ old, again };
    } else return error.TestUnexpectedResult;

    // The first order's cancellation arrives while the second is still out.
    try Layer.Landing.land(.{ .layer = &layer, .key = pair[0].key, .serial = pair[0].serial, .wipes = layer.wipes }, error.Canceled);
    try t.expectEqual(second_count, layer.flying_count);
    try t.expectEqual(1, layer.retired);
    const still = for (layer.flying) |slot| {
        if (slot) |f| if (f.serial == pair[1].serial) break true;
    } else false;
    try t.expect(still);
    // Nothing is ordered a third time: the second order still holds its place.
    layer.paint(null, here, size, 1, .{}, null);
    var same: usize = 0;
    for (layer.flying) |slot| if (slot) |f| {
        if (f.key.eql(pair[0].key)) same += 1;
    };
    try t.expectEqual(1, same);
    try t.expectEqual(ordered, layer.ordered);

    // Leaving again calls the second order back like any other.
    layer.paint(null, away, size, 1, .{}, null);
    try t.expect(layer.canceled > called_back);
    for (layer.flying) |slot| if (slot) |f| try t.expect(!f.key.eql(pair[0].key));

    // Everything comes home: each real callback matches its own submission or is retired.
    try host.settle();
    try t.expectEqual(0, layer.flying_count);
    owner.deinit();
    layer.deinit();
    try host.settle();
    try t.expectEqual(0, host.rt.stats.owners);
}

test "a big window with nothing to fetch asks for each picture once and then rests" {
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    hub.open(&host.worker, null, .en, 0);
    // A 4K window: far more pictures than the old table of refusals could hold.
    const size: geo.Size = .{ .w = 3840, .h = 2160 };
    const cam: Camera = .{ .x = 0, .y = 0, .zoom = portland.zoomOf(14) };
    const owner = try g.Owner.new(&host.rt);
    var layer: Layer = undefined;
    try layer.init(t.allocator, owner, &hub, portland);
    for (0..60) |_| {
        layer.paint(null, cam, size, 1, .{}, null);
        try host.settle();
    }
    const asked = layer.ordered;
    const told = layer.announced;
    try t.expect(asked > 48);
    // From here on, however often it is painted, nothing more is ordered or announced.
    for (0..100) |_| {
        layer.paint(null, cam, size, 1, .{}, null);
        try host.settle();
    }
    try t.expectEqual(asked, layer.ordered);
    try t.expectEqual(told, layer.announced);
    try t.expectEqual(0, layer.flying_count);
    try t.expectEqual(Trouble.offline, try layer.trouble.get());
    // Ground somewhere else was never refused: the trouble is about what is on show.
    try layer.retry();
    try t.expectEqual(0, layer.misses.count());
    owner.deinit();
    layer.deinit();
    try host.settle();
    try t.expectEqual(0, host.rt.stats.owners);
}

test "offline over Portland the bundled map fills in, says so, and gives way to the world's own picture" {
    var map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded);
    defer map.deinit();
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    hub.open(&host.worker, null, .en, 0);
    hub.bundled = &map;
    const size: geo.Size = .{ .w = 640, .h = 480 };
    const here: Camera = .{ .x = 0, .y = 0, .zoom = map.world.zoomOf(15) };
    const owner = try g.Owner.new(&host.rt);
    var layer: Layer = undefined;
    try layer.init(t.allocator, owner, &hub, map.world);
    for (0..40) |_| {
        layer.paint(null, here, size, 1, .{ .dark = true }, null);
        try host.settle();
    }
    // Every picture of the window is here, drawn from the bundled map, and the view says which map it is.
    try t.expect(layer.whole(here, size, 1));
    try t.expect(layer.bundled_shown);
    try t.expectEqual(Trouble.offline_own, try layer.trouble.get());
    var stood: usize = 0;
    var night: usize = 0;
    var one: ?Key = null;
    for (&layer.slots) |*slot| if (slot.*) |*tile| {
        // The planet's own four pictures are the real thing.
        if (tile.key.rank == base_rank) continue;
        try t.expectEqual(Instead.bundled, tile.instead);
        try t.expectEqual(0, tile.names.items.len);
        stood += 1;
        one = tile.key;
        // Dark was asked for: the middle of the picture is not daylight land.
        var bytes: c.gsize = 0;
        const downloader = c.gdk_texture_downloader_new(tile.texture);
        defer c.gdk_texture_downloader_free(downloader);
        var stride: c.gsize = 0;
        const data = c.gdk_texture_downloader_download_bytes(downloader, &stride);
        defer c.g_bytes_unref(data);
        const px: [*]const u8 = @ptrCast(c.g_bytes_get_data(data, &bytes));
        var sum: u64 = 0;
        for (px[0..bytes]) |v| sum += v;
        if (sum / bytes < 110) night += 1;
    };
    try t.expect(stood >= 6);
    try t.expectEqual(stood, night);
    // Settled: painting again orders nothing and announces nothing.
    const asked = layer.ordered;
    const told = layer.announced;
    for (0..50) |_| {
        layer.paint(null, here, size, 1, .{ .dark = true }, null);
        try host.settle();
    }
    try t.expectEqual(asked, layer.ordered);
    try t.expectEqual(told, layer.announced);

    // The world's own picture of one square arrives: it takes the stand-in's place.
    const key = one.?;
    const side: usize = key.device;
    const raw = c.g_malloc0(side * side * 4).?;
    layer.flying[0] = .{ .key = key, .token = undefined, .serial = 9999 };
    layer.flying_count += 1;
    try Layer.Landing.land(.{ .layer = &layer, .key = key, .serial = 9999, .wipes = layer.wipes }, Drawn{ .pixels = @ptrCast(raw), .side = @intCast(side), .names = .{ .arena = .init(t.allocator) } });
    try t.expectEqual(Instead.no, layer.find(key).?.instead);
    try t.expect(!layer.missed(key, c.g_get_monotonic_time()));
    var count: usize = 0;
    for (layer.slots) |slot| if (slot) |tile| {
        if (tile.key.eql(key)) count += 1;
    };
    try t.expectEqual(1, count);

    // Far from Portland nothing stands in: the ground is not saved, and the view says that instead.
    const away: Camera = .{ .x = 900_000, .y = 0, .zoom = here.zoom };
    for (0..40) |_| {
        layer.paint(null, away, size, 1, .{ .dark = true }, null);
        try host.settle();
    }
    try t.expect(!layer.bundled_shown);
    try t.expectEqual(Trouble.offline, try layer.trouble.get());
    owner.deinit();
    layer.deinit();
    try host.settle();
    try t.expectEqual(0, host.rt.stats.owners);
}

/// Puts a blank picture in place for every square of the window, as if the workers had drawn them.
fn fillRange(layer: *Layer, range: Sight.Range, look: Look) !void {
    var y = range.y0;
    while (y <= range.y1) : (y += 1) {
        var x = range.x0;
        while (x <= range.x1) : (x += 1) {
            const key: Key = .{ .rank = range.rank, .x = range.column(x), .y = @intCast(y), .look = lookCode(look), .device = edge };
            if (layer.find(key) != null) continue;
            const raw = c.g_malloc0(edge * edge * 4).?;
            var drawn: Drawn = .{ .pixels = @ptrCast(raw), .side = edge, .names = .{ .arena = .init(t.allocator) } };
            try layer.keep(key, &drawn);
        }
    }
}

fn fillWindow(layer: *Layer, cam: Camera, size: geo.Size, look: Look) !void {
    const sight: Sight = .of(layer.world, cam, size, 1);
    const range = sight.range(sight.rank());
    try fillRange(layer, range, look);
    try fillRange(layer, Layer.whole_planet, look);
    if (layer.takeover(range, edge, 0).cover) |cover| try fillRange(layer, cover, look);
}

fn callBackAll(layer: *Layer) void {
    for (&layer.flying) |*slot| if (slot.*) |flight| {
        flight.token.cancel();
        slot.* = null;
        layer.flying_count -= 1;
    };
}

test "a window is ready for a new look only when every picture of it is in, and is never drawn in two" {
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    // Orders take a while, so they are still out while the test looks.
    hub.open(&host.worker, null, .en, 80);
    const size: geo.Size = .{ .w = 640, .h = 480 };
    const cam: Camera = .{ .x = 0, .y = 0, .zoom = portland.zoomOf(14) };
    const day: Look = .{};
    const night: Look = .{ .dark = true };
    const owner = try g.Owner.new(&host.rt);
    var layer: Layer = undefined;
    try layer.init(t.allocator, owner, &hub, portland);
    try fillWindow(&layer, cam, size, day);
    layer.paint(null, cam, size, 1, day, null);
    try t.expect(layer.whole(cam, size, 1));
    try t.expectEqual(day, layer.shownLook());
    try t.expect(layer.ready(day, c.g_get_monotonic_time()));

    // Night is chosen. Its pictures are ordered, and the window stays whole, in day, meanwhile.
    layer.paintAs(null, cam, size, 1, day, night, null);
    try t.expect(layer.flying_count > 0);
    for (layer.flying) |slot| if (slot) |flight| try t.expectEqual(lookCode(night), flight.key.look);
    try t.expectEqual(day, layer.shownLook());
    try t.expect(layer.whole(cam, size, 1));
    try t.expect(!layer.ready(night, c.g_get_monotonic_time()));
    // Some of night arrives: not ready. A frame drawn now is still day, still whole.
    const sight: Sight = .of(portland, cam, size, 1);
    const range = sight.range(sight.rank());
    try fillRange(&layer, Layer.whole_planet, night);
    try fillRange(&layer, .{ .rank = range.rank, .x0 = range.x0, .y0 = range.y0, .x1 = range.x0, .y1 = range.y0 }, night);
    layer.paintAs(null, cam, size, 1, day, night, null);
    try t.expectEqual(day, layer.shownLook());
    try t.expect(layer.whole(cam, size, 1));
    try t.expect(!layer.ready(night, c.g_get_monotonic_time()));
    // A lull with part of night here and no order in the air is not night arriving.
    callBackAll(&layer);
    try t.expectEqual(0, layer.flying_count);
    try t.expect(!layer.ready(night, c.g_get_monotonic_time()));
    // All of night is in: ready, and the frame drawn in it is whole.
    try fillWindow(&layer, cam, size, night);
    try t.expect(layer.ready(night, c.g_get_monotonic_time()));
    layer.paint(null, cam, size, 1, night, null);
    try t.expectEqual(night, layer.shownLook());
    try t.expect(layer.whole(cam, size, 1));

    // Back to day while nothing of it can be had (its pictures were let go and
    // there is nowhere to fetch from): the window does not wait for what will not come.
    for (&layer.slots) |*slot| if (slot.*) |*tile| {
        if (tile.key.look == lookCode(day) and tile.key.rank != base_rank) layer.release(slot);
    };
    try host.settle();
    for (0..6) |_| {
        layer.paintAs(null, cam, size, 1, night, day, null);
        try host.settle();
    }
    try t.expect(layer.ready(day, c.g_get_monotonic_time()));
    owner.deinit();
    layer.deinit();
    try host.settle();
    try t.expectEqual(0, host.rt.stats.owners);
}

test "a window too big to hold two looks changes to a coarse whole cover of the new one" {
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    hub.open(&host.worker, null, .en, 80);
    const size: geo.Size = .{ .w = 3840, .h = 2160 };
    const cam: Camera = .{ .x = 0, .y = 0, .zoom = portland.zoomOf(14) };
    const day: Look = .{};
    const night: Look = .{ .dark = true };
    const owner = try g.Owner.new(&host.rt);
    var layer: Layer = undefined;
    try layer.init(t.allocator, owner, &hub, portland);
    layer.paint(null, cam, size, 1, day, null);
    const range = layer.window.?;
    try t.expectEqual(edge, layer.device);
    try t.expect(range.count() * Layer.tileBytes(edge) * 2 > Layer.budget);
    try fillRange(&layer, range, day);
    try fillRange(&layer, Layer.whole_planet, day);
    callBackAll(&layer);
    layer.paint(null, cam, size, 1, day, null);
    callBackAll(&layer);
    try t.expect(layer.has(range, lookCode(day), edge));

    // Night is chosen: only the planet and the cover are asked for, and day stays put.
    layer.paintAs(null, cam, size, 1, day, night, null);
    try t.expect(layer.flying_count > 0);
    for (layer.flying) |slot| if (slot) |flight| {
        try t.expectEqual(lookCode(night), flight.key.look);
        try t.expect(flight.key.rank == base_rank or flight.key.rank == range.rank - 2);
    };
    try t.expect(layer.has(range, lookCode(day), edge));
    try t.expect(!layer.ready(night, c.g_get_monotonic_time()));
    try t.expect(!layer.takeover(range, edge, c.g_get_monotonic_time()).full);
    const cover = layer.takeover(range, edge, c.g_get_monotonic_time()).cover.?;
    try t.expectEqual(range.rank - 2, cover.rank);
    try t.expect(cover.count() * 8 <= range.count());
    try fillRange(&layer, Layer.whole_planet, night);
    try t.expect(!layer.ready(night, c.g_get_monotonic_time()));
    try fillRange(&layer, cover, night);
    try t.expect(layer.ready(night, c.g_get_monotonic_time()));
    // Within the budget throughout.
    layer.paintAs(null, cam, size, 1, day, night, null);
    try t.expect(layer.held <= Layer.budget);
    try t.expect(layer.has(range, lookCode(day), edge));
    callBackAll(&layer);
    owner.deinit();
    layer.deinit();
    try host.settle();
    try t.expectEqual(0, host.rt.stats.owners);
}

test "offline over Portland a change of look redraws the bundled map, whole, with no word to the network" {
    var map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded);
    defer map.deinit();
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    hub.open(&host.worker, null, .en, 0);
    hub.bundled = &map;
    const size: geo.Size = .{ .w = 640, .h = 480 };
    const here: Camera = .{ .x = 0, .y = 0, .zoom = map.world.zoomOf(15) };
    const owner = try g.Owner.new(&host.rt);
    var layer: Layer = undefined;
    try layer.init(t.allocator, owner, &hub, map.world);
    var shown: Look = .{ .dark = true };
    for (0..40) |_| {
        layer.paint(null, here, size, 1, shown, null);
        try host.settle();
    }
    try t.expect(layer.whole(here, size, 1));
    try t.expectEqual(Trouble.offline_own, try layer.trouble.get());
    const range = layer.window.?;
    const corner: Key = .{ .rank = range.rank, .x = range.column(range.x0), .y = @intCast(range.y0), .look = 0, .device = edge };
    // The refusals stand untouched through both changes: the network's wait is its own affair.
    const again = layer.misses.get(Layer.groundOf(corner)).?.again;
    // To day and back to night. Every frame on the way is whole, in one look, and says the same thing.
    for (0..2) |_| {
        var chosen = shown;
        chosen.dark = !shown.dark;
        for (0..40) |_| {
            layer.paintAs(null, here, size, 1, shown, chosen, null);
            try t.expect(layer.whole(here, size, 1));
            try t.expect(layer.bundled_shown);
            try t.expectEqual(Trouble.offline_own, try layer.trouble.get());
            try host.settle();
            if (layer.ready(chosen, c.g_get_monotonic_time())) shown = chosen;
        }
        try t.expectEqual(chosen, shown);
        try t.expectEqual(chosen, layer.shownLook());
        try t.expectEqual(again, layer.misses.get(Layer.groundOf(corner)).?.again);
    }
    // And then rest.
    const asked = layer.ordered;
    for (0..20) |_| {
        layer.paint(null, here, size, 1, shown, null);
        try host.settle();
    }
    try t.expectEqual(asked, layer.ordered);
    owner.deinit();
    layer.deinit();
    try host.settle();
    try t.expectEqual(0, host.rt.stats.owners);
}

test "offline at the edge of the bundled map a change of look is still from sharp to sharp, and the notice does not waver" {
    var map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded);
    defer map.deinit();
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    hub.open(&host.worker, null, .en, 0);
    hub.bundled = &map;
    const size: geo.Size = .{ .w = 1280, .h = 720 };
    // The window's left side is past the bundled map: those squares can never be had offline.
    const here: Camera = .{ .x = map.bounds.x0 + 450, .y = 0, .zoom = map.world.zoomOf(15) };
    const owner = try g.Owner.new(&host.rt);
    var layer: Layer = undefined;
    try layer.init(t.allocator, owner, &hub, map.world);
    var shown: Look = .{ .dark = true };
    for (0..60) |_| {
        layer.paint(null, here, size, 1, shown, null);
        try host.settle();
    }
    const range = layer.window.?;
    try t.expect(!layer.has(range, lookCode(shown), edge));
    try t.expect(layer.bundled_shown);
    const said = try layer.trouble.get();
    var chosen = shown;
    chosen.dark = false;
    var here_before: usize = 0;
    for (layer.slots) |slot| if (slot) |tile| {
        if (tile.key.rank == range.rank and tile.key.look == lookCode(shown)) here_before += 1;
    };
    try t.expect(here_before > 0);
    for (0..60) |_| {
        layer.paintAs(null, here, size, 1, shown, chosen, null);
        try t.expectEqual(said, try layer.trouble.get());
        try host.settle();
        if (shown.dark and layer.ready(chosen, c.g_get_monotonic_time())) {
            // At the moment it is ready, the new look has every picture the old one had.
            var here_now: usize = 0;
            for (layer.slots) |slot| if (slot) |tile| {
                if (tile.key.rank == range.rank and tile.key.look == lookCode(chosen)) here_now += 1;
            };
            try t.expectEqual(here_before, here_now);
            shown = chosen;
        }
    }
    try t.expectEqual(chosen, shown);
    owner.deinit();
    layer.deinit();
    try host.settle();
    try t.expectEqual(0, host.rt.stats.owners);
}

test "new ground asks first for a coarse picture of all of it" {
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    hub.open(&host.worker, null, .en, 50);
    const size: geo.Size = .{ .w = 1600, .h = 1000 };
    const cam: Camera = .{ .x = 0, .y = 0, .zoom = portland.zoomOf(11) };
    const owner = try g.Owner.new(&host.rt);
    var layer: Layer = undefined;
    try layer.init(t.allocator, owner, &hub, portland);
    layer.paint(null, cam, size, 1, .{}, null);
    // Rank 12 is the window's; the cover is rank 9, and it is in the first handful ordered.
    var cover: usize = 0;
    for (layer.flying) |slot| if (slot) |f| {
        if (f.key.rank == 9) cover += 1;
    };
    try t.expect(cover >= 1);
    owner.deinit();
    layer.deinit();
    try host.settle();
    try t.expectEqual(0, host.rt.stats.owners);
}
