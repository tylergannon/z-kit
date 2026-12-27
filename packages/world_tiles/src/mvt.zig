//! Mapbox Vector Tile v2. All slices, including strings, live until Tile.deinit.
//! Paths preserve winding and buffered coordinates outside the tile extent.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Bytes = []const u8;
pub const max_bytes = 8 * 1024 * 1024;

pub const Tile = struct {
    layers: []const Layer,
    gpa: Allocator,
    refs: *std.atomic.Value(usize),

    /// Each retained read-only handle must be deinitialized independently.
    pub fn retain(self: Tile) Tile {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn deinit(self: *Tile) void {
        if (self.refs.fetchSub(1, .acq_rel) == 1) {
            for (self.layers) |l| self.gpa.free(l.storage);
            self.gpa.free(self.layers);
            self.gpa.destroy(self.refs);
        }
        self.* = undefined;
    }

    /// Allocated payload bytes for decoded cache accounting.
    pub fn byteSize(self: *const Tile) usize {
        var size = self.layers.len * @sizeOf(Layer) + @sizeOf(usize);
        for (self.layers) |l| size += l.storage.len;
        return size;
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
    storage: []align(8) const u8,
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
const Dictionary = struct { keys: []const Bytes, values: []const Value };
const Tag = packed struct(u32) { key: u13, value: u19 };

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

// Keep offsets while scratch arrays may move. Once their sizes are known
// each layer gets one allocation, with no retained protobuf or spare capacity.
const Record = struct {
    id: u64,
    kind: Kind,
    path_end: usize,
    tag_end: usize,
};
const Scratch = struct {
    gpa: Allocator,
    points: std.ArrayList(Point) = .empty,
    ends: std.ArrayList(usize) = .empty,
    tags: std.ArrayList(Tag) = .empty,
    records: std.ArrayList(Record) = .empty,
    keys: std.ArrayList(Bytes) = .empty,
    values: std.ArrayList(Value) = .empty,
    // Source dictionary index -> dense retained value index.
    indices: std.ArrayList(?u32) = .empty,

    fn deinit(s: *Scratch) void {
        s.points.deinit(s.gpa);
        s.ends.deinit(s.gpa);
        s.tags.deinit(s.gpa);
        s.records.deinit(s.gpa);
        s.keys.deinit(s.gpa);
        s.values.deinit(s.gpa);
        s.indices.deinit(s.gpa);
    }

    fn reset(s: *Scratch) void {
        s.points.clearRetainingCapacity();
        s.ends.clearRetainingCapacity();
        s.tags.clearRetainingCapacity();
        s.records.clearRetainingCapacity();
        s.keys.clearRetainingCapacity();
        s.values.clearRetainingCapacity();
        s.indices.clearRetainingCapacity();
    }

    fn geometry(s: *Scratch, kind: Kind, data: Bytes) !void {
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

    fn feature(s: *Scratch, data: Bytes) !void {
        var p = Proto{ .data = data };
        var id: u64 = 0;
        var kind: ?Kind = null;
        var geom: Bytes = "";
        const tag_start = s.tags.items.len;
        while (try p.field()) |key| switch (key) {
            8 => id = try p.uint(),
            18 => {
                var t = Proto{ .data = try p.bytes() };
                while (t.data.len != 0) {
                    const k = try t.uint32();
                    const v = try t.uint32();
                    if (k >= s.keys.items.len or v >= s.indices.items.len or s.tags.items.len - tag_start >= 4096) return error.InvalidTag;
                    if (s.keys.items[k].len == 0) continue;
                    if (s.indices.items[v] == null) {
                        s.indices.items[v] = @intCast(s.values.items.len);
                        _ = try s.values.addOne(s.gpa);
                    }
                    try s.tags.append(s.gpa, .{ .key = @intCast(k), .value = @intCast(s.indices.items[v].?) });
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
        try s.geometry(k, geom);
        try s.records.append(s.gpa, .{ .id = id, .kind = k, .path_end = s.ends.items.len, .tag_end = s.tags.items.len });
    }

    fn finish(s: *Scratch, layer_name: Bytes, extent: u32, budget: usize) !Layer {
        var size = @sizeOf(Dictionary) + layer_name.len;
        size += s.records.items.len * @sizeOf(Feature) + s.ends.items.len * @sizeOf([]const Point);
        size += s.keys.items.len * @sizeOf(Bytes) + s.values.items.len * @sizeOf(Value);
        size += s.points.items.len * @sizeOf(Point) + s.tags.items.len * @sizeOf(Tag);
        for (s.keys.items) |key| size += key.len;
        for (s.values.items) |value| {
            if (value == .string) size += value.string.len;
        }
        if (size > budget) return error.TileTooLarge;
        const storage = try s.gpa.alignedAlloc(u8, .@"8", size);
        errdefer s.gpa.free(storage);
        var buffer = std.heap.FixedBufferAllocator.init(storage);
        const a = buffer.allocator();
        // Allocate in descending alignment so no inter-array padding is needed.
        const dict = try a.create(Dictionary);
        const features = try a.alloc(Feature, s.records.items.len);
        const paths = try a.alloc([]const Point, s.ends.items.len);
        const keys = try a.alloc(Bytes, s.keys.items.len);
        const values = try a.dupe(Value, s.values.items);
        dict.* = .{ .keys = keys, .values = values };
        const points = try a.dupe(Point, s.points.items);
        const tags = try a.dupe(Tag, s.tags.items);
        for (keys, s.keys.items) |*key, src| key.* = try a.dupe(u8, src);
        for (values) |*value| {
            if (value.* == .string) value.string = try a.dupe(u8, value.string);
        }
        var start: usize = 0;
        for (s.ends.items, paths) |end, *path| {
            path.* = points[start..end];
            start = end;
        }
        var first_path: usize = 0;
        var first_tag: usize = 0;
        for (features, s.records.items) |*f, r| {
            f.* = .{
                .id = r.id,
                .kind = r.kind,
                .paths = paths[first_path..r.path_end],
                .tags = tags[first_tag..r.tag_end],
                .dictionary = dict,
            };
            first_path = r.path_end;
            first_tag = r.tag_end;
        }
        return .{ .name = try a.dupe(u8, layer_name), .extent = extent, .features = features, .storage = storage };
    }
};

fn keepKey(key: Bytes, language: ?Bytes) bool {
    const lang = language orelse return true;
    if (!std.mem.startsWith(u8, key, "name:")) return true;
    return std.mem.eql(u8, key, "name:latin") or std.mem.eql(u8, key, "name:en") or std.mem.eql(u8, key[5..], lang);
}

fn parseLayer(s: *Scratch, data: Bytes, language: ?Bytes, budget: usize) !Layer {
    s.reset();
    var p = Proto{ .data = data };
    var layer_name: Bytes = "";
    var extent: u32 = 4096;
    var version: u32 = 1;
    var values: usize = 0;
    var features: usize = 0;
    while (try p.field()) |key| switch (key) {
        10 => layer_name = try p.string(),
        18 => {
            _ = try p.bytes();
            features += 1;
        },
        26 => {
            if (s.keys.items.len >= 8192) return error.TileTooLarge;
            const k = try p.string();
            try s.keys.append(s.gpa, if (keepKey(k, language)) k else "");
        },
        34 => {
            _ = try p.bytes();
            values += 1;
        },
        40 => extent = try p.uint32(),
        120 => version = try p.uint32(),
        else => try p.skip(key),
    };
    if (extent == 0 or layer_name.len == 0 or version < 1 or version > 2) return error.InvalidLayer;
    if (features > 100_000 or values > 500_000) return error.TileTooLarge;
    try s.records.ensureTotalCapacity(s.gpa, features);
    try s.indices.resize(s.gpa, values);
    @memset(s.indices.items, null);
    p.data = data;
    while (try p.field()) |key| switch (key) {
        18 => try s.feature(try p.bytes()),
        else => try p.skip(key),
    };
    // The source table may contain hundreds of translations per place.
    // Materialize a value once, only if a retained key refers to it.
    p.data = data;
    var vi: usize = 0;
    while (try p.field()) |key| switch (key) {
        34 => {
            const bytes = try p.bytes();
            if (s.indices.items[vi]) |index| s.values.items[index] = try parseValue(bytes);
            vi += 1;
        },
        else => try p.skip(key),
    };
    return s.finish(layer_name, extent, budget);
}

fn unpack(gpa: Allocator, data: Bytes) !Bytes {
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
    return decodeForMap(gpa, data, null);
}

/// With a language code such as "fr", keep that translation plus local,
/// English and Latin names. Null preserves every language.
pub fn decodeForMap(gpa: Allocator, data: Bytes, language: ?Bytes) !Tile {
    if (data.len > max_bytes) return error.TileTooLarge;
    const gzip = std.mem.startsWith(u8, data, "\x1f\x8b");
    const raw = if (gzip) try unpack(gpa, data) else data;
    defer if (gzip) gpa.free(raw);
    var scratch = Scratch{ .gpa = gpa };
    defer scratch.deinit();
    var layers: std.ArrayList(Layer) = .empty;
    errdefer {
        for (layers.items) |l| gpa.free(l.storage);
        layers.deinit(gpa);
    }
    var budget: usize = 64 * 1024 * 1024;
    var p = Proto{ .data = raw };
    while (try p.field()) |key| switch (key) {
        26 => {
            if (layers.items.len >= 256) return error.TileTooLarge;
            try layers.ensureUnusedCapacity(gpa, 1);
            const l = try parseLayer(&scratch, try p.bytes(), language, budget);
            layers.appendAssumeCapacity(l);
            budget -= l.storage.len;
        },
        else => try p.skip(key),
    };
    if (layers.items.len == 0 and raw.len != 0) return error.InvalidTile;
    const refs = try gpa.create(std.atomic.Value(usize));
    errdefer gpa.destroy(refs);
    refs.* = .init(1);
    return .{ .layers = try layers.toOwnedSlice(gpa), .gpa = gpa, .refs = refs };
}

const tile_fixtures = @import("tile_fixtures");
const testing = std.testing;
test "OpenFreeMap gzip and raw captures" {
    inline for (.{ "world", "tokyo", "paris", "portland" }) |city| {
        var tile = try decode(testing.allocator, tile_fixtures.bytes(city ++ ".pbf"));
        defer tile.deinit();
        try testing.expect(tile.layer("water") != null);
        try testing.expect(tile.layer("place") != null);
        const bytes = try unpack(testing.allocator, tile_fixtures.bytes(city ++ ".pbf"));
        defer testing.allocator.free(bytes);
        var raw = try decodeForMap(testing.allocator, bytes, "fr");
        defer raw.deinit();
        try testing.expectEqual(tile.layers.len, raw.layers.len);
        try testing.expect(raw.byteSize() < 2 * 1024 * 1024);
        for (tile.layers, raw.layers) |all, compact| {
            try testing.expectEqualStrings(all.name, compact.name);
            try testing.expectEqual(all.features.len, compact.features.len);
            for (all.features, compact.features) |f, g| {
                try testing.expectEqual(f.id, g.id);
                try testing.expectEqual(f.kind, g.kind);
                try testing.expectEqual(f.paths.len, g.paths.len);
                for (f.paths, g.paths) |a, b| try testing.expectEqualSlices(Point, a, b);
                try testing.expectEqualStrings(f.name(), g.name());
                try testing.expectEqualStrings(f.str("name:fr"), g.str("name:fr"));
                try testing.expectEqualStrings(f.str("class"), g.str("class"));
                try testing.expectEqual(f.number("rank"), g.number("rank"));
            }
        }
    }
}

test "real geometry and OpenMapTiles names, ranks, heights, street classes" {
    var tile = try decode(testing.allocator, tile_fixtures.bytes("tokyo.pbf"));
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

test "reject corrupted gzip CRC and truncated geometry" {
    const bytes = try testing.allocator.dupe(u8, tile_fixtures.bytes("portland.pbf"));
    defer testing.allocator.free(bytes);
    bytes[bytes.len - 8] ^= 1;
    try testing.expectError(error.InvalidGzip, decode(testing.allocator, bytes));
    try testing.expectError(error.InvalidGeometry, decode(testing.allocator, sample[0..11] ++ "\x19" ++ sample[12..]));
}

test "protobuf values and multipart polygon cursor" {
    try testing.expectEqual(@as(i64, -2), (try parseValue("\x30\x03")).signed);
    try testing.expectEqual(@as(i64, 3), (try parseValue("\x20\x03")).signed);
    try testing.expectEqual(@as(u64, 150), (try parseValue("\x28\x96\x01")).unsigned);
    try testing.expect((try parseValue("\x38\x01")).boolean);
    try testing.expectEqual(1.0, (try parseValue("\x15\x00\x00\x80\x3f")).float);
    try testing.expectEqual(1.0, (try parseValue("\x19\x00\x00\x00\x00\x00\x00\xf0\x3f")).float);
    var s = Scratch{ .gpa = testing.allocator };
    defer s.deinit();
    const ring = "\x09\x02\x02\x12\x04\x00\x00\x04\x0f";
    try s.geometry(.polygon, ring ++ ring);
    try testing.expectEqualSlices(usize, &.{ 3, 6 }, s.ends.items);
    try testing.expectEqual(Point{ .x = 4, .y = 4 }, s.points.items[3]);
}
