//! Worker-only bounded substring search. Scan one published tile at a time.
//! No retained search index or network fallbacks.
const std = @import("std");
const r = @import("regions.zig");
const m = @import("mercator.zig");
const mvt = @import("mvt.zig");
const Store = @import("store.zig").Store;
const Coord = m.TileCoord;
const Allocator = std.mem.Allocator;
const Kind = @FieldType(r.Hit, "kind");

const Candidate = struct {
    hit: r.Hit,
    quality: u8,
    distance: f64,
    rank: f64,

    fn better(a: Candidate, b: Candidate) bool {
        if (a.quality != b.quality) return a.quality < b.quality;
        if (a.distance != b.distance) return a.distance < b.distance;
        if (a.rank != b.rank) return a.rank < b.rank;
        return std.mem.lessThan(u8, a.hit.name(), b.hit.name());
    }
};

fn insert(list: *std.ArrayList(Candidate), item: Candidate, limit: usize) void {
    for (list.items, 0..) |other, i| {
        if (item.hit.kind != other.hit.kind or !std.ascii.eqlIgnoreCase(item.hit.name(), other.hit.name())) continue;
        const tolerance: f64 = if (item.hit.kind == .street) 0.02 else 0.0005;
        if (@abs(item.hit.position.lat - other.hit.position.lat) > tolerance or
            @abs(m.normalizeLon(item.hit.position.lon - other.hit.position.lon)) > tolerance) continue;
        if (!item.better(other)) return;
        _ = list.orderedRemove(i);
        break;
    }
    var at: usize = 0;
    while (at < list.items.len and !item.better(list.items[at])) at += 1;
    if (at >= limit) return;
    if (list.items.len == limit) _ = list.pop();
    list.insertAssumeCapacity(at, item);
}

fn check(o: r.SearchOptions) !void {
    if (o.cancel) |flag| if (flag.load(.acquire)) return error.Canceled;
}

fn inside(b: r.Bounds, p: m.LatLon) bool {
    return p.lat >= b.south and p.lat <= b.north and
        (if (b.west > b.east) p.lon >= b.west or p.lon <= b.east else p.lon >= b.west and p.lon <= b.east);
}

fn position(c: Coord, extent: u32, feature: mvt.Feature, bounds: r.Bounds) ?m.LatLon {
    const scale: f64 = @floatFromInt(@as(u32, 1) << @intCast(c.z));
    const size: f64 = @floatFromInt(extent);
    const x: f64 = @floatFromInt(c.x);
    const y: f64 = @floatFromInt(c.y);
    for (feature.paths) |path| {
        // Prefer an actual vertex near the middle of the road. Tiles can
        // carry geometry extending far outside their borders.
        for (0..path.len) |i| {
            const pt = path[(path.len / 2 + i) % path.len];
            if (pt.x < 0 or pt.y < 0 or pt.x >= extent or pt.y >= extent) continue;
            const ll = m.unproject(.{ .x = (x + @as(f64, @floatFromInt(pt.x)) / size) / scale, .y = (y + @as(f64, @floatFromInt(pt.y)) / size) / scale });
            if (inside(bounds, ll)) return ll;
        }
    }
    return null;
}

fn match(f: mvt.Feature, query: []const u8) ?[]const u8 {
    for (f.tags) |tag| {
        const key = f.dictionary.keys[tag.key];
        if (!std.mem.eql(u8, key, "name") and !std.mem.startsWith(u8, key, "name:")) continue;
        const v = f.dictionary.values[tag.value];
        if (v == .string and v.string.len <= 256 and std.ascii.findIgnoreCase(v.string, query) != null) return v.string;
    }
    return null;
}

fn collect(list: *std.ArrayList(Candidate), query: []const u8, options: r.SearchOptions, coord: Coord, bounds: r.Bounds, tile: *const mvt.Tile) !void {
    for ([_]Kind{ .place, .poi, .street }) |kind| {
        const layer = tile.layer(switch (kind) {
            .place => "place",
            .poi => "poi",
            .street => "transportation_name",
        }) orelse continue;
        for (layer.features, 0..) |f, i| {
            if (i % 256 == 0) try check(options);
            const title = match(f, query) orelse continue;
            const ll = position(coord, layer.extent, f, bounds) orelse continue;
            var hit = r.Hit{ .kind = kind, .position = ll, .title_len = title.len };
            @memcpy(hit.title[0..title.len], title);
            const distance = if (options.near) |near| blk: {
                const dx = m.normalizeLon(ll.lon - near.lon) * @cos(std.math.degreesToRadians(near.lat));
                const dy = ll.lat - near.lat;
                break :blk dx * dx + dy * dy;
            } else 0;
            insert(list, .{ .hit = hit, .distance = distance, .rank = f.number("rank") orelse 100, .quality = if (title.len == query.len) 0 else if (std.ascii.startsWithIgnoreCase(title, query)) 1 else 2 }, options.limit);
        }
    }
}

pub fn search(s: *Store, gpa: Allocator, input: []const u8, options: r.SearchOptions) ![]r.Hit {
    try check(options);
    const query = std.mem.trim(u8, input, " \t\n\r");
    if (query.len == 0 or options.limit == 0) return &.{};
    if (options.limit > 100) return error.TooManyResults;
    var list = try std.ArrayList(Candidate).initCapacity(gpa, options.limit);
    defer list.deinit(gpa);
    const infos = try s.listRegions(gpa);
    defer gpa.free(infos);
    var found = false;
    for (infos) |info| {
        if (options.region_id) |id| if (info.id != id) continue;
        found = true;
        const coords = try r.tiles(gpa, info.spec);
        defer gpa.free(coords);
        for (coords) |coord| {
            try check(options);
            if (!s.regionCovers(info.id, coord)) continue;
            var tile = s.loadCached(coord) catch |err| switch (err) {
                error.Offline => continue,
                else => return err,
            };
            defer tile.deinit();
            try collect(&list, query, options, coord, info.spec.bounds, &tile);
        }
    }
    if (!found and options.region_id != null) return error.RegionNotFound;
    try check(options);
    const out = try gpa.alloc(r.Hit, list.items.len);
    for (out, list.items) |*result, c| result.* = c.hit;
    return out;
}
