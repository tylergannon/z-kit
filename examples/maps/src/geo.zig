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

/// The planet, laid out in the same units as the bundled Portland map: Web
/// Mercator, shifted so Portland's centre is the origin and scaled so one unit
/// is one ground metre there. x runs east, y south. Portland's own data needs no
/// conversion (it is within half a metre across the bundled area), and the rest
/// of the world is reached with 64-bit positions.
pub const World = struct {
    lat0: f64,
    lon0: f64,
    /// Units per Mercator metre: the cosine of Portland's latitude.
    k: f64,
    /// Portland's Mercator northing, in Mercator metres.
    my0: f64,

    pub const radius = 6378137.0;
    pub const min_level = 2.0;
    pub const max_level = 19.0;
    /// Web Mercator ends here, north and south.
    pub const max_lat = 85.0511287798066;

    pub const LatLon = struct { lat: f64, lon: f64 };
    pub const Spot = struct { x: f64, y: f64 };

    pub fn init(lat0: f64, lon0: f64) World {
        const k = @cos(std.math.degreesToRadians(lat0));
        return .{ .lat0 = lat0, .lon0 = lon0, .k = k, .my0 = northing(lat0) };
    }

    /// Mercator metres north of the equator.
    fn northing(lat: f64) f64 {
        const r = std.math.degreesToRadians(std.math.clamp(lat, -max_lat, max_lat));
        return radius * @log(@tan(std.math.pi / 4.0 + r / 2));
    }

    /// Once round the planet, in world units.
    pub fn width(w: World) f64 {
        return 2 * std.math.pi * radius * w.k;
    }

    /// The west edge (longitude -180) and the north edge of the Mercator square.
    pub fn left(w: World) f64 {
        return std.math.degreesToRadians(-180.0 - w.lon0) * radius * w.k;
    }

    pub fn top(w: World) f64 {
        return (w.my0 - std.math.pi * radius) * w.k;
    }

    pub fn fromLatLon(w: World, at: LatLon) Spot {
        return .{
            .x = std.math.degreesToRadians(at.lon - w.lon0) * radius * w.k,
            .y = (w.my0 - northing(at.lat)) * w.k,
        };
    }

    pub fn latLon(w: World, at: Spot) LatLon {
        const my = w.my0 - at.y / w.k;
        const lat = std.math.radiansToDegrees(2 * std.math.atan(@exp(my / radius)) - std.math.pi / 2.0);
        var lon = w.lon0 + std.math.radiansToDegrees(at.x / (radius * w.k));
        lon = @mod(lon + 180.0, 360.0) - 180.0;
        return .{ .lat = lat, .lon = lon };
    }

    /// A spot as fractions of the Mercator square: 0,0 is its north-west corner.
    pub fn unit(w: World, at: Spot) Spot {
        return .{ .x = (at.x - w.left()) / w.width(), .y = (at.y - w.top()) / w.width() };
    }

    pub fn fromUnit(w: World, at: Spot) Spot {
        return .{ .x = at.x * w.width() + w.left(), .y = at.y * w.width() + w.top() };
    }

    /// The map zoom level as vector web maps count it (the planet is 512 pixels
    /// wide at level 0) for this many pixels per unit.
    pub fn level(w: World, zoom: f32) f64 {
        return @log2(@as(f64, zoom) * w.width() / 512.0);
    }

    pub fn zoomOf(w: World, lvl: f64) f32 {
        return @floatCast(512.0 * std.math.pow(f64, 2, lvl) / w.width());
    }

    /// Ground metres per window pixel at this latitude and zoom.
    pub fn metresPerPixel(w: World, lat: f64, zoom: f32) f64 {
        return @cos(std.math.degreesToRadians(lat)) / (w.k * @as(f64, zoom));
    }

    /// The nearest camera a view of this size may show: zoom levels 2 to 19, never
    /// past the top or bottom of the Mercator square, and wrapped round the date line.
    pub fn limit(w: World, cam: Camera, size: Size) Camera {
        const span = w.width();
        var zoom = std.math.clamp(cam.zoom, w.zoomOf(min_level), w.zoomOf(max_level));
        // A tall window never shows more than the whole square.
        if (size.h > 0) zoom = @max(zoom, @as(f32, @floatCast(size.h / span)));
        const hh = @as(f64, size.h) / 2 / zoom;
        const y0 = w.top();
        const y = if (2 * hh >= span) y0 + span / 2 else std.math.clamp(cam.y, y0 + hh, y0 + span - hh);
        const x = @mod(cam.x - w.left(), span) + w.left();
        return .{ .x = x, .y = y, .zoom = zoom };
    }

    /// `to`, moved by whole turns of the planet to the copy nearest `from`.
    pub fn nearest(w: World, from: f64, to: f64) f64 {
        const span = w.width();
        return from + @mod(to - from + span / 2, span) - span / 2;
    }
};

