//! Keeps the drawn base map (land, parks, water, buildings, streets) as square
//! image tiles, so sliding the map repaints only pins and labels.
//!
//! Tiles are drawn on worker threads, never on the UI thread. A worker gets the
//! map (which never changes) and a camera, draws shapes only (no text, so no
//! Pango) into memory it allocated, and hands that memory back. The UI thread
//! wraps it in a Cairo surface and keeps it in a bounded most-recently-used set.
//!
//! Until a tile arrives the same ground is shown from what is on hand: tiles of
//! the zoom last shown in full, stretched, over a small picture of the whole map.
//! So zooming and fast panning show a softer map for a moment, never a stall.
//!
//! A tile belongs to one zoom. Nothing is requested while the zoom is still
//! animating; the stretched tiles carry the animation.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const geo = @import("geo.zig");
const mapdata = @import("mapdata.zig");
const render = @import("render.zig");

/// Tile edge in window units.
pub const edge = 256;

const Key = struct {
    zoom: f32,
    device: c_int,
    tx: i32,
    ty: i32,

    fn eql(a: Key, b: Key) bool {
        return a.zoom == b.zoom and a.device == b.device and a.tx == b.tx and a.ty == b.ty;
    }

    fn camera(key: Key) geo.Camera {
        return .{
            .x = @floatCast((@as(f64, @floatFromInt(key.tx)) + 0.5) * edge / @as(f64, key.zoom)),
            .y = @floatCast((@as(f64, @floatFromInt(key.ty)) + 0.5) * edge / @as(f64, key.zoom)),
            .zoom = key.zoom,
        };
    }
};

/// What a worker is asked to draw. Plain data; the map outlives every worker.
const Order = struct {
    map: *const mapdata.Map,
    cam: geo.Camera,
    size: geo.Size,
    scale: f64,
    delay_ms: u32,
};

/// A drawn picture as plain memory, owned by whoever holds it.
pub const Pixels = struct {
    gpa: std.mem.Allocator,
    bytes: []align(4) u8,
    w: c_int,
    h: c_int,
    scale: f64,

    pub fn deinit(p: *Pixels) void {
        p.gpa.free(p.bytes);
    }
};

/// Runs on a worker thread. Touches only its order and memory it allocated.
fn draw(control: g.Control, order: *const Order) anyerror!Pixels {
    var waited: u32 = 0;
    while (waited < order.delay_ms) : (waited += 10) {
        try control.check();
        try control.io.sleep(.fromMilliseconds(10), .awake);
    }
    try control.check();
    const w: c_int = @intFromFloat(@ceil(order.size.w * order.scale));
    const h: c_int = @intFromFloat(@ceil(order.size.h * order.scale));
    if (w < 1 or h < 1 or w > 4096 or h > 4096) return error.BadSize;
    const stride = w * 4;
    const bytes = try control.gpa.alignedAlloc(u8, .@"4", @intCast(stride * h));
    errdefer control.gpa.free(bytes);
    const surface = c.cairo_image_surface_create_for_data(bytes.ptr, c.CAIRO_FORMAT_RGB24, w, h, stride) orelse return error.OutOfMemory;
    defer c.cairo_surface_destroy(surface);
    if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return error.OutOfMemory;
    c.cairo_surface_set_device_scale(surface, order.scale, order.scale);
    {
        const cr = c.cairo_create(surface) orelse return error.OutOfMemory;
        defer c.cairo_destroy(cr);
        render.drawBase(cr, order.map, order.cam, order.size);
        if (c.cairo_status(cr) != c.CAIRO_STATUS_SUCCESS) return error.OutOfMemory;
    }
    c.cairo_surface_flush(surface);
    return .{ .gpa = control.gpa, .bytes = bytes, .w = w, .h = h, .scale = order.scale };
}

/// Pixels with the Cairo surface that paints them. UI thread only.
const Image = struct {
    pixels: Pixels,
    surface: *c.cairo_surface_t,

    /// Takes the pixels either way.
    fn init(pixels: Pixels) ?Image {
        var mine = pixels;
        const surface = c.cairo_image_surface_create_for_data(mine.bytes.ptr, c.CAIRO_FORMAT_RGB24, mine.w, mine.h, mine.w * 4);
        if (surface == null or c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) {
            if (surface) |s| c.cairo_surface_destroy(s);
            mine.deinit();
            return null;
        }
        c.cairo_surface_set_device_scale(surface, mine.scale, mine.scale);
        c.cairo_surface_mark_dirty(surface);
        return .{ .pixels = mine, .surface = surface.? };
    }

    fn deinit(image: *Image) void {
        c.cairo_surface_destroy(image.surface);
        image.pixels.deinit();
    }
};

