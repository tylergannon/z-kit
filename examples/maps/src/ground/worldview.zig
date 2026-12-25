//! Owns how a picture of the world's ground is made: the shared tile source, the
//! view's geometry, and the drawing done on worker threads.
//!
//! `layer.zig` keeps the pictures of one map view as GPU textures; `names.zig`
//! places the names over them. The rest of this says how the three work together.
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

    pub fn ground(a: Key, b: Key) bool {
        return a.rank == b.rank and a.x == b.x and a.y == b.y;
    }

    pub fn eql(a: Key, b: Key) bool {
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

    pub fn parent(key: Key) ?Key {
        if (key.rank <= base_rank) return null;
        return .{ .rank = key.rank - 1, .x = key.x >> 1, .y = key.y >> 1, .look = key.look, .device = key.device };
    }
};

pub fn lookCode(look: Look) u8 {
    return @as(u8, @backingInt(look.style)) * 2 + @intFromBool(look.dark);
}

pub fn lookOf(code: u8) Look {
    return .{ .style = @fromBackingInt(@intCast(code / 2)), .dark = code % 2 == 1 };
}

/// The whole planet in four pictures. Kept for good as the stand-in of last resort.
pub const base_rank = 1;
pub const max_rank = 20;
/// Up to this step (country scale), a flight orders the ground it passes over.
pub const passing_rank = 7;

pub const Order = struct {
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
pub const Instead = enum {
    no,
    /// The bundled Portland map: see-through outside the ground it covers.
    bundled,
    /// The planet's tile, far coarser than the picture asks for.
    planet,
};

/// Runs on a worker thread. Touches only its order, the hub's shared tiles and memory it allocated.
pub fn work(control: g.Control, order: *const Order) anyerror!Drawn {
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
pub fn shipped(hub: *const Hub, key: Key) bool {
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

pub fn rect(x: f64, y: f64, w: f64, h: f64) c.graphene_rect_t {
    return .{ .origin = .{ .x = @floatCast(x), .y = @floatCast(y) }, .size = .{ .width = @floatCast(w), .height = @floatCast(h) } };
}

/// A view's window onto the world: the camera, in the numbers pictures are laid out with.
pub const Sight = struct {
    /// The planet's width in window pixels at this zoom.
    span: f64,
    /// The window's top-left corner, as fractions of the planet.
    u0: f64,
    v0: f64,
    w: f64,
    h: f64,
    /// Device pixels per window unit.
    sharp: f64,

    pub fn of(world: geo.World, cam: Camera, size: geo.Size, sharp: f64) Sight {
        const span = @as(f64, cam.zoom) * world.width();
        const centre = world.unit(.{ .x = cam.x, .y = cam.y });
        return .{ .span = span, .u0 = centre.x - size.w / 2 / span, .v0 = centre.y - size.h / 2 / span, .w = size.w, .h = size.h, .sharp = sharp };
    }

    /// The map zoom as web maps count it.
    pub fn zoom(s: Sight) f64 {
        return @log2(s.span / 512.0);
    }

    /// The step whose pictures are nearest their natural size at this zoom.
    pub fn rank(s: Sight) u8 {
        return @intFromFloat(std.math.clamp(@floor(s.zoom() + 0.5) + 1, base_rank, max_rank));
    }

    /// Where line `i` of the picture grid at `r` falls, in whole device pixels.
    /// Neighbours share the rounded line, so they meet exactly: no gap, no overlap.
    pub fn lineX(s: Sight, r: u8, i: i64) f64 {
        const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(r));
        return @round((@as(f64, @floatFromInt(i)) / n - s.u0) * s.span * s.sharp);
    }

    pub fn lineY(s: Sight, r: u8, i: i64) f64 {
        const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(r));
        return @round((@as(f64, @floatFromInt(i)) / n - s.v0) * s.span * s.sharp);
    }

    pub const Range = struct {
        rank: u8,
        x0: i64,
        y0: i64,
        x1: i64,
        y1: i64,

        pub fn count(r: Range) usize {
            if (r.x1 < r.x0 or r.y1 < r.y0) return 0;
            return @intCast((r.x1 - r.x0 + 1) * (r.y1 - r.y0 + 1));
        }

        /// The column, wrapped round the planet.
        pub fn column(r: Range, x: i64) u32 {
            return @intCast(@mod(x, @as(i64, 1) << @intCast(r.rank)));
        }

        pub fn has(r: Range, key: Key) bool {
            if (key.rank != r.rank or key.y < r.y0 or key.y > r.y1) return false;
            const n = @as(i64, 1) << @intCast(r.rank);
            if (r.x1 - r.x0 + 1 >= n) return true;
            const first = @mod(r.x0, n);
            const last = @mod(r.x1, n);
            return if (first <= last) key.x >= first and key.x <= last else key.x >= first or key.x <= last;
        }

        pub fn grown(r: Range, by: i64) Range {
            const n = @as(i64, 1) << @intCast(r.rank);
            return .{ .rank = r.rank, .x0 = r.x0 - by, .y0 = @max(0, r.y0 - by), .x1 = r.x1 + by, .y1 = @min(n - 1, r.y1 + by) };
        }
    };

    /// The pictures at step `r` that the window touches. Columns run on past the
    /// date line; rows stop at the poles.
    pub fn range(s: Sight, r: u8) Range {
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

// ---------------------------------------------------------------------------

const t = std.testing;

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