/// Where a map view looks: the world point at its centre and pixels per unit.
/// The centre is 64-bit so a street in Tokyo is as exact as one in Portland.
pub const Camera = struct {
    x: f64 = 0,
    y: f64 = 0,
    zoom: f32 = 1,

    pub fn toScreen(cam: Camera, size: Size, p: Point) Point {
        return cam.spotToScreen(size, .{ .x = p.x, .y = p.y });
    }

    pub fn spotToScreen(cam: Camera, size: Size, p: World.Spot) Point {
        return .{ .x = @floatCast((p.x - cam.x) * cam.zoom + size.w / 2), .y = @floatCast((p.y - cam.y) * cam.zoom + size.h / 2) };
    }

    /// For Portland's own data. Far from Portland use `toSpot`, which keeps full precision.
    pub fn toWorld(cam: Camera, size: Size, p: Point) Point {
        const at = cam.toSpot(size, p);
        return .{ .x = @floatCast(at.x), .y = @floatCast(at.y) };
    }

    pub fn toSpot(cam: Camera, size: Size, p: Point) World.Spot {
        return .{ .x = (p.x - size.w / 2) / @as(f64, cam.zoom) + cam.x, .y = (p.y - size.h / 2) / @as(f64, cam.zoom) + cam.y };
    }

    pub fn viewport(cam: Camera, size: Size) Rect {
        const hw = size.w / 2 / cam.zoom;
        const hh = size.h / 2 / cam.zoom;
        return .{ .x0 = @floatCast(cam.x - hw), .y0 = @floatCast(cam.y - hh), .x1 = @floatCast(cam.x + hw), .y1 = @floatCast(cam.y + hh) };
    }

    /// Zooms to `zoom` keeping the world point under screen point `anchor` fixed.
    pub fn zoomedAbout(cam: Camera, size: Size, anchor: Point, zoom: f32) Camera {
        const at = cam.toSpot(size, anchor);
        return .{
            .x = at.x - (anchor.x - size.w / 2) / @as(f64, zoom),
            .y = at.y - (anchor.y - size.h / 2) / @as(f64, zoom),
            .zoom = zoom,
        };
    }

    /// Slides the view by this many screen pixels (the map moves with the hand).
    pub fn panned(cam: Camera, dx: f64, dy: f64) Camera {
        return .{ .x = cam.x - dx / cam.zoom, .y = cam.y - dy / cam.zoom, .zoom = cam.zoom };
    }
};

