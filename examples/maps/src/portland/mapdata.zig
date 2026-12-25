//! Reads the embedded OpenStreetMap fixture written by tools/build_fixture.py.
//!
//! Little endian. Header: "ZKMAP02\0", f64 lat0, lon0, f32 box[4], u32 counts[6]
//! (points, lines, polygons, rings, places, string bytes). Then the tables in that
//! order and the string bytes. Record shapes are the `read*` functions below.
const std = @import("std");
const geo = @import("../geo.zig");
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

pub const Category = enum(u8) {
    coffee,
    food,
    bars,
    shops,
    hotels,
    culture,
    parks,
    transit,

    pub const count = @typeInfo(Category).@"enum".field_names.len;

    pub fn label(category: Category) [:0]const u8 {
        return switch (category) {
            .coffee => "Coffee",
            .food => "Food",
            .bars => "Bars",
            .shops => "Shops",
            .hotels => "Hotels",
            .culture => "Culture",
            .parks => "Parks",
            .transit => "Transit",
        };
    }
};

/// Any combination of categories; none set means "everything".
pub const CategorySet = std.EnumSet(Category);

/// A place's permanent identity: its OpenStreetMap element. Saved places and trip
/// stops store this, never a `PlaceIndex`, so they survive a refreshed map file.
pub const PlaceKey = struct {
    kind: OsmKind,
    id: u64,

    pub const OsmKind = enum(u8) { node, way, relation };

    /// Written as OpenStreetMap's own short form: "n123", "w456", "r7".
    pub fn write(key: PlaceKey, buf: []u8) ![]u8 {
        const letter: u8 = switch (key.kind) {
            .node => 'n',
            .way => 'w',
            .relation => 'r',
        };
        return std.mem.print(buf, "{c}{d}", .{ letter, key.id });
    }

    pub fn parse(text: []const u8) ?PlaceKey {
        if (text.len < 2) return null;
        const kind: OsmKind = switch (text[0]) {
            'n' => .node,
            'w' => .way,
            'r' => .relation,
            else => return null,
        };
        return .{ .kind = kind, .id = std.fmt.parseInt(u64, text[1..], 10) catch return null };
    }
};

/// Position of a place in this loaded map. Only meaningful while the map is loaded.
pub const PlaceIndex = u16;

pub const Place = struct {
    key: PlaceKey,
    category: Category,
    /// 0 is shown from far out, 3 only close in.
    rank: u8,
    at: Point,
    name: []const u8,
    street: []const u8,
    city: []const u8,
    hours: []const u8,
    /// Cuisine for food and drink, routes or network for transit stops.
    detail: []const u8,
    website: []const u8,
    phone: []const u8,
    branch: []const u8,
    /// What it is, in words: "Restaurant", "Bookshop", "Bus stop".
    kind: []const u8,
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

/// The app holds at most this many places so a set of them fits in one value.
pub const max_places = 2048;
pub const PlaceSet = std.StaticBitSet(max_places);

pub const Map = struct {
    arena: std.heap.ArenaAllocator,
    lat0: f64,
    lon0: f64,
    /// The planet in this map's units; Portland's centre is its origin.
    world: geo.World,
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
        if (!std.mem.eql(u8, try r.take(8), "ZKMAP02\x00")) return error.NotAMap;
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
            @as(usize, n_rings) * 8 + @as(usize, n_places) * 96;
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
            const category = try r.int(u8);
            const bits = try r.int(u16);
            const at: Point = .{ .x = try r.float(), .y = try r.float() };
            const rank = try r.int(u8);
            _ = try r.take(3);
            var text: [9][]const u8 = undefined;
            for (&text) |*t| {
                const off = try r.int(u32);
                t.* = try slice(u8, strings, off, try r.int(u32));
            }
            place.* = .{
                .key = .{ .kind = std.enums.fromInt(PlaceKey.OsmKind, kind) orelse return error.BadClass, .id = id },
                .category = std.enums.fromInt(Category, category) orelse return error.BadClass,
                .rank = rank,
                .at = at,
                .name = text[0],
                .street = text[1],
                .city = text[2],
                .hours = text[3],
                .detail = text[4],
                .website = text[5],
                .phone = text[6],
                .branch = text[7],
                .kind = text[8],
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
        return .{ .arena = arena, .lat0 = lat0, .lon0 = lon0, .world = .init(lat0, lon0), .bounds = bounds, .lines = lines, .areas = areas, .places = places };
    }

    pub fn deinit(map: *Map) void {
        map.arena.deinit();
    }

    /// Where a place with this permanent identity sits in the loaded map, if it is still there.
    pub fn find(map: *const Map, key: PlaceKey) ?PlaceIndex {
        for (map.places, 0..) |place, i| {
            if (place.key.id == key.id and place.key.kind == key.kind) return @intCast(i);
        }
        return null;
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

    /// The inverse of `latLon`.
    pub fn fromLatLon(map: *const Map, at: LatLon) Point {
        const radius = 6378137.0;
        const lat0 = std.math.degreesToRadians(map.lat0);
        return .{
            .x = @floatCast(std.math.degreesToRadians(at.lon - map.lon0) * radius * @cos(lat0)),
            .y = @floatCast(std.math.degreesToRadians(map.lat0 - at.lat) * radius),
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
    try std.testing.expect(map.places.len >= 500 and map.places.len <= max_places);
    try std.testing.expectEqual(@as(?PlaceIndex, 7), map.find(map.places[7].key));
    try std.testing.expect(map.lines.len > 500);
    for (map.places) |place| {
        try std.testing.expect(place.name.len != 0);
        try std.testing.expect(map.bounds.contains(place.at));
    }
    try std.testing.expectError(error.Truncated, Map.load(std.testing.allocator, Map.embedded[0 .. Map.embedded.len - 1]));
}
