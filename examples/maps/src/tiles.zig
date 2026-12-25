//! Keeps the drawn base map (land, parks, water, buildings, streets) as square
//! image tiles, so sliding the map repaints only pins and labels.
//!
//! A tile belongs to one zoom. While the zoom is changing every frame nothing is
//! cached and the caller draws the base map directly, as before.
const std = @import("std");
const c = @import("c");
const geo = @import("geo.zig");
const mapdata = @import("mapdata.zig");
const render = @import("render.zig");

pub const Cache = struct {
    slots: [capacity]?Tile = @splat(null),
    count: usize = 0,
    frame: u32 = 0,
    last_zoom: f32 = 0,
    /// Tiles drawn from scratch so far, for the stats line.
    rendered: u64 = 0,

    /// Tile edge in window units.
    pub const edge = 256;
    const capacity = 192;

    const Tile = struct {
        zoom: f32,
        device: c_int,
        tx: i32,
        ty: i32,
        surface: *c.cairo_surface_t,
        used: u32,
    };

    pub fn deinit(cache: *Cache) void {
        for (&cache.slots) |*slot| if (slot.*) |tile| {
            c.cairo_surface_destroy(tile.surface);
            slot.* = null;
        };
        cache.count = 0;
    }

    /// Paints the base map for this camera from tiles, drawing any that are
    /// missing. Returns false when it painted nothing and the caller must draw
    /// the base map itself: mid-zoom, at an odd display scale, or on a huge window.
    pub fn paint(cache: *Cache, cr: *c.cairo_t, map: *const mapdata.Map, cam: geo.Camera, size: geo.Size, scale: f64) bool {
        const steady = cam.zoom == cache.last_zoom;
        cache.last_zoom = cam.zoom;
        const device_edge = edge * scale;
        if (!steady or device_edge != @round(device_edge) or device_edge < 1 or device_edge > 2048) return false;
        const device: c_int = @intFromFloat(device_edge);
        const zoom: f64 = cam.zoom;
        // Where the window's top-left corner sits on the endless sheet of tiles.
        const ox = @round(@as(f64, cam.x) * zoom - @as(f64, size.w) / 2);
        const oy = @round(@as(f64, cam.y) * zoom - @as(f64, size.h) / 2);
        const tx0: i32 = @intFromFloat(@floor(ox / edge));
        const ty0: i32 = @intFromFloat(@floor(oy / edge));
        const tx1: i32 = @intFromFloat(@floor((ox + size.w - 1) / edge));
        const ty1: i32 = @intFromFloat(@floor((oy + size.h - 1) / edge));
        const visible: usize = @intCast((tx1 - tx0 + 1) * (ty1 - ty0 + 1));
        if (visible * 2 > capacity) return false;
        cache.frame +%= 1;
        var ty = ty0;
        while (ty <= ty1) : (ty += 1) {
            var tx = tx0;
            while (tx <= tx1) : (tx += 1) {
                const surface = cache.get(map, cam.zoom, device, scale, tx, ty, visible) orelse {
                    // Out of memory for one tile: draw that square directly.
                    cache.direct(cr, map, cam.zoom, tx, ty, ox, oy);
                    continue;
                };
                c.cairo_set_source_surface(cr, surface, @as(f64, @floatFromInt(tx)) * edge - ox, @as(f64, @floatFromInt(ty)) * edge - oy);
                c.cairo_pattern_set_filter(c.cairo_get_source(cr), c.CAIRO_FILTER_NEAREST);
                c.cairo_paint(cr);
            }
        }
        return true;
    }

    fn tileCamera(zoom: f32, tx: i32, ty: i32) geo.Camera {
        return .{
            .x = @floatCast((@as(f64, @floatFromInt(tx)) + 0.5) * edge / @as(f64, zoom)),
            .y = @floatCast((@as(f64, @floatFromInt(ty)) + 0.5) * edge / @as(f64, zoom)),
            .zoom = zoom,
        };
    }

    fn direct(_: *Cache, cr: *c.cairo_t, map: *const mapdata.Map, zoom: f32, tx: i32, ty: i32, ox: f64, oy: f64) void {
        c.cairo_save(cr);
        defer c.cairo_restore(cr);
        c.cairo_translate(cr, @as(f64, @floatFromInt(tx)) * edge - ox, @as(f64, @floatFromInt(ty)) * edge - oy);
        c.cairo_rectangle(cr, 0, 0, edge, edge);
        c.cairo_clip(cr);
        render.drawBase(cr, map, tileCamera(zoom, tx, ty), .{ .w = edge, .h = edge });
    }

    fn get(cache: *Cache, map: *const mapdata.Map, zoom: f32, device: c_int, scale: f64, tx: i32, ty: i32, visible: usize) ?*c.cairo_surface_t {
        var free: ?usize = null;
        var oldest: ?usize = null;
        for (&cache.slots, 0..) |*slot, i| {
            if (slot.*) |*tile| {
                if (tile.tx == tx and tile.ty == ty and tile.zoom == zoom and tile.device == device) {
                    tile.used = cache.frame;
                    return tile.surface;
                }
                if (tile.used != cache.frame and (oldest == null or cache.frame -% tile.used > cache.frame -% cache.slots[oldest.?].?.used)) oldest = i;
            } else if (free == null) free = i;
        }
        // Keep about two windows' worth, so coming back over the same ground is free.
        const limit = @min(capacity, visible * 2 + 8);
        var at = free;
        if (cache.count >= limit or at == null) {
            const victim = oldest orelse return null;
            c.cairo_surface_destroy(cache.slots[victim].?.surface);
            cache.slots[victim] = null;
            cache.count -= 1;
            at = victim;
        }
        const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_RGB24, device, device) orelse return null;
        if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) {
            c.cairo_surface_destroy(surface);
            return null;
        }
        c.cairo_surface_set_device_scale(surface, scale, scale);
        const paint_cr = c.cairo_create(surface).?;
        defer c.cairo_destroy(paint_cr);
        render.drawBase(paint_cr, map, tileCamera(zoom, tx, ty), .{ .w = edge, .h = edge });
        cache.slots[at.?] = .{ .zoom = zoom, .device = device, .tx = tx, .ty = ty, .surface = surface, .used = cache.frame };
        cache.count += 1;
        cache.rendered += 1;
        return surface;
    }
};