/// Where finished tiles come back to. One per app, at a fixed address, alive from
/// before the worker starts until after it has stopped: a tile that finishes
/// after its map view closed still has somewhere safe to land, and is dropped.
pub const Hub = struct {
    worker: ?*g.Worker = null,
    map: *const mapdata.Map = undefined,
    /// A made-up wait per tile, for seeing the stand-in picture (`ZKIT_MAPS_TILE_DELAY_MS`).
    delay_ms: u32 = 0,
    seats: [max_caches]Seat = @splat(.{}),
    /// The whole map, small. Shown where nothing better is on hand.
    overview: ?Image = null,
    overview_zoom: f32 = 1,
    overview_asked: bool = false,

    const max_caches = 8;
    const overview_px = 1024;

    const Seat = struct { cache: ?*Cache = null, generation: u32 = 0 };
    /// Names a cache without pointing at it, so a late tile can tell it is gone.
    const Ticket = struct { seat: u8, generation: u32 };
    const Delivery = struct { hub: *Hub, to: ?Ticket, key: Key };

    pub fn open(hub: *Hub, worker: *g.Worker, map: *const mapdata.Map, delay_ms: u32) void {
        hub.worker = worker;
        hub.map = map;
        hub.delay_ms = delay_ms;
    }

    /// Call after `Worker.deinit`.
    pub fn deinit(hub: *Hub) void {
        if (hub.overview) |*image| image.deinit();
        hub.overview = null;
        hub.worker = null;
    }

    fn register(hub: *Hub, cache: *Cache) ?Ticket {
        for (&hub.seats, 0..) |*seat, i| if (seat.cache == null) {
            seat.cache = cache;
            hub.askOverview();
            return .{ .seat = @intCast(i), .generation = seat.generation };
        };
        return null;
    }

    fn unregister(hub: *Hub, ticket: Ticket) void {
        const seat = &hub.seats[ticket.seat];
        if (seat.generation != ticket.generation) return;
        seat.cache = null;
        seat.generation +%= 1;
    }

    fn find(hub: *Hub, ticket: Ticket) ?*Cache {
        const seat = hub.seats[ticket.seat];
        return if (seat.generation == ticket.generation) seat.cache else null;
    }

    fn askOverview(hub: *Hub) void {
        if (hub.overview_asked) return;
        const worker = hub.worker orelse return;
        const bounds = hub.map.bounds;
        if (bounds.width() <= 0 or bounds.height() <= 0) return;
        const zoom = @min(1.0, overview_px / @max(bounds.width(), bounds.height()));
        hub.overview_zoom = zoom;
        const order: Order = .{
            .map = hub.map,
            .cam = .{ .x = (bounds.x0 + bounds.x1) / 2, .y = (bounds.y0 + bounds.y1) / 2, .zoom = zoom },
            .size = .{ .w = bounds.width() * zoom, .h = bounds.height() * zoom },
            .scale = 1,
            .delay_ms = 0,
        };
        const delivery: Delivery = .{ .hub = hub, .to = null, .key = .{ .zoom = zoom, .device = 0, .tx = 0, .ty = 0 } };
        _ = worker.submit(Order, Pixels, order, delivery, draw, deliver) catch return;
        hub.overview_asked = true;
    }

    /// Runs on the UI thread, once per order, also when the app is closing.
    fn deliver(d: Delivery, result: anyerror!Pixels) anyerror!void {
        // A canceled or failed tile is simply not there; the stand-in stays.
        const pixels: ?Pixels = result catch null;
        const ticket = d.to orelse {
            if (pixels) |got| {
                d.hub.overview = Image.init(got);
                for (d.hub.seats) |seat| if (seat.cache) |cache| try cache.announce();
            } else d.hub.overview_asked = false;
            return;
        };
        const cache = d.hub.find(ticket) orelse {
            if (pixels) |got| {
                var gone = got;
                gone.deinit();
            }
            return;
        };
        try cache.land(d.key, pixels);
    }
};

