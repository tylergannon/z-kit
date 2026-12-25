//! Mapbox Vector Tile v2. All slices, including strings, live until Tile.deinit.
//! Paths preserve winding and buffered coordinates outside the tile extent.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Arena = std.heap.ArenaAllocator;
const Bytes = []const u8;
pub const max_bytes = 8 * 1024 * 1024;

pub const Tile = struct {
    layers: []const Layer,
    arena: Arena,
    raw: Bytes,

    pub fn deinit(self: *Tile) void {
        self.arena.child_allocator.free(self.raw);
        self.arena.deinit();
        self.* = undefined;
    }

    /// Payload plus arena capacity, for byte-budgeted decoded caches.
    pub fn byteSize(self: *const Tile) usize {
        return self.raw.len + self.arena.queryCapacity();
    }

    pub fn layer(self: *const Tile, key: Bytes) ?Layer {
        for (self.layers) |l| if (std.mem.eql(u8, key, l.name)) return l;
        return null;
    }
};

pub const Layer = struct {
    name: Bytes,
    extent: u32,
    features: []const Feature,
};

pub const Point = struct { x: i32, y: i32 };
pub const Kind = enum { point, linestring, polygon };
pub const Value = union(enum) {
    string: Bytes,
    signed: i64,
    unsigned: u64,
    float: f64,
    boolean: bool,
};
const Dictionary = struct { keys: []Bytes, values: []Value };
const Tag = struct { key: u32, value: u32 };

pub const Feature = struct {
    id: u64,
    kind: Kind,
    /// Each path is a point set, a line or an implicitly closed ring.
    paths: []const []const Point,
    tags: []const Tag,
    dictionary: *const Dictionary,

    pub fn get(self: Feature, key: Bytes) ?Value {
        for (self.tags) |tag| {
            if (std.mem.eql(u8, self.dictionary.keys[tag.key], key)) return self.dictionary.values[tag.value];
        }
        return null;
    }

    pub fn str(self: Feature, key: Bytes) Bytes {
        return switch (self.get(key) orelse return "") {
            .string => |s| s,
            else => "",
        };
    }

    pub fn number(self: Feature, key: Bytes) ?f64 {
        return switch (self.get(key) orelse return null) {
            .signed => |v| @floatFromInt(v),
            .unsigned => |v| @floatFromInt(v),
            .float => |v| v,
            .boolean => |v| @floatFromInt(@intFromBool(v)),
            .string => null,
        };
    }

    pub fn name(self: Feature) Bytes {
        for ([_]Bytes{ "name:en", "name:latin", "name" }) |key| {
            const s = self.str(key);
            if (s.len != 0) return s;
        }
        return "";
    }
};

/// Protobuf cursor. Unrecognized fields are skipped by wire type.
const Proto = struct {
    data: Bytes,

    fn take(p: *Proto, n: usize) !Bytes {
        if (n > p.data.len) return error.Truncated;
        const s = p.data[0..n];
        p.data = p.data[n..];
        return s;
    }

    fn uint(p: *Proto) !u64 {
        var v: u64 = 0;
        var shift: u6 = 0;
        while (p.data.len != 0) {
            const b = p.data[0];
            p.data = p.data[1..];
            if (shift == 63 and b > 1) return error.InvalidVarint;
            v |= @as(u64, b & 127) << shift;
            if (b < 128) return v;
            shift += 7;
        }
        return error.Truncated;
    }

    fn uint32(p: *Proto) !u32 {
        return std.math.cast(u32, try p.uint()) orelse error.InvalidVarint;
    }

    fn field(p: *Proto) !?u32 {
        if (p.data.len == 0) return null;
        const key = try p.uint32();
        if (key < 8) return error.InvalidField;
        return key;
    }

    fn bytes(p: *Proto) !Bytes {
        return p.take(try p.uint32());
    }

    fn string(p: *Proto) !Bytes {
        const s = try p.bytes();
        if (!std.unicode.utf8ValidateSlice(s) or std.mem.findScalar(u8, s, 0) != null) return error.InvalidString;
        return s;
    }

    fn skip(p: *Proto, key: u32) !void {
        switch (key & 7) {
            0 => _ = try p.uint(),
            1 => _ = try p.take(8),
            2 => _ = try p.bytes(),
            5 => _ = try p.take(4),
            else => return error.InvalidField,
        }
    }

    fn delta(p: *Proto) !i32 {
        const n = try p.uint32();
        return @bitCast((n >> 1) ^ (0 -% (n & 1)));
    }
};

