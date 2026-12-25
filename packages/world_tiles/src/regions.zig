//! Offline area planning. Bounds include the north/west edge and exclude
//! the south/east edge. West > east crosses the antimeridian.
const std = @import("std");
const m = @import("mercator.zig");
const Coord = m.TileCoord;
const Allocator = std.mem.Allocator;

pub const max_tiles = 3000;
pub const max_bytes = 50_000_000;
pub const Bounds = struct { west: f64, south: f64, east: f64, north: f64 };
pub const Spec = struct { bounds: Bounds, min_zoom: u8, max_zoom: u8 };
pub const Estimate = struct {
    total_tiles: u32,
    estimated_bytes: u64,
    allowed: bool,
};

/// A compact, exact description even for a frame far over the download cap.
const Range = struct {
    z: u8,
    n: u32,
    x: u32,
    y: u32,
    columns: u32,
    rows: u32,

    fn count(r: Range) u32 {
        return r.columns * r.rows;
    }

    fn at(r: Range, i: u32) Coord {
        return .{ .z = r.z, .x = (r.x + i % r.columns) % r.n, .y = r.y + i / r.columns };
    }

    fn index(r: Range, c: Coord) ?u32 {
        const column = (c.x + r.n - r.x) % r.n;
        if (column >= r.columns or c.y < r.y or c.y >= r.y + r.rows) return null;
        return (c.y - r.y) * r.columns + column;
    }
};

fn snap(v: f64) f64 {
    // Undo roundoff from unprojecting an exact tile edge.
    return if (@abs(@round(v) - v) < 1e-10) @round(v) else v;
}

fn range(b: Bounds, z: u8) Range {
    const n: u32 = @as(u32, 1) << @intCast(z);
    const scale: f64 = @floatFromInt(n);
    const west = (b.west + 180) / 360;
    const east = (b.east + 180) / 360 + @as(f64, if (b.west > b.east) 1 else 0);
    const x: u32 = @intFromFloat(@floor(snap(west * scale)));
    const right: u32 = @intFromFloat(@ceil(snap(east * scale)));
    const top = m.project(.{ .lat = b.north, .lon = 0 }).y;
    const bottom = m.project(.{ .lat = b.south, .lon = 0 }).y;
    const y: u32 = @intFromFloat(@min(scale - 1, @floor(snap(top * scale))));
    const end: u32 = @intFromFloat(@ceil(snap(bottom * scale)));
    return .{ .z = z, .n = n, .x = x % n, .y = y, .columns = @min(n, @max(1, right -| x)), .rows = @max(1, end -| y) };
}

fn validate(spec: Spec) !void {
    const b = spec.bounds;
    if (!(b.west >= -180 and b.west <= 180 and b.east >= -180 and b.east <= 180 and
        b.south >= -90 and b.north <= 90 and b.south < b.north and b.south < m.max_latitude and b.north > -m.max_latitude) or
        b.west == b.east or (b.west == 180 and b.east == -180)) return error.InvalidBounds;
    if (spec.min_zoom > spec.max_zoom or spec.max_zoom > m.max_zoom) return error.InvalidZoom;
}

/// Estimate compressed payload bytes, not filesystem block usage. A planning
/// heuristic only. Actual encoded sizes vary substantially with local density.
pub fn estimate(spec: Spec) !Estimate {
    try validate(spec);
    var total: u32 = 0;
    var bytes: u64 = 0;
    var z = @min(spec.min_zoom, m.source_zoom);
    while (z <= @min(spec.max_zoom, m.source_zoom)) : (z += 1) {
        const count = range(spec.bounds, z).count();
        total += count;
        const per_tile: u64 = switch (z) {
            0...4 => 600_000,
            5...11 => 120_000,
            12, 13 => 180_000,
            else => 310_000,
        };
        bytes += count * per_tile;
    }
    return .{ .total_tiles = total, .estimated_bytes = bytes, .allowed = total <= max_tiles and bytes <= max_bytes };
}

/// Caller owns the result. Huge previews need only estimate(), never this allocation.
pub fn tiles(gpa: Allocator, spec: Spec) ![]Coord {
    const e = try estimate(spec);
    if (e.total_tiles > max_tiles) return error.TooManyTiles;
    const out = try gpa.alloc(Coord, e.total_tiles);
    var start: usize = 0;
    var z = @min(spec.min_zoom, m.source_zoom);
    while (z <= @min(spec.max_zoom, m.source_zoom)) : (z += 1) {
        const r = range(spec.bounds, z);
        for (0..r.count()) |i| out[start + i] = r.at(@intCast(i));
        start += r.count();
    }
    return out;
}