/// One map view's tiles.
pub const Cache = struct {
    hub: ?*Hub = null,
    ticket: Hub.Ticket = undefined,
    /// Fires when a tile arrives for ground on show. The view's repaint effect tracks it.
    arrived: g.Trigger = undefined,
    /// How often it fired, for the tests.
    announced: u64 = 0,
    slots: [capacity]?Tile = @splat(null),
    count: usize = 0,
    frame: u32 = 0,
    /// The zoom and sharpness of the last frame painted.
    zoom: f32 = 0,
    device: c_int = 0,
    /// The zoom last shown with every tile in place; its tiles are the stand-in.
    whole_zoom: f32 = 0,
    /// Tile range on show in the last frame.
    shown: Range = .{},
    /// Bytes of pixels held, and of those the part painted in the last frame.
    held: usize = 0,
    in_use: usize = 0,
    /// Orders out with the workers.
    flying: [max_flying]?Flight = @splat(null),
    flying_count: usize = 0,
    /// Tiles still to order, most wanted first. Rebuilt every frame.
    queue: [max_queue]Key = undefined,
    queue_len: usize = 0,
    queue_at: usize = 0,
    /// Tiles drawn so far, for the stats line.
    rendered: u64 = 0,
    /// Frames that had to show a stand-in somewhere.
    soft_frames: u64 = 0,

    const capacity = 320;
    const max_flying = 4;
    const max_queue = 96;
    /// Most pixel memory one view's tiles may hold. Up to `max_flying` more tiles
    /// can be with the workers at any moment.
    const budget = 64 << 20;

    const Tile = struct { key: Key, image: Image, used: u32 };
    const Flight = struct { key: Key, job: *g.Job, canceled: bool = false };
    const Range = struct {
        tx0: i32 = 0,
        ty0: i32 = 0,
        tx1: i32 = -1,
        ty1: i32 = -1,

        fn has(r: Range, tx: i32, ty: i32) bool {
            return tx >= r.tx0 and tx <= r.tx1 and ty >= r.ty0 and ty <= r.ty1;
        }
    };

    /// `cache` must stay at this address until `deinit`. `owner` is the view's.
    pub fn init(cache: *Cache, owner: g.Owner, hub: *Hub) !void {
        cache.* = .{};
        cache.arrived = try g.Trigger.new(owner);
        cache.ticket = hub.register(cache) orelse return;
        cache.hub = hub;
    }

    /// Orders still out are told to stop and will find this cache gone.
    pub fn deinit(cache: *Cache) void {
        for (&cache.flying) |*slot| if (slot.*) |*flight| {
            if (!flight.canceled) flight.job.cancel();
            slot.* = null;
        };
        cache.flying_count = 0;
        if (cache.hub) |hub| hub.unregister(cache.ticket);
        cache.hub = null;
        for (&cache.slots) |*slot| if (slot.*) |*tile| {
            tile.image.deinit();
            slot.* = null;
        };
        cache.count = 0;
        cache.held = 0;
    }

    /// Paints the base map for this camera from tiles and orders the missing ones.
    /// `zooming` says the zoom is still animating, so nothing is ordered yet.
    /// Returns false when it painted nothing and the caller must draw the base
    /// map itself: no hub, an odd display scale, or a huge window.
    pub fn paint(cache: *Cache, cr: *c.cairo_t, cam: geo.Camera, size: geo.Size, scale: f64, zooming: bool) bool {
        const hub = cache.hub orelse return false;
        const device_edge = edge * scale;
        if (device_edge != @round(device_edge) or device_edge < 1 or device_edge > 2048) return false;
        var device: c_int = @intFromFloat(device_edge);
        const zoom: f64 = cam.zoom;
        // Where the window's top-left corner sits on the endless sheet of tiles.
        const ox = @round(@as(f64, cam.x) * zoom - @as(f64, size.w) / 2);
        const oy = @round(@as(f64, cam.y) * zoom - @as(f64, size.h) / 2);
        const range: Range = .{
            .tx0 = @intFromFloat(@floor(ox / edge)),
            .ty0 = @intFromFloat(@floor(oy / edge)),
            .tx1 = @intFromFloat(@floor((ox + size.w - 1) / edge)),
            .ty1 = @intFromFloat(@floor((oy + size.h - 1) / edge)),
        };
        const visible: usize = @intCast((range.tx1 - range.tx0 + 1) * (range.ty1 - range.ty0 + 1));
        if (visible * 2 > capacity) return false;
        // The window's own tiles must fit the budget. On a sharp
        // display too big for that, tiles are drawn one pixel per window unit (far less
        // memory) and stretched; past even that, the caller draws directly.
        if (visible * tileBytes(device) > budget) {
            if (device == edge or visible * tileBytes(edge) > budget) return false;
            device = edge;
        }
        cache.frame +%= 1;
        cache.zoom = cam.zoom;
        cache.device = device;
        cache.shown = range;

        // Orders for another zoom are no longer wanted.
        for (&cache.flying) |*slot| if (slot.*) |*flight| {
            if (!flight.canceled and (flight.key.zoom != cam.zoom or flight.key.device != device)) {
                flight.canceled = true;
                flight.job.cancel();
            }
        };

        cache.queue_len = 0;
        cache.queue_at = 0;
        const mid_x = (ox + @as(f64, size.w) / 2) / edge - 0.5;
        const mid_y = (oy + @as(f64, size.h) / 2) / edge - 0.5;
        var missing: usize = 0;
        var ty = range.ty0;
        while (ty <= range.ty1) : (ty += 1) {
            var tx = range.tx0;
            while (tx <= range.tx1) : (tx += 1) {
                const key: Key = .{ .zoom = cam.zoom, .device = device, .tx = tx, .ty = ty };
                if (cache.lookup(key) != null) continue;
                missing += 1;
                if (!zooming) cache.want(key, mid_x, mid_y);
            }
        }

        if (missing != 0) {
            cache.soft_frames += 1;
            render.paintLand(cr);
            if (hub.overview) |image| {
                const bounds = hub.map.bounds;
                paintScaled(cr, image.surface, @as(f64, bounds.x0) * zoom - ox, @as(f64, bounds.y0) * zoom - oy, zoom / hub.overview_zoom, image.pixels.w, image.pixels.h);
            }
            if (cache.whole_zoom != cam.zoom and cache.whole_zoom > 0) {
                const s = zoom / cache.whole_zoom;
                for (&cache.slots) |*slot| if (slot.*) |*tile| {
                    if (tile.key.zoom != cache.whole_zoom or tile.key.device != device) continue;
                    const x = @as(f64, @floatFromInt(tile.key.tx)) * edge * s - ox;
                    const y = @as(f64, @floatFromInt(tile.key.ty)) * edge * s - oy;
                    if (x > size.w or y > size.h or x + edge * s < 0 or y + edge * s < 0) continue;
                    tile.used = cache.frame;
                    paintScaled(cr, tile.image.surface, x, y, s, edge, edge);
                };
            }
        } else if (!zooming) cache.whole_zoom = cam.zoom;

        ty = range.ty0;
        while (ty <= range.ty1) : (ty += 1) {
            var tx = range.tx0;
            while (tx <= range.tx1) : (tx += 1) {
                const tile = cache.lookup(.{ .zoom = cam.zoom, .device = device, .tx = tx, .ty = ty }) orelse continue;
                c.cairo_set_source_surface(cr, tile.image.surface, @as(f64, @floatFromInt(tx)) * edge - ox, @as(f64, @floatFromInt(ty)) * edge - oy);
                c.cairo_pattern_set_filter(c.cairo_get_source(cr), if (device_edge == @as(f64, @floatFromInt(device))) c.CAIRO_FILTER_NEAREST else c.CAIRO_FILTER_BILINEAR);
                c.cairo_paint(cr);
            }
        }

        // With the window covered, get the ring just outside it ready for the next slide.
        if (missing == 0 and !zooming) {
            ty = range.ty0 - 1;
            while (ty <= range.ty1 + 1) : (ty += 1) {
                var tx = range.tx0 - 1;
                while (tx <= range.tx1 + 1) : (tx += 1) {
                    if (range.has(tx, ty)) continue;
                    const key: Key = .{ .zoom = cam.zoom, .device = device, .tx = tx, .ty = ty };
                    if (cache.lookup(key) == null) cache.want(key, mid_x, mid_y);
                }
            }
        }
        cache.in_use = 0;
        for (cache.slots) |slot| if (slot) |tile| {
            if (tile.used == cache.frame) cache.in_use += tile.image.pixels.bytes.len;
        };
        cache.trim(budget, false);
        cache.feed();
        return true;
    }

    /// Paints `surface` (w by h window units) stretched by `s` with its corner at x, y.
    fn paintScaled(cr: *c.cairo_t, surface: *c.cairo_surface_t, x: f64, y: f64, s: f64, w: f64, h: f64) void {
        c.cairo_save(cr);
        defer c.cairo_restore(cr);
        c.cairo_translate(cr, x, y);
        c.cairo_scale(cr, s, s);
        c.cairo_set_source_surface(cr, surface, 0, 0);
        const pattern = c.cairo_get_source(cr);
        c.cairo_pattern_set_filter(pattern, c.CAIRO_FILTER_BILINEAR);
        // Each piece reaches half a pixel past its edge, so neighbours leave no hairline.
        c.cairo_pattern_set_extend(pattern, c.CAIRO_EXTEND_PAD);
        const pad = 0.5 / s;
        c.cairo_rectangle(cr, -pad, -pad, w + 2 * pad, h + 2 * pad);
        c.cairo_fill(cr);
    }

    fn lookup(cache: *Cache, key: Key) ?*Tile {
        for (&cache.slots) |*slot| if (slot.*) |*tile| {
            if (tile.key.eql(key)) {
                tile.used = cache.frame;
                return tile;
            }
        };
        return null;
    }

    /// Adds a tile to this frame's order list, nearest the middle first.
    fn want(cache: *Cache, key: Key, mid_x: f64, mid_y: f64) void {
        const far = struct {
            fn of(k: Key, mx: f64, my: f64) f64 {
                return std.math.hypot(@as(f64, @floatFromInt(k.tx)) - mx, @as(f64, @floatFromInt(k.ty)) - my);
            }
        }.of;
        const mine = far(key, mid_x, mid_y);
        var at = cache.queue_len;
        if (at == max_queue) {
            if (far(cache.queue[at - 1], mid_x, mid_y) <= mine) return;
            at -= 1;
        } else cache.queue_len += 1;
        while (at > 0 and far(cache.queue[at - 1], mid_x, mid_y) > mine) : (at -= 1) cache.queue[at] = cache.queue[at - 1];
        cache.queue[at] = key;
    }

    /// Sends orders while there is room in the air.
    fn feed(cache: *Cache) void {
        const hub = cache.hub orelse return;
        const worker = hub.worker orelse return;
        while (cache.flying_count < max_flying and cache.queue_at < cache.queue_len) {
            const key = cache.queue[cache.queue_at];
            cache.queue_at += 1;
            if (cache.inFlight(key) or cache.has(key)) continue;
            // Tiles outside the window are extras: only while they fit beside the ones on show.
            if (!cache.shown.has(key.tx, key.ty) and cache.in_use + (cache.flying_count + 1) * tileBytes(key.device) > budget) return;
            const free = for (&cache.flying) |*slot| {
                if (slot.* == null) break slot;
            } else return;
            const order: Order = .{ .map = hub.map, .cam = key.camera(), .size = .{ .w = edge, .h = edge }, .scale = @as(f64, @floatFromInt(key.device)) / edge, .delay_ms = hub.delay_ms };
            const job = worker.submit(Order, Pixels, order, Hub.Delivery{ .hub = hub, .to = cache.ticket, .key = key }, draw, Hub.deliver) catch return;
            free.* = .{ .key = key, .job = job };
            cache.flying_count += 1;
        }
    }

    fn inFlight(cache: *Cache, key: Key) bool {
        for (cache.flying) |slot| if (slot) |flight| {
            if (flight.key.eql(key)) return true;
        };
        return false;
    }

    fn has(cache: *Cache, key: Key) bool {
        for (cache.slots) |slot| if (slot) |tile| {
            if (tile.key.eql(key)) return true;
        };
        return false;
    }

    /// A tile came back, or its order ended without one. Takes the pixels.
    fn land(cache: *Cache, key: Key, pixels: ?Pixels) !void {
        // The job is finished from here on; forget its pointer first.
        var canceled = false;
        for (&cache.flying) |*slot| if (slot.*) |flight| {
            if (flight.key.eql(key)) {
                canceled = flight.canceled;
                slot.* = null;
                cache.flying_count -= 1;
                break;
            }
        };
        var on_show = false;
        if (pixels) |got| {
            if (key.zoom == cache.zoom and key.device == cache.device and !cache.has(key)) {
                const shown = cache.shown.has(key.tx, key.ty);
                on_show = cache.keep(key, got, shown) and shown;
            } else {
                var stale = got;
                stale.deinit();
            }
        }
        cache.feed();
        // An order canceled by a zoom the view has since come back from is wanted
        // again, and this frame's list has already passed it by: ask for a repaint,
        // which orders it afresh.
        const wanted_again = canceled and key.zoom == cache.zoom and key.device == cache.device and cache.shown.has(key.tx, key.ty) and !cache.has(key);
        if (on_show or wanted_again) try cache.announce();
    }

    /// Tells the view there is something new to paint.
    fn announce(cache: *Cache) !void {
        cache.announced += 1;
        cache.arrived.notify() catch |err| switch (err) {
            // The view is closing; nobody is left to repaint.
            error.Disposed => {},
            else => return err,
        };
    }

    fn tileBytes(device: c_int) usize {
        return @intCast(device * device * 4);
    }

    /// Lets go of tiles until at most `most` bytes are held: the ones unused longest
    /// first. Tiles painted in this frame stay, except that with `stand_ins` those
    /// of another zoom or sharpness may go too.
    fn trim(cache: *Cache, most: usize, stand_ins: bool) void {
        while (cache.held > most) {
            var victim: ?usize = null;
            for (&cache.slots, 0..) |*slot, i| if (slot.*) |*tile| {
                if (tile.used != cache.frame and (victim == null or cache.frame -% tile.used > cache.frame -% cache.slots[victim.?].?.used)) victim = i;
            };
            if (victim == null and stand_ins) for (&cache.slots, 0..) |*slot, i| if (slot.*) |*tile| {
                if (tile.key.zoom != cache.zoom or tile.key.device != cache.device) victim = i;
            };
            const at = victim orelse return;
            cache.held -= cache.slots[at].?.image.pixels.bytes.len;
            cache.slots[at].?.image.deinit();
            cache.slots[at] = null;
            cache.count -= 1;
        }
    }

    /// Stores a tile, making room within the budget first. A tile for the window
    /// may push out stand-ins; an extra one only tiles not in use. Takes the pixels
    /// either way.
    fn keep(cache: *Cache, key: Key, pixels: Pixels, on_show: bool) bool {
        const need = pixels.bytes.len;
        if (need <= budget) cache.trim(budget - need, on_show);
        const free = for (&cache.slots) |*slot| {
            if (slot.* == null) break slot;
        } else null;
        if (need > budget or cache.held + need > budget or free == null) {
            var unwanted = pixels;
            unwanted.deinit();
            return false;
        }
        const image = Image.init(pixels) orelse return false;
        free.?.* = .{ .key = key, .image = image, .used = cache.frame };
        cache.count += 1;
        cache.held += need;
        cache.in_use += need;
        cache.rendered += 1;
        return true;
    }
};