fn parseValue(data: Bytes) !Value {
    var p = Proto{ .data = data };
    var value: ?Value = null;
    while (try p.field()) |key| {
        const v: Value = switch (key) {
            10 => .{ .string = try p.string() },
            21 => .{ .float = @as(f32, @bitCast(std.mem.readInt(u32, (try p.take(4))[0..4], .little))) },
            25 => .{ .float = @bitCast(std.mem.readInt(u64, (try p.take(8))[0..8], .little)) },
            32 => .{ .signed = @bitCast(try p.uint()) },
            40 => .{ .unsigned = try p.uint() },
            48 => blk: {
                const n = try p.uint();
                break :blk .{ .signed = @bitCast((n >> 1) ^ (0 -% (n & 1))) };
            },
            56 => .{ .boolean = try p.uint() != 0 },
            else => {
                try p.skip(key);
                continue;
            },
        };
        if (value != null or (v == .float and !std.math.isFinite(v.float))) return error.InvalidValue;
        value = v;
    }
    return value orelse error.InvalidValue;
}

// Reuse scratch space across all features. Allocate only the exact decoded
// lengths in the result arena, never a size derived from an unchecked count.
const Scratch = struct {
    gpa: Allocator,
    points: std.ArrayList(Point) = .empty,
    ends: std.ArrayList(usize) = .empty,
    tags: std.ArrayList(Tag) = .empty,

    fn deinit(s: *Scratch) void {
        s.points.deinit(s.gpa);
        s.ends.deinit(s.gpa);
        s.tags.deinit(s.gpa);
    }

    fn geometry(s: *Scratch, a: Allocator, kind: Kind, data: Bytes) ![]const []const Point {
        s.points.clearRetainingCapacity();
        s.ends.clearRetainingCapacity();
        var p = Proto{ .data = data };
        var cursor = Point{ .x = 0, .y = 0 };
        if (data.len == 0) return error.InvalidGeometry;
        while (p.data.len != 0) {
            const move = try p.uint32();
            if (move & 7 != 1 or move < 9 or (kind != .point and move != 9)) return error.InvalidGeometry;
            try s.readPoints(&p, &cursor, move >> 3);
            if (kind != .point) {
                const line = try p.uint32();
                const minimum: u32 = if (kind == .polygon) 2 else 1;
                if (line & 7 != 2 or line >> 3 < minimum) return error.InvalidGeometry;
                try s.readPoints(&p, &cursor, line >> 3);
                if (kind == .polygon and try p.uint32() != 15) return error.InvalidGeometry;
            }
            try s.ends.append(s.gpa, s.points.items.len);
        }
        const points = try a.dupe(Point, s.points.items);
        const paths = try a.alloc([]const Point, s.ends.items.len);
        var start: usize = 0;
        for (s.ends.items, paths) |end, *path| {
            path.* = points[start..end];
            start = end;
        }
        return paths;
    }

    fn readPoints(s: *Scratch, p: *Proto, cursor: *Point, n: u32) !void {
        if (n > p.data.len / 2 or n > 1_000_000 - s.points.items.len) return error.InvalidGeometry;
        try s.points.ensureUnusedCapacity(s.gpa, n);
        for (0..n) |_| {
            cursor.x = try std.math.add(i32, cursor.x, try p.delta());
            cursor.y = try std.math.add(i32, cursor.y, try p.delta());
            s.points.appendAssumeCapacity(cursor.*);
        }
    }

    fn feature(s: *Scratch, a: Allocator, dict: *const Dictionary, data: Bytes) !Feature {
        var p = Proto{ .data = data };
        var id: u64 = 0;
        var kind: ?Kind = null;
        var geom: Bytes = "";
        s.tags.clearRetainingCapacity();
        while (try p.field()) |key| switch (key) {
            8 => id = try p.uint(),
            18 => {
                var t = Proto{ .data = try p.bytes() };
                while (t.data.len != 0) {
                    const k = try t.uint32();
                    const v = try t.uint32();
                    if (k >= dict.keys.len or v >= dict.values.len or s.tags.items.len >= 4096) return error.InvalidTag;
                    try s.tags.append(s.gpa, .{ .key = k, .value = v });
                }
            },
            24 => kind = switch (try p.uint()) {
                1 => .point,
                2 => .linestring,
                3 => .polygon,
                else => return error.InvalidGeometry,
            },
            34 => geom = try p.bytes(),
            else => try p.skip(key),
        };
        const k = kind orelse return error.InvalidGeometry;
        return .{
            .id = id,
            .kind = k,
            .paths = try s.geometry(a, k, geom),
            .tags = try a.dupe(Tag, s.tags.items),
            .dictionary = dict,
        };
    }
};