/// A flight from one camera to another that rises, travels and comes down, so a
/// trip across an ocean shows where it is going (van Wijk and Nuij's smooth
/// zoom-and-pan path, the one web maps use for "fly to").
pub const Flight = struct {
    from: Camera,
    to: Camera,
    /// View width at each end, in world units, and the ground between them.
    wide0: f64,
    wide1: f64,
    dist: f64,
    r0: f64,
    /// Length of the path in its own measure; the flight's time follows from it.
    s: f64,

    const rho = 1.42;

    /// `to.x` should already be the copy of the target nearest `from` (`World.nearest`).
    pub fn plan(from: Camera, to: Camera, size: Size) Flight {
        const span = @max(1.0, @as(f64, @max(size.w, size.h)));
        const wide0 = span / from.zoom;
        const wide1 = span / to.zoom;
        const dist = std.math.hypot(to.x - from.x, to.y - from.y);
        var f: Flight = .{ .from = from, .to = to, .wide0 = wide0, .wide1 = wide1, .dist = dist, .r0 = 0, .s = 0 };
        if (dist * from.zoom < 0.5) {
            f.dist = 0;
            f.s = @abs(@log(wide1 / wide0)) / rho;
            return f;
        }
        const rho2 = rho * rho;
        const b0 = (wide1 * wide1 - wide0 * wide0 + rho2 * rho2 * dist * dist) / (2 * wide0 * rho2 * dist);
        const b1 = (wide1 * wide1 - wide0 * wide0 - rho2 * rho2 * dist * dist) / (2 * wide1 * rho2 * dist);
        f.r0 = @log(-b0 + @sqrt(b0 * b0 + 1));
        const r1 = @log(-b1 + @sqrt(b1 * b1 + 1));
        f.s = (r1 - f.r0) / rho;
        if (!std.math.isFinite(f.s) or f.s <= 0) {
            f.dist = 0;
            f.s = @abs(@log(wide1 / wide0)) / rho;
        }
        return f;
    }

    /// How long the flight takes: longer for a longer path, never tediously long.
    pub fn seconds(f: Flight) f32 {
        return @floatCast(std.math.clamp(f.s / 1.35, 0.3, 3.2));
    }

    /// The camera `t` of the way through, 0 to 1, easing in and out.
    pub fn at(f: Flight, t: f32) Camera {
        if (t >= 1) return f.to;
        if (t <= 0) return f.from;
        const tt: f64 = std.math.clamp(t, 0, 1);
        const eased = tt * tt * (3 - 2 * tt);
        const s = eased * f.s;
        const span = f.wide0 * f.from.zoom;
        if (f.dist == 0) {
            const dir: f64 = if (f.wide1 < f.wide0) -1 else 1;
            const w = f.wide0 * @exp(dir * rho * s);
            return .{ .x = f.from.x + (f.to.x - f.from.x) * eased, .y = f.from.y + (f.to.y - f.from.y) * eased, .zoom = @floatCast(span / w) };
        }
        const cosh0 = std.math.cosh(f.r0);
        const w = f.wide0 * cosh0 / std.math.cosh(f.r0 + rho * s);
        const u = f.wide0 * (cosh0 * std.math.tanh(f.r0 + rho * s) - std.math.sinh(f.r0)) / (rho * rho) / f.dist;
        return .{
            .x = f.from.x + (f.to.x - f.from.x) * u,
            .y = f.from.y + (f.to.y - f.from.y) * u,
            .zoom = @floatCast(span / w),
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

const portland: World = .init(45.52, -122.675);

test "the view never leaves the planet, and wraps round the date line" {
    const w = portland;
    const size: Size = .{ .w = 800, .h = 400 };
    // Far too far out and far too far north: held at level 2, top edge on the square's.
    const cam = w.limit(.{ .x = 0, .y = -1e9, .zoom = 1e-9 }, size);
    try std.testing.expectApproxEqAbs(World.min_level, w.level(cam.zoom), 1e-4);
    try std.testing.expectApproxEqAbs(w.top(), cam.y - size.h / 2 / cam.zoom, 1.0);
    // Too close: held at level 19.
    try std.testing.expectApproxEqAbs(World.max_level, w.level(w.limit(.{ .zoom = 1e6 }, size).zoom), 1e-4);
    // One and a bit turns east is the same place a bit east.
    const round = w.limit(.{ .x = w.width() + 1234, .y = 0, .zoom = 1 }, size);
    try std.testing.expectApproxEqAbs(1234, round.x, 1e-3);
    // A window taller than the level-2 world shows the whole square and no more.
    const tall = w.limit(.{ .zoom = 1e-9 }, .{ .w = 500, .h = 3000 });
    try std.testing.expectApproxEqAbs(3000, tall.zoom * w.width(), 0.01);
}

test "places on the far side of the planet land where they should, to the centimetre" {
    const w = portland;
    const tokyo: World.LatLon = .{ .lat = 35.681236, .lon = 139.767125 };
    const spot = w.fromLatLon(tokyo);
    const back = w.latLon(spot);
    try std.testing.expectApproxEqAbs(tokyo.lat, back.lat, 1e-9);
    try std.testing.expectApproxEqAbs(tokyo.lon, back.lon, 1e-9);
    const u = w.unit(spot);
    try std.testing.expectApproxEqAbs((139.767125 + 180.0) / 360.0, u.x, 1e-12);
    try std.testing.expect(u.y > 0.39 and u.y < 0.41);
    // The origin is Portland, and a unit there is a ground metre.
    const home = w.fromLatLon(.{ .lat = w.lat0, .lon = w.lon0 });
    try std.testing.expectApproxEqAbs(0, home.x, 1e-6);
    try std.testing.expectApproxEqAbs(0, home.y, 1e-6);
    try std.testing.expectApproxEqAbs(1.0, w.metresPerPixel(w.lat0, 1), 1e-9);
    // Screen positions there keep sub-pixel precision at street zoom.
    const cam: Camera = .{ .x = spot.x + 3.25, .y = spot.y, .zoom = 4 };
    try std.testing.expectApproxEqAbs(400 - 13.0, cam.spotToScreen(.{ .w = 800, .h = 600 }, spot).x, 1e-3);
    // The short way from Tokyo to Portland crosses the date line eastwards.
    try std.testing.expect(w.nearest(spot.x, 0) > spot.x);
}

test "a flight starts and ends exactly, rises in between, and a short hop does not" {
    const w = portland;
    const size: Size = .{ .w = 1200, .h = 800 };
    const tokyo = w.fromLatLon(.{ .lat = 35.68, .lon = 139.77 });
    const from: Camera = .{ .x = 0, .y = 0, .zoom = w.zoomOf(15) };
    const to: Camera = .{ .x = w.nearest(0, tokyo.x), .y = tokyo.y, .zoom = w.zoomOf(14) };
    const f: Flight = .plan(from, to, size);
    try std.testing.expectEqual(from, f.at(0));
    try std.testing.expectEqual(to, f.at(1));
    const mid = f.at(0.5);
    try std.testing.expect(w.level(mid.zoom) < 6);
    try std.testing.expect(mid.x < 0 and mid.x > to.x);
    try std.testing.expect(f.seconds() > 1.5 and f.seconds() <= 3.2);
    // Zoom falls then rises, with no jump between steps.
    var last = from.zoom;
    var i: u32 = 1;
    while (i <= 200) : (i += 1) {
        const cam = f.at(@as(f32, @floatFromInt(i)) / 200);
        try std.testing.expect(@abs(@log(cam.zoom / last)) < 0.25);
        last = cam.zoom;
    }
    // Next door: no rise worth the name, and quick.
    const hop: Flight = .plan(from, .{ .x = 200, .y = 50, .zoom = from.zoom }, size);
    try std.testing.expect(hop.at(0.5).zoom > from.zoom * 0.8);
    try std.testing.expect(hop.seconds() < 0.6);
    // A pure zoom.
    const dive: Flight = .plan(from, .{ .x = 0, .y = 0, .zoom = from.zoom * 8 }, size);
    try std.testing.expectApproxEqRel(from.zoom * @sqrt(8.0), dive.at(0.5).zoom, 0.01);
}