const t = std.testing;
const Host = @import("testing.zig").Host;

/// A window-sized picture to paint into.
const Canvas = struct {
    surface: *c.cairo_surface_t,
    cr: *c.cairo_t,
    const size: geo.Size = .{ .w = 640, .h = 480 };

    fn init() Canvas {
        const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_RGB24, 640, 480).?;
        return .{ .surface = surface, .cr = c.cairo_create(surface).? };
    }
    fn deinit(canvas: *Canvas) void {
        c.cairo_destroy(canvas.cr);
        c.cairo_surface_destroy(canvas.surface);
    }
    /// The bytes on show, for telling two pictures apart.
    fn bytes(canvas: *Canvas) []const u8 {
        c.cairo_surface_flush(canvas.surface);
        return c.cairo_image_surface_get_data(canvas.surface)[0 .. 640 * 480 * 4];
    }
};

test "tiles are drawn by workers and match drawing the map directly" {
    var map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded);
    defer map.deinit();
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    hub.open(&host.worker, &map, 0);
    const owner = try g.Owner.new(&host.rt);
    defer owner.deinit();
    var cache: Cache = undefined;
    try cache.init(owner, &hub);
    defer cache.deinit();
    var canvas: Canvas = .init();
    defer canvas.deinit();

    const cam: geo.Camera = .{ .x = 0, .y = 0, .zoom = 2 };
    // The first frame has no tiles: it paints a stand-in and orders them.
    try t.expect(cache.paint(canvas.cr, cam, Canvas.size, 1, false));
    try t.expectEqual(0, cache.rendered);
    try t.expectEqual(1, cache.soft_frames);
    try t.expect(cache.flying_count > 0);
    // Tiles arrive over several turns, each one asking for a repaint through the signal.
    var paints: usize = 0;
    var seen = cache.announced;
    while (cache.whole_zoom != cam.zoom) : (paints += 1) {
        try t.expect(paints < 200);
        try host.settle();
        try t.expect(cache.announced != seen or cache.flying_count == 0);
        seen = cache.announced;
        try t.expect(cache.paint(canvas.cr, cam, Canvas.size, 1, false));
    }
    try host.settle();
    try t.expect(hub.overview != null);
    try t.expect(cache.rendered >= 6);
    try t.expect(cache.held <= Cache.budget);

    // The same picture as drawing straight onto the window.
    var direct: Canvas = .init();
    defer direct.deinit();
    render.drawBase(direct.cr, &map, cam, Canvas.size);
    try t.expect(cache.paint(canvas.cr, cam, Canvas.size, 1, false));
    // Not byte for byte: a tile has its own origin, so soft edges round a hair differently.
    {
        const a = direct.bytes();
        const b = canvas.bytes();
        var differ: usize = 0;
        var i: usize = 0;
        while (i < a.len) : (i += 4) {
            var d: u32 = 0;
            for (0..3) |k| d = @max(d, @abs(@as(i32, a[i + k]) - @as(i32, b[i + k])));
            try t.expect(d <= 24);
            if (d != 0) differ += 1;
        }
        try t.expect(differ * 50 < a.len / 4);
    }

    // Mid-zoom nothing is ordered; the old tiles are stretched instead.
    const soft = cache.soft_frames;
    const before = cache.rendered;
    try t.expect(cache.paint(canvas.cr, .{ .x = 0, .y = 0, .zoom = 2.6 }, Canvas.size, 1, true));
    try t.expectEqual(soft + 1, cache.soft_frames);
    try t.expectEqual(0, cache.flying_count);
    try host.settle();
    try t.expectEqual(before, cache.rendered);
    try t.expect(!std.mem.eql(u8, direct.bytes(), canvas.bytes()));

    // Sliding a long way keeps the set bounded.
    var x: f32 = 0;
    while (x < 1500) : (x += 90) {
        _ = cache.paint(canvas.cr, .{ .x = x, .y = 0, .zoom = 2 }, Canvas.size, 1, false);
        try host.settle();
        try t.expect(cache.held <= Cache.budget);
    }
}