fn parseLayer(arena: *Arena, scratch: *Scratch, data: Bytes) !Layer {
    const a = arena.allocator();
    var p = Proto{ .data = data };
    var layer_name: Bytes = "";
    var extent: u32 = 4096;
    var version: u32 = 1;
    var keys: usize = 0;
    var values: usize = 0;
    var features: usize = 0;
    while (try p.field()) |key| {
        switch (key) {
            10 => {
                layer_name = try p.string();
                continue;
            },
            18 => features += 1,
            26 => keys += 1,
            34 => values += 1,
            40 => {
                extent = try p.uint32();
                continue;
            },
            120 => {
                version = try p.uint32();
                continue;
            },
            else => {},
        }
        try p.skip(key);
    }
    if (extent == 0 or layer_name.len == 0 or version < 1 or version > 2) return error.InvalidLayer;
    if (features > 100_000 or keys > 65_536 or values > 500_000) return error.TileTooLarge;
    const dict = try a.create(Dictionary);
    dict.* = .{ .keys = try a.alloc(Bytes, keys), .values = try a.alloc(Value, values) };
    const result = try a.alloc(Feature, features);
    // Keys and values can appear after all features.
    p.data = data;
    var ki: usize = 0;
    var vi: usize = 0;
    while (try p.field()) |key| switch (key) {
        26 => {
            dict.keys[ki] = try p.string();
            ki += 1;
        },
        34 => {
            dict.values[vi] = try parseValue(try p.bytes());
            vi += 1;
        },
        else => try p.skip(key),
    };
    p.data = data;
    var fi: usize = 0;
    while (try p.field()) |key| switch (key) {
        18 => {
            if (fi % 1024 == 0 and arena.queryCapacity() > 64 * 1024 * 1024) return error.TileTooLarge;
            result[fi] = try scratch.feature(a, dict, try p.bytes());
            fi += 1;
        },
        else => try p.skip(key),
    };
    return .{ .name = layer_name, .extent = extent, .features = result };
}

fn unpack(gpa: Allocator, data: Bytes) !Bytes {
    if (data.len > max_bytes) return error.TileTooLarge;
    if (!std.mem.startsWith(u8, data, "\x1f\x8b")) return gpa.dupe(u8, data);
    var input = std.Io.Reader.fixed(data);
    var d = std.compress.flate.Decompress.init(&input, .gzip, &.{});
    const raw = try d.reader.allocRemaining(gpa, .limited(max_bytes));
    errdefer gpa.free(raw);
    const footer = d.container_metadata.gzip;
    if (input.bufferedLen() != 0 or footer.count != raw.len or footer.crc != std.hash.crc.@"CRC-32/ISO-HDLC".hash(raw)) return error.InvalidGzip;
    return raw;
}

