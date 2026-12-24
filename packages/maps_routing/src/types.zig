const std = @import("std");
const radius_m = 6378137.0; // Same projection as the Maps fixture.

pub const Point = struct {
    x: f64, // Metres east of the projection origin.
    y: f64, // Metres south of the projection origin.

    pub fn distance(a: Point, b: Point) f64 {
        return @sqrt(a.distanceSquared(b));
    }

    pub fn distanceSquared(a: Point, b: Point) f64 {
        const x = b.x - a.x;
        const y = b.y - a.y;
        return x * x + y * y;
    }

    pub fn interpolate(a: Point, b: Point, t: f64) Point {
        return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
    }

    pub fn valid(p: Point) bool {
        return @abs(p.x) <= 2 * std.math.pi * radius_m and @abs(p.y) <= std.math.pi * radius_m;
    }
};

pub const LatLon = struct {
    lat: f64,
    lon: f64,

    pub fn valid(p: LatLon) bool {
        return @abs(p.lat) <= 90 and @abs(p.lon) <= 180;
    }
};

pub const Projection = struct {
    lat0: f64,
    lon0: f64,

    pub fn valid(p: Projection) bool {
        return @abs(p.lat0) < 90 and @abs(p.lon0) <= 180;
    }

    pub fn project(p: Projection, at: LatLon) error{InvalidCoordinate}!Point {
        if (!p.valid() or !at.valid()) return error.InvalidCoordinate;
        return .{
            .x = std.math.degreesToRadians(wrapLongitude(at.lon - p.lon0)) * radius_m * p.cosLat(),
            .y = std.math.degreesToRadians(p.lat0 - at.lat) * radius_m,
        };
    }

    pub fn latLon(p: Projection, at: Point) LatLon {
        return .{
            .lat = p.lat0 - std.math.radiansToDegrees(at.y / radius_m),
            .lon = wrapLongitude(p.lon0 + std.math.radiansToDegrees(at.x / (radius_m * p.cosLat()))),
        };
    }

    fn cosLat(p: Projection) f64 {
        return @cos(std.math.degreesToRadians(p.lat0));
    }
};

fn wrapLongitude(lon: f64) f64 {
    return @mod(lon + 180, 360) - 180;
}

pub const RoadClass = enum(u8) {
    motorway,
    trunk,
    primary,
    secondary,
    tertiary,
    minor,
    service,
    pedestrian,
    footway,
    cycleway,
    steps,
    tram,
    rail,
};

pub const Road = struct {
    points: []const Point,
    class: RoadClass = .minor,
    name: []const u8 = "",
    direction: enum { both, forward, backward } = .both,
    layer: enum { surface, bridge, tunnel } = .surface,
    greenway: bool = false,
    speed_limit_kmh: ?f64 = null,
};

pub const Mode = enum { walking, cycling, driving };

pub const Options = struct {
    mode: Mode = .walking,
    avoid_major: bool = false,
    prefer_greenways: bool = false,
};

pub fn modeBit(mode: Mode) u8 {
    return @as(u8, 1) << @as(u3, @intCast(@backingInt(mode)));
}

pub fn speedKmh(class: RoadClass, mode: Mode) f64 {
    const speeds: [@typeInfo(RoadClass).@"enum".field_names.len][3]f64 = .{
        .{ 0, 0, 85 }, // motorway
        .{ 0, 0, 60 }, // trunk
        .{ 4.8, 17, 40 }, // primary
        .{ 4.8, 18, 35 }, // secondary
        .{ 4.8, 19, 30 }, // tertiary
        .{ 4.8, 20, 27 }, // minor
        .{ 4.8, 14, 14 }, // service
        .{ 4.8, 8, 0 }, // pedestrian
        .{ 4.8, 0, 0 }, // footway
        .{ 4.8, 21, 0 }, // cycleway
        .{ 2.5, 0, 0 }, // steps
        .{ 0, 0, 0 }, // tram
        .{ 0, 0, 0 }, // rail
    };
    return speeds[@backingInt(class)][@backingInt(mode)];
}

/// The minimum cost multiplier is one, so distance divided by top speed is
/// an admissible A* heuristic even with preferences enabled.
pub fn costMultiplier(road: Road, options: Options) f64 {
    const major = switch (road.class) {
        .motorway, .trunk, .primary, .secondary => true,
        else => false,
    };
    var multiplier: f64 = 1;
    if (major and (options.avoid_major or options.mode == .cycling)) multiplier *= 1.65;
    if (options.prefer_greenways and !road.greenway and road.class != .cycleway) multiplier *= 1.3;
    return multiplier;
}