test "a view closed with tiles on order leaves nothing behind" {
    var map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded);
    defer map.deinit();
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    // Slow tiles, so some are still being drawn when the view goes.
    hub.open(&host.worker, &map, 30);
    var canvas: Canvas = .init();
    defer canvas.deinit();
    {
        const owner = try g.Owner.new(&host.rt);
        var cache: Cache = undefined;
        try cache.init(owner, &hub);
        try t.expect(cache.paint(canvas.cr, .{ .x = 0, .y = 0, .zoom = 3 }, Canvas.size, 1, false));
        try host.turn();
        host.ms(5);
        try t.expect(cache.flying_count > 0);
        owner.deinit();
        cache.deinit();
    }
    // A second view takes the same seat; the first one's late tiles must not reach it.
    {
        const owner = try g.Owner.new(&host.rt);
        defer owner.deinit();
        var cache: Cache = undefined;
        try cache.init(owner, &hub);
        defer cache.deinit();
        try host.settle();
        try t.expectEqual(0, cache.rendered);
        // The app closing with orders out: the worker shuts down first, the hub after.
        try t.expect(cache.paint(canvas.cr, .{ .x = 0, .y = 0, .zoom = 3 }, Canvas.size, 1, false));
        try host.turn();
    }
    try t.expectEqual(0, host.rt.stats.owners);
}