/// The caller can discard the source bytes immediately on return.
pub fn decode(gpa: Allocator, data: Bytes) !Tile {
    const raw = try unpack(gpa, data);
    errdefer gpa.free(raw);
    var arena = Arena.init(gpa);
    errdefer arena.deinit();
    var scratch = Scratch{ .gpa = gpa };
    defer scratch.deinit();
    var layers: std.ArrayList(Layer) = .empty;
    var p = Proto{ .data = raw };
    while (try p.field()) |key| switch (key) {
        26 => {
            if (layers.items.len >= 256 or arena.queryCapacity() > 64 * 1024 * 1024) return error.TileTooLarge;
            const l = try parseLayer(&arena, &scratch, try p.bytes());
            try layers.append(arena.allocator(), l);
        },
        else => try p.skip(key),
    };
    if (layers.items.len == 0 and raw.len != 0) return error.InvalidTile;
    return .{ .layers = layers.items, .arena = arena, .raw = raw };
}

const testing = std.testing;
test "OpenFreeMap gzip and raw captures" {
    inline for (.{ "world", "tokyo", "paris", "portland" }) |city| {
        var tile = try decode(testing.allocator, @embedFile(city ++ ".pbf"));
        defer tile.deinit();
        try testing.expect(tile.layer("water") != null);
        try testing.expect(tile.layer("place") != null);
        var raw = try decode(testing.allocator, tile.raw);
        defer raw.deinit();
        try testing.expectEqual(tile.layers.len, raw.layers.len);
    }
}

test "real geometry and OpenMapTiles names, ranks, heights, street classes" {
    var tile = try decode(testing.allocator, @embedFile("tokyo.pbf"));
    defer tile.deinit();
    const poi = tile.layer("poi").?;
    try testing.expectEqual(4096, poi.extent);
    try testing.expectEqual(6364, poi.features.len);
    var bilingual: usize = 0;
    var latin: usize = 0;
    for (poi.features) |f| {
        try testing.expect(f.kind == .point and f.paths[0].len > 0);
        try testing.expect(f.number("rank") != null);
        const en = f.str("name:en");
        if (en.len != 0) {
            try testing.expectEqualStrings(en, f.name());
            if (!std.mem.eql(u8, en, f.str("name"))) bilingual += 1;
        } else if (f.str("name:latin").len > 0) {
            try testing.expectEqualStrings(f.str("name:latin"), f.name());
            latin += 1;
        }
    }
    try testing.expect(bilingual > 0 and latin > 0);
    var lines: usize = 0;
    for (tile.layer("transportation").?.features) |f| {
        if (f.kind == .linestring and f.str("class").len != 0 and f.number("oneway") != null) lines += 1;
    }
    try testing.expect(lines > 0);
    const building = tile.layer("building").?.features[0];
    try testing.expectEqual(Kind.polygon, building.kind);
    try testing.expect(building.paths[0].len >= 3);
    try testing.expect(building.number("render_height") != null);
}

const sample = "\x1a\x15\x0a\x01x\x12\x07\x18\x01\x22\x03\x09\x01\x02\x28\x80\x20\x78\x02\x30\x01\x38\x02";

fn decodeSmall(gpa: Allocator) !void {
    var tile = try decode(gpa, sample);
    defer tile.deinit();
    try testing.expectEqual(Point{ .x = -1, .y = 1 }, tile.layers[0].features[0].paths[0][0]);
}

test "allocation failure and malformed protobuf cleanup" {
    try testing.checkAllAllocationFailures(testing.allocator, decodeSmall, .{});
    try testing.expectError(error.InvalidVarint, decode(testing.allocator, "\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff"));
    try testing.expectError(error.Truncated, decode(testing.allocator, "\x1a\x08\x0a"));
    try testing.expectError(error.InvalidGeometry, decode(testing.allocator, sample[0..11] ++ "\x0a" ++ sample[12..]));
}
