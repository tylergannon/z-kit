//! Reads the embedded OpenStreetMap fixture written by tools/build_fixture.py.
//!
//! Little endian. Header: "ZKMAP01\0", f64 lat0, lon0, f32 box[4], u32 counts[6]
//! (points, lines, polygons, rings, places, string bytes). Then the tables in that
//! order and the string bytes. Record shapes are the `read*` functions below.
const std = @import("std");
const geo = @import("geo.zig");
const Point = geo.Point;
const Rect = geo.Rect;

pub const RoadClass = enum(u8) { motorway, trunk, primary, secondary, tertiary, minor, service, pedestrian, footway, cycleway, steps, tram, rail };
pub const AreaClass = enum(u8) { park, grass, wood, water, building, pitch, plaza };

pub const Line = struct {
    class: RoadClass,
    tunnel: bool,
    bridge: bool,
    name: []const u8,
    points: []const Point,
    bounds: Rect,
};

pub const Area = struct {
    class: AreaClass,
    name: []const u8,
    rings: []const []const Point,
    bounds: Rect,
};

pub const Place = struct {
    osm_id: u64,
    osm_kind: enum(u8) { node, way, relation },
    at: Point,
    name: []const u8,
    street: []const u8,
    city: []const u8,
    hours: []const u8,
    cuisine: []const u8,
    website: []const u8,
    phone: []const u8,
    brand: []const u8,
    wifi: bool,
    wifi_free: bool,
    no_wifi: bool,
    outdoor: bool,
    no_outdoor: bool,
    takeaway: bool,
    wheelchair: bool,
    wheelchair_limited: bool,
    indoor: bool,
    toilets: bool,
};

/// The app holds at most this many cafés so a set of them fits in one value.
pub const max_places = 128;
pub const PlaceSet = std.StaticBitSet(max_places);