/// The same unique source ordering used by tiles(). The spec must be valid.
pub fn indexOf(spec: Spec, coord: Coord) ?usize {
    if (!coord.valid()) return null;
    const c = coord.source();
    var z = @min(spec.min_zoom, m.source_zoom);
    if (c.z < z or c.z > spec.max_zoom) return null;
    var offset: usize = 0;
    while (z < c.z) : (z += 1) offset += range(spec.bounds, z).count();
    return offset + (range(spec.bounds, z).index(c) orelse return null);
}

const t = std.testing;
test "wrapped bounds have one parent and no duplicate seam tiles" {
    const spec = Spec{ .bounds = .{ .west = 179, .east = -179, .north = 10, .south = 1 }, .min_zoom = 0, .max_zoom = 2 };
    const plan = try estimate(spec);
    try t.expectEqual(5, plan.total_tiles);
    const list = try tiles(t.allocator, spec);
    defer t.allocator.free(list);
    try t.expectEqualSlices(Coord, &.{
        .{ .z = 0, .x = 0, .y = 0 }, .{ .z = 1, .x = 1, .y = 0 }, .{ .z = 1, .x = 0, .y = 0 },
        .{ .z = 2, .x = 3, .y = 1 }, .{ .z = 2, .x = 0, .y = 1 },
    }, list);
    for (list, 0..) |c, i| try t.expectEqual(i, indexOf(spec, c).?);
    try t.expect(indexOf(spec, .{ .z = 2, .x = 1, .y = 1 }) == null);
}

test "exact boundaries, clipped world, overzoom and early limits" {
    var spec = Spec{ .bounds = .{ .west = -180, .east = 180, .south = -90, .north = 90 }, .min_zoom = 0, .max_zoom = 19 };
    const planet = try estimate(spec);
    try t.expect(!planet.allowed);
    try t.expectEqual(357913941, planet.total_tiles);
    try t.expectError(error.TooManyTiles, tiles(t.allocator, spec));
    spec.min_zoom = 15;
    const a = m.unproject(.{ .x = 14552.0 / 16384.0, .y = 6451.0 / 16384.0 });
    const b = m.unproject(.{ .x = 14553.0 / 16384.0, .y = 6452.0 / 16384.0 });
    spec.bounds = .{ .west = a.lon, .east = b.lon, .north = a.lat, .south = b.lat };
    const list = try tiles(t.allocator, spec);
    defer t.allocator.free(list);
    try t.expectEqual(1, list.len);
    try t.expectEqual(Coord{ .z = 14, .x = 14552, .y = 6451 }, list[0]);
    try t.expectEqual(0, indexOf(spec, .{ .z = 19, .x = 14552 * 32 + 31, .y = 6451 * 32 }).?);
    spec.bounds.north = std.math.nan(f64);
    try t.expectError(error.InvalidBounds, estimate(spec));
}

pub const State = enum { paused, downloading, ready, failed };
pub const Progress = struct {
    id: u64,
    generation: u64,
    total_tiles: u32,
    done_tiles: u32 = 0,
    failed_tiles: u32 = 0,
    bytes: u64 = 0,

    pub fn complete(p: Progress) bool {
        return p.done_tiles == p.total_tiles;
    }
};

pub const max_name_bytes = 160;
pub const Info = struct {
    id: u64,
    spec: Spec,
    progress: Progress,
    state: State,
    updating: bool,
    /// Unix seconds of the last fully published download, or zero.
    updated_at: i64,
    title: [max_name_bytes]u8 = @splat(0),
    title_len: usize,

    pub fn name(info: *const Info) []const u8 {
        return info.title[0..info.title_len];
    }
};

pub const DownloadOptions = struct {
    cancel: ?*const std.atomic.Value(bool) = null,
    expected_generation: ?u64 = null,
    max_tiles: u32 = max_tiles,
    /// Invoked synchronously on the calling worker, outside all store locks.
    /// The callback and its context need only live through downloadRegion.
    progress: ?*const fn (?*anyopaque, Progress) void = null,
    context: ?*anyopaque = null,
};

pub fn coordAt(spec: Spec, index: usize) Coord {
    var i = index;
    var z = @min(spec.min_zoom, m.source_zoom);
    while (z <= @min(spec.max_zoom, m.source_zoom)) : (z += 1) {
        const r = range(spec.bounds, z);
        if (i < r.count()) return r.at(@intCast(i));
        i -= r.count();
    }
    unreachable;
}

pub const SearchOptions = struct {
    region_id: ?u64 = null,
    near: ?m.LatLon = null,
    limit: usize = 20,
    cancel: ?*const std.atomic.Value(bool) = null,
};

pub const Hit = struct {
    kind: enum { place, poi, street },
    position: m.LatLon,
    title: [256]u8 = @splat(0),
    title_len: usize,

    pub fn name(hit: *const Hit) []const u8 {
        return hit.title[0..hit.title_len];
    }
};
