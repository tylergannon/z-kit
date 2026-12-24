//! Plain geometry shared by state and drawing. World units are ground metres
//! from the map centre, x east and y south, so the screen is a scaled window on the world.
const std = @import("std");

pub const Point = struct { x: f32 = 0, y: f32 = 0 };

pub const Rect = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,

    pub const empty: Rect = .{ .x0 = std.math.floatMax(f32), .y0 = std.math.floatMax(f32), .x1 = -std.math.floatMax(f32), .y1 = -std.math.floatMax(f32) };

    pub fn add(r: *Rect, p: Point) void {
        r.x0 = @min(r.x0, p.x);
        r.y0 = @min(r.y0, p.y);
        r.x1 = @max(r.x1, p.x);
        r.y1 = @max(r.y1, p.y);
    }

    pub fn overlaps(a: Rect, b: Rect) bool {
        return a.x0 <= b.x1 and b.x0 <= a.x1 and a.y0 <= b.y1 and b.y0 <= a.y1;
    }

    pub fn contains(r: Rect, p: Point) bool {
        return p.x >= r.x0 and p.x <= r.x1 and p.y >= r.y0 and p.y <= r.y1;
    }

    pub fn grow(r: Rect, by: f32) Rect {
        return .{ .x0 = r.x0 - by, .y0 = r.y0 - by, .x1 = r.x1 + by, .y1 = r.y1 + by };
    }

    pub fn width(r: Rect) f32 {
        return r.x1 - r.x0;
    }

    pub fn height(r: Rect) f32 {
        return r.y1 - r.y0;
    }

    pub fn center(r: Rect) Point {
        return .{ .x = (r.x0 + r.x1) / 2, .y = (r.y0 + r.y1) / 2 };
    }
};

pub const Size = struct { w: f32 = 0, h: f32 = 0 };

/// Where a map view looks: the world point at its centre and pixels per metre.
pub const Camera = struct {
    x: f32 = 0,
    y: f32 = 0,
    zoom: f32 = 1,

    pub const min_zoom: f32 = 0.22;
    pub const max_zoom: f32 = 9.0;

    pub fn toScreen(cam: Camera, size: Size, p: Point) Point {
        return .{ .x = (p.x - cam.x) * cam.zoom + size.w / 2, .y = (p.y - cam.y) * cam.zoom + size.h / 2 };
    }

    pub fn toWorld(cam: Camera, size: Size, p: Point) Point {
        return .{ .x = (p.x - size.w / 2) / cam.zoom + cam.x, .y = (p.y - size.h / 2) / cam.zoom + cam.y };
    }

    pub fn viewport(cam: Camera, size: Size) Rect {
        const hw = size.w / 2 / cam.zoom;
        const hh = size.h / 2 / cam.zoom;
        return .{ .x0 = cam.x - hw, .y0 = cam.y - hh, .x1 = cam.x + hw, .y1 = cam.y + hh };
    }

    /// Zooms to `zoom` keeping the world point under screen point `anchor` fixed.
    pub fn zoomedAbout(cam: Camera, size: Size, anchor: Point, zoom: f32) Camera {
        const z = std.math.clamp(zoom, min_zoom, max_zoom);
        const world = cam.toWorld(size, anchor);
        return .{
            .x = world.x - (anchor.x - size.w / 2) / z,
            .y = world.y - (anchor.y - size.h / 2) / z,
            .zoom = z,
        };
    }

    /// Keeps the whole view inside the mapped area, so nobody pans or zooms into blank land.
    /// With no size yet (a view not laid out), only the zoom range applies.
    pub fn clamped(cam: Camera, bounds: Rect, size: Size) Camera {
        const fit = @max(size.w / bounds.width(), size.h / bounds.height());
        const zoom = std.math.clamp(cam.zoom, @min(max_zoom, @max(min_zoom, fit)), max_zoom);
        const hw = @min(size.w / 2 / zoom, bounds.width() / 2);
        const hh = @min(size.h / 2 / zoom, bounds.height() / 2);
        return .{
            .x = std.math.clamp(cam.x, bounds.x0 + hw, bounds.x1 - hw),
            .y = std.math.clamp(cam.y, bounds.y0 + hh, bounds.y1 - hh),
            .zoom = zoom,
        };
    }
};

test "zoom keeps the anchor still" {
    const size: Size = .{ .w = 800, .h = 600 };
    const cam: Camera = .{ .x = 10, .y = -20, .zoom = 1 };
    const anchor: Point = .{ .x = 650, .y = 120 };
    const before = cam.toWorld(size, anchor);
    const after = cam.zoomedAbout(size, anchor, 2.5).toWorld(size, anchor);
    try std.testing.expectApproxEqAbs(before.x, after.x, 0.001);
    try std.testing.expectApproxEqAbs(before.y, after.y, 0.001);
}

test "the view never leaves the mapped area" {
    const bounds: Rect = .{ .x0 = -800, .y0 = -800, .x1 = 800, .y1 = 800 };
    const size: Size = .{ .w = 800, .h = 400 };
    const cam = (Camera{ .x = 5000, .y = -5000, .zoom = 0.01 }).clamped(bounds, size);
    try std.testing.expectEqual(0.5, cam.zoom);
    const view = cam.viewport(size);
    try std.testing.expect(view.x0 >= bounds.x0 and view.x1 <= bounds.x1 and view.y0 >= bounds.y0 and view.y1 <= bounds.y1);
}