test "a big sharp window stays inside the tile budget" {
    var map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded);
    defer map.deinit();
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    hub.open(&host.worker, &map, 0);
    const owner = try g.Owner.new(&host.rt);
    defer owner.deinit();
    var cache: Cache = undefined;
    try cache.init(owner, &hub);
    defer cache.deinit();
    const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_RGB24, 64, 64).?;
    defer c.cairo_surface_destroy(surface);
    const cr = c.cairo_create(surface).?;
    defer c.cairo_destroy(cr);

    // 54 tiles of 1 MiB each are on show: they fit, the ring around them does not.
    const size: geo.Size = .{ .w = 2220, .h = 1360 };
    const cam: geo.Camera = .{ .x = 0, .y = 0, .zoom = 2 };
    var most: usize = 0;
    for (0..12) |_| {
        try t.expect(cache.paint(cr, cam, size, 2, false));
        try host.settle();
        most = @max(most, cache.held);
    }
    try t.expectEqual(cam.zoom, cache.whole_zoom);
    try t.expectEqual(512, cache.device);
    try t.expect(most <= Cache.budget);
    // Zooming keeps the old tiles as stand-ins, and still ends whole and inside the budget.
    const closer: geo.Camera = .{ .x = 0, .y = 0, .zoom = 3 };
    for (0..40) |_| {
        try t.expect(cache.paint(cr, closer, size, 2, false));
        try host.settle();
        most = @max(most, cache.held);
        if (cache.whole_zoom == closer.zoom) break;
    }
    try t.expectEqual(closer.zoom, cache.whole_zoom);
    try t.expect(most <= Cache.budget);
    // A window too big for sharp tiles gets half-sharp ones rather than going over.
    try t.expect(cache.paint(cr, cam, .{ .w = 3000, .h = 1800 }, 2, false));
    try t.expectEqual(256, cache.device);
    try host.settle();
    try t.expect(cache.held <= Cache.budget);
}

