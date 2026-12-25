//! Normalized spherical Web Mercator. Screen units are logical pixels.
const std = @import("std");
const math = std.math;
pub const max_latitude = 85.0511287798066;
pub const max_zoom = 19;
pub const source_zoom = 14;
pub const tile_size = 512;

pub const LatLon = struct { lat: f64, lon: f64 };
pub const World = struct { x: f64, y: f64 };
pub const TileCoord = struct {
    z: u8,
    x: u32,
    y: u32,

    pub fn valid(self: TileCoord) bool {
        return self.z <= max_zoom and self.x < count(self.z) and self.y < count(self.z);
    }

    pub fn parent(self: TileCoord) ?TileCoord {
        if (self.z == 0) return null;
        return .{ .z = self.z - 1, .x = self.x >> 1, .y = self.y >> 1 };
    }

    pub fn source(self: TileCoord) TileCoord {
        var c = self;
        while (c.z > source_zoom) c = c.parent().?;
        return c;
    }
};

pub fn normalizeLon(lon: f64) f64 {
    return @mod(lon + 180, 360) - 180;
}

pub fn project(ll: LatLon) World {
    const phi = math.degreesToRadians(math.clamp(ll.lat, -max_latitude, max_latitude));
    return .{
        .x = (normalizeLon(ll.lon) + 180) / 360,
        .y = math.clamp((1 - math.asinh(@tan(phi)) / math.pi) / 2, 0, 1),
    };
}

pub fn unproject(w: World) LatLon {
    return .{
        .lon = @mod(w.x, 1) * 360 - 180,
        .lat = math.radiansToDegrees(math.atan(math.sinh(math.pi * (1 - 2 * math.clamp(w.y, 0, 1))))),
    };
}

pub fn worldPixels(zoom: f64) f64 {
    return tile_size * @exp2(zoom);
}

pub fn metersPerPixel(lat: f64, zoom: f64) f64 {
    const phi = math.degreesToRadians(math.clamp(lat, -max_latitude, max_latitude));
    return (2 * math.pi * 6378137.0) * @cos(phi) / worldPixels(zoom);
}

fn count(z: u8) u32 {
    return @as(u32, 1) << @intCast(z);
}

pub fn tileAt(w: World, zoom: u8) TileCoord {
    const z = @min(zoom, max_zoom);
    const n: f64 = @floatFromInt(count(z));
    return .{
        .z = z,
        .x = @intFromFloat(@min(n - 1, @mod(w.x, 1) * n)),
        .y = @intFromFloat(math.clamp(w.y * n, 0, n - 1)),
    };
}

pub const Placement = struct {
    coord: TileCoord,
    x: f64,
    y: f64,
    size: f64,

    /// The parent covers this placement even across a wrapped world seam.
    pub fn parent(self: Placement) ?Placement {
        return .{
            .coord = self.coord.parent() orelse return null,
            .x = self.x - @as(f64, @floatFromInt(self.coord.x & 1)) * self.size,
            .y = self.y - @as(f64, @floatFromInt(self.coord.y & 1)) * self.size,
            .size = self.size * 2,
        };
    }
};

/// Row major, truncated at out.len. Coordinates are canonical source tiles;
/// x may repeat across worlds, y is clipped to the poles. Overzoom enlarges
/// the source rectangle instead of scheduling duplicate child requests.
pub fn visibleTiles(center: World, zoom: f64, width: f64, height: f64, out: []Placement) []Placement {
    if (!(width > 0 and height > 0) or width > 1e9 or height > 1e9 or
        !math.isFinite(center.x) or !math.isFinite(center.y) or !math.isFinite(zoom)) return out[0..0];
    const scale = math.clamp(zoom, 0, max_zoom);
    const z: u8 = @intFromFloat(@min(source_zoom, scale));
    const n: f64 = @floatFromInt(count(z));
    const size = worldPixels(scale) / n;
    const left = @mod(center.x, 1) * n - width / (2 * size);
    const top = math.clamp(center.y, 0, 1) * n - height / (2 * size);
    var used: usize = 0;
    var y = @max(0, @floor(top));
    while (y < @min(n, top + height / size)) : (y += 1) {
        var x = @floor(left);
        while (x < left + width / size) : (x += 1) {
            if (used == out.len) return out;
            out[used] = .{
                .coord = .{ .z = z, .x = @intFromFloat(@mod(x, n)), .y = @intFromFloat(y) },
                .x = (x - left) * size,
                .y = (y - top) * size,
                .size = size,
            };
            used += 1;
        }
    }
    return out[0..used];
}

const testing = std.testing;
test "project, clip, wrap and invert through both hemispheres" {
    for ([_]f64{ -90, -72.123, 0, 35.6812, 90 }) |lat| {
        for ([_]f64{ -540, -179.999, 0, 139.7671, 180, 725 }) |lon| {
            const w = project(.{ .lat = lat, .lon = lon });
            try testing.expect(w.x >= 0 and w.x < 1 and w.y >= 0 and w.y <= 1);
            const ll = unproject(w);
            try testing.expectApproxEqAbs(math.clamp(lat, -max_latitude, max_latitude), ll.lat, 1e-9);
            try testing.expectApproxEqAbs(normalizeLon(lon), ll.lon, 1e-9);
        }
    }
    try testing.expectEqual(-180.0, normalizeLon(540));
    try testing.expectApproxEqAbs(78271.51696, metersPerPixel(0, 0), 1e-4);
    try testing.expectApproxEqAbs(metersPerPixel(0, 6), metersPerPixel(60, 5), 1e-8);
}

test "slippy tile ancestry and overzoom placement" {
    const tokyo = project(.{ .lat = 35.6812, .lon = 139.7671 });
    const source = TileCoord{ .z = 14, .x = 14552, .y = 6451 };
    var placements: [32]Placement = undefined;
    for (0..20) |i| {
        const z: u8 = @intCast(i);
        const c = tileAt(tokyo, z);
        try testing.expect(c.valid());
        if (z >= 14) try testing.expectEqual(source, c.source());
        if (z > 0) try testing.expectEqual(tileAt(tokyo, z - 1), c.parent().?);
        const hits = visibleTiles(tokyo, @floatFromInt(z), 800, 600, &placements);
        var found = false;
        for (hits) |p| {
            if (std.meta.eql(c.source(), p.coord)) found = true;
            if (p.parent()) |parent| {
                try testing.expect(parent.x <= p.x and parent.y <= p.y and parent.size == p.size * 2);
            }
        }
        try testing.expect(found);
    }
    try testing.expectEqual(16384.0, placements[0].size);
}

test "exact edges, wrapped view, pole clip and finite output" {
    var buf: [16]Placement = undefined;
    const hits = visibleTiles(.{ .x = 1, .y = 0 }, 2, 1024, 1024, &buf);
    try testing.expectEqual(2, hits.len);
    try testing.expectEqual(TileCoord{ .x = 3, .y = 0, .z = 2 }, hits[0].coord);
    try testing.expectEqual(0, hits[1].coord.x);
    try testing.expectEqual(512.0, hits[1].x);
    try testing.expectEqual(3, tileAt(.{ .x = -0.1, .y = 1 }, 2).y);
    try testing.expectEqual(1, visibleTiles(.{ .x = 0, .y = 1 }, 2.25, 1920, 1080, buf[0..1]).len);
}