pub const Map = struct {
    arena: std.heap.ArenaAllocator,
    lat0: f64,
    lon0: f64,
    bounds: Rect,
    lines: []Line,
    areas: []Area,
    places: []Place,

    pub const embedded = @embedFile("portland.zkmap");

    pub fn load(gpa: std.mem.Allocator, bytes: []const u8) !Map {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        var r: Reader = .{ .bytes = bytes };
        if (!std.mem.eql(u8, try r.take(8), "ZKMAP01\x00")) return error.NotAMap;
        const lat0: f64 = @bitCast(try r.int(u64));
        const lon0: f64 = @bitCast(try r.int(u64));
        const bounds: Rect = .{ .x0 = try r.float(), .y0 = try r.float(), .x1 = try r.float(), .y1 = try r.float() };
        const n_points = try r.int(u32);
        const n_lines = try r.int(u32);
        const n_areas = try r.int(u32);
        const n_rings = try r.int(u32);
        const n_places = try r.int(u32);
        const n_strings = try r.int(u32);
        if (n_places > max_places) return error.TooManyPlaces;
        const strings_at = r.at + @as(usize, n_points) * 8 + @as(usize, n_lines) * 16 + @as(usize, n_areas) * 16 +
            @as(usize, n_rings) * 8 + @as(usize, n_places) * 84;
        if (strings_at + n_strings != bytes.len) return error.Truncated;
        const strings = try a.dupe(u8, bytes[strings_at..]);

        const points = try a.alloc(Point, n_points);
        for (points) |*p| p.* = .{ .x = try r.float(), .y = try r.float() };

        const lines = try a.alloc(Line, n_lines);
        for (lines) |*line| {
            const class = try r.int(u8);
            const bits = try r.int(u8);
            const name_len = try r.int(u16);
            const name_at = try r.int(u32);
            const first = try r.int(u32);
            const count = try r.int(u32);
            const pts = try slice(Point, points, first, count);
            line.* = .{
                .class = std.enums.fromInt(RoadClass, class) orelse return error.BadClass,
                .bridge = bits & 2 != 0,
                .tunnel = bits & 4 != 0,
                .name = try slice(u8, strings, name_at, name_len),
                .points = pts,
                .bounds = boundsOf(pts),
            };
        }

        const AreaHead = struct { class: AreaClass, name: []const u8, n: u16, first: u32 };
        const heads = try gpa.alloc(AreaHead, n_areas);
        defer gpa.free(heads);
        for (heads) |*head| {
            const class = try r.int(u8);
            _ = try r.int(u8);
            const name_len = try r.int(u16);
            const name_at = try r.int(u32);
            const n = try r.int(u16);
            _ = try r.int(u16);
            head.* = .{
                .class = std.enums.fromInt(AreaClass, class) orelse return error.BadClass,
                .name = try slice(u8, strings, name_at, name_len),
                .n = n,
                .first = try r.int(u32),
            };
        }
        const rings = try a.alloc([]const Point, n_rings);
        for (rings) |*ring| {
            const first = try r.int(u32);
            ring.* = try slice(Point, points, first, try r.int(u32));
        }
        const areas = try a.alloc(Area, n_areas);
        for (areas, heads) |*area, head| {
            const own = try slice([]const Point, rings, head.first, head.n);
            var box: Rect = .empty;
            for (own) |ring| for (ring) |p| box.add(p);
            area.* = .{ .class = head.class, .name = head.name, .rings = own, .bounds = box };
        }

        const places = try a.alloc(Place, n_places);
        for (places) |*place| {
            const id = try r.int(u64);
            const kind = try r.int(u8);
            _ = try r.int(u8);
            const bits = try r.int(u16);
            const at: Point = .{ .x = try r.float(), .y = try r.float() };
            var text: [8][]const u8 = undefined;
            for (&text) |*t| {
                const off = try r.int(u32);
                t.* = try slice(u8, strings, off, try r.int(u32));
            }
            place.* = .{
                .osm_id = id,
                .osm_kind = std.enums.fromInt(@FieldType(Place, "osm_kind"), kind) orelse return error.BadClass,
                .at = at,
                .name = text[0],
                .street = text[1],
                .city = text[2],
                .hours = text[3],
                .cuisine = text[4],
                .website = text[5],
                .phone = text[6],
                .brand = text[7],
                .wifi = bits & 1 != 0,
                .no_wifi = bits & 2 != 0,
                .wifi_free = bits & 4 != 0,
                .outdoor = bits & 8 != 0,
                .no_outdoor = bits & 16 != 0,
                .takeaway = bits & 32 != 0,
                .wheelchair = bits & 64 != 0,
                .wheelchair_limited = bits & 128 != 0,
                .indoor = bits & 256 != 0,
                .toilets = bits & 512 != 0,
            };
        }
        return .{ .arena = arena, .lat0 = lat0, .lon0 = lon0, .bounds = bounds, .lines = lines, .areas = areas, .places = places };
    }

    pub fn deinit(map: *Map) void {
        map.arena.deinit();
    }

    pub const LatLon = struct { lat: f64, lon: f64 };

    pub fn latLon(map: *const Map, p: Point) LatLon {
        const radius = 6378137.0;
        const lat0 = std.math.degreesToRadians(map.lat0);
        return .{
            .lat = map.lat0 - std.math.radiansToDegrees(@as(f64, p.y) / radius),
            .lon = map.lon0 + std.math.radiansToDegrees(@as(f64, p.x) / (radius * @cos(lat0))),
        };
    }
};

fn boundsOf(points: []const Point) Rect {
    var box: Rect = .empty;
    for (points) |p| box.add(p);
    return box;
}

fn slice(comptime T: type, all: []const T, first: usize, count: usize) ![]const T {
    if (first > all.len or count > all.len - first) return error.Truncated;
    return all[first..][0..count];
}

const Reader = struct {
    bytes: []const u8,
    at: usize = 0,

    fn take(r: *Reader, n: usize) ![]const u8 {
        if (r.bytes.len - r.at < n) return error.Truncated;
        defer r.at += n;
        return r.bytes[r.at..][0..n];
    }

    fn int(r: *Reader, comptime T: type) !T {
        return std.mem.readInt(T, (try r.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }

    fn float(r: *Reader) !f32 {
        return @bitCast(try r.int(u32));
    }
};

test "the embedded Portland map loads" {
    var map = try Map.load(std.testing.allocator, Map.embedded);
    defer map.deinit();
    try std.testing.expect(map.places.len >= 25);
    try std.testing.expect(map.lines.len > 500);
    for (map.places) |place| {
        try std.testing.expect(place.name.len != 0);
        try std.testing.expect(map.bounds.contains(place.at));
    }
    try std.testing.expectError(error.Truncated, Map.load(std.testing.allocator, Map.embedded[0 .. Map.embedded.len - 1]));
}