test "zooming away and straight back still fills every tile" {
    var map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded);
    defer map.deinit();
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    // Slow enough that the first orders are still out when the zoom comes back.
    hub.open(&host.worker, &map, 20);
    const owner = try g.Owner.new(&host.rt);
    defer owner.deinit();
    var cache: Cache = undefined;
    try cache.init(owner, &hub);
    defer cache.deinit();
    var canvas: Canvas = .init();
    defer canvas.deinit();
    // Let the whole-map picture arrive first, so its arrival is not what saves the day.
    try host.settle();
    try t.expect(hub.overview != null);

    // A window small enough to sit inside one tile: nothing else arrives to cause a repaint.
    const small: geo.Size = .{ .w = 200, .h = 150 };
    const home: geo.Camera = .{ .x = 60, .y = 47.5, .zoom = 2 };
    try t.expect(cache.paint(canvas.cr, home, small, 1, false));
    try host.turn();
    try t.expect(cache.paint(canvas.cr, .{ .x = 60, .y = 47.5, .zoom = 3 }, small, 1, false));
    try t.expect(cache.paint(canvas.cr, home, small, 1, false));
    // From here the view repaints only when told a tile is there to paint, as the app does.
    var seen = cache.announced;
    for (0..2000) |_| {
        try host.turn();
        if (cache.announced != seen) {
            seen = cache.announced;
            try t.expect(cache.paint(canvas.cr, home, small, 1, false));
        }
        if (cache.whole_zoom == home.zoom) break;
        host.ms(1);
    }
    try t.expectEqual(home.zoom, cache.whole_zoom);
    try host.settle();
}

test "a big window sharpens fully after zooming out" {
    var map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded);
    defer map.deinit();
    var hub: Hub = .{};
    defer hub.deinit();
    var host: Host = undefined;
    host.init();
    defer host.deinit();
    hub.open(&host.worker, &map, 0);
    const owner = try g.Owner.new(&host.rt);
    defer owner.deinit();
    var cache: Cache = undefined;
    try cache.init(owner, &hub);
    defer cache.deinit();
    var canvas: Canvas = .init();
    defer canvas.deinit();
    // A 4K screen at 1.5x: the old zoom's stand-in tiles alone nearly fill the budget.
    const size: geo.Size = .{ .w = 2248, .h = 1393 };
    for ([_]f32{ 1.9, 1.31 }) |zoom| {
        const cam: geo.Camera = .{ .x = 0, .y = 0, .zoom = zoom };
        for (0..60) |_| {
            _ = cache.paint(canvas.cr, cam, size, 1.5, false);
            try host.settle();
        }
        try t.expectEqual(zoom, cache.whole_zoom);
        try t.expect(cache.held <= Cache.budget);
    }
}
