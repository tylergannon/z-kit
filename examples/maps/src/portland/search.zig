//! Search over places and street names. Runs on a worker thread through an
//! `Action`, so a slow search never holds up typing, and a newer search always
//! wins over an older one whatever order they finish in.
const std = @import("std");
const g = @import("reactive_graph");
const geo = @import("../geo.zig");
const mapdata = @import("mapdata.zig");
const Map = mapdata.Map;

pub const Query = struct {
    bytes: [64]u8 = @splat(0),
    len: u8 = 0,

    pub fn from(raw: []const u8) Query {
        var q: Query = .{};
        const trimmed = std.mem.trim(u8, raw, " \t");
        q.len = @intCast(@min(trimmed.len, q.bytes.len));
        _ = std.ascii.lowerString(q.bytes[0..q.len], trimmed[0..q.len]);
        return q;
    }

    pub fn text(q: *const Query) []const u8 {
        return q.bytes[0..q.len];
    }
};

pub const PlaceSet = mapdata.PlaceSet;

/// A way to make chosen searches slow, so overlapping ones can be watched.
pub const Delay = struct {
    ms: u32 = 0,
    /// When set, only a search for exactly this text waits.
    only: Query = .{},

    pub fn of(delay: Delay, query: Query) u32 {
        if (delay.only.len != 0 and !std.mem.eql(u8, delay.only.text(), query.text())) return 0;
        return delay.ms;
    }
};

/// What a worker is handed: plain data and the map, which never changes.
pub const Input = struct {
    map: *const Map,
    query: Query,
    delay_ms: u32 = 0,
};

pub const max_streets = 5;

pub const Street = struct {
    /// Index into `Map.lines` of the longest piece with this name.
    line: u32,
    /// The middle of that piece: where the map goes when the street is chosen.
    at: geo.Point,
};

pub const Results = struct {
    query: Query = .{},
    places: PlaceSet = .empty,
    streets: [max_streets]Street = undefined,
    street_count: u8 = 0,

    pub fn streetList(r: *const Results) []const Street {
        return r.streets[0..r.street_count];
    }
};

pub const Action = g.Action(Input, Results);

pub fn matches(place: mapdata.Place, needle: []const u8) bool {
    if (needle.len == 0) return true;
    inline for (.{ "name", "branch", "kind", "detail", "street" }) |field| {
        if (std.ascii.findIgnoreCase(@field(place, field), needle) != null) return true;
    }
    if (std.ascii.findIgnoreCase(place.category.label(), needle) != null) return true;
    if (place.outdoor and std.ascii.findIgnoreCase("outdoor seating patio", needle) != null) return true;
    if (place.wifi and std.ascii.findIgnoreCase("wi-fi wifi internet", needle) != null) return true;
    return false;
}

/// The worker side. Touches nothing but its input.
pub fn find(control: g.Control, input: *const Input) anyerror!Results {
    // The test delay, slept in short pieces so a cancelled search lets go of its thread.
    var waited: u32 = 0;
    while (waited < input.delay_ms) : (waited += 10) {
        try control.check();
        try control.io.sleep(.fromMilliseconds(@min(10, input.delay_ms - waited)), .awake);
    }
    return run(control, input.map, input.query);
}

fn run(control: ?g.Control, map: *const Map, query: Query) !Results {
    var results: Results = .{ .query = query };
    const needle = query.text();
    if (needle.len == 0) return results;
    for (map.places, 0..) |place, i| {
        if (matches(place, needle)) results.places.set(i);
    }
    if (control) |c| try c.check();

    // Streets: one entry per name, the names that start with the words first.
    const Hit = struct { line: u32, starts: bool, length: f32 };
    var hits: [max_streets]Hit = undefined;
    var count: usize = 0;
    next: for (map.lines, 0..) |line, i| {
        if (line.name.len == 0 or line.points.len < 2) continue;
        const found = std.ascii.findIgnoreCase(line.name, needle) orelse continue;
        const hit: Hit = .{ .line = @intCast(i), .starts = found == 0 or line.name[found - 1] == ' ', .length = length(line.points) };
        for (hits[0..count]) |*other| {
            if (!std.mem.eql(u8, map.lines[other.line].name, line.name)) continue;
            if (hit.length > other.length) other.* = hit;
            continue :next;
        }
        if (count < hits.len) {
            hits[count] = hit;
            count += 1;
            continue;
        }
        // Full: replace the weakest entry if this one is better.
        var worst: usize = 0;
        for (hits[1..], 1..) |other, j| {
            if (better(map, hits[worst], other)) worst = j;
        }
        if (better(map, hit, hits[worst])) hits[worst] = hit;
    }
    std.mem.sort(Hit, hits[0..count], map, struct {
        fn lessThan(m: *const Map, a: Hit, b: Hit) bool {
            return better(m, a, b);
        }
    }.lessThan);
    for (hits[0..count], results.streets[0..count]) |hit, *street| {
        street.* = .{ .line = hit.line, .at = middle(map.lines[hit.line].points) };
    }
    results.street_count = @intCast(count);
    return results;
}

/// Whole-word starts first, then shorter names (closer to what was typed), then A to Z.
fn better(map: *const Map, a: anytype, b: anytype) bool {
    if (a.starts != b.starts) return a.starts;
    const x = map.lines[a.line].name;
    const y = map.lines[b.line].name;
    if (x.len != y.len) return x.len < y.len;
    return std.mem.lessThan(u8, x, y);
}

fn length(points: []const geo.Point) f32 {
    var total: f32 = 0;
    for (points[0 .. points.len - 1], points[1..]) |a, b| total += std.math.hypot(b.x - a.x, b.y - a.y);
    return total;
}

fn middle(points: []const geo.Point) geo.Point {
    var left = length(points) / 2;
    for (points[0 .. points.len - 1], points[1..]) |a, b| {
        const piece = std.math.hypot(b.x - a.x, b.y - a.y);
        if (piece >= left and piece > 0) {
            const t = left / piece;
            return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
        }
        left -= piece;
    }
    return points[points.len - 1];
}

test "a search finds places and streets by name" {
    const gpa = std.testing.allocator;
    var map = try Map.load(gpa, Map.embedded);
    defer map.deinit();
    const results = try run(null, &map, .from("Burnside"));
    try std.testing.expect(results.places.count() > 0);
    try std.testing.expect(results.street_count > 0);
    for (results.streetList()) |street| {
        try std.testing.expect(std.ascii.findIgnoreCase(map.lines[street.line].name, "burnside") != null);
        try std.testing.expect(map.bounds.contains(street.at));
    }
    // One entry per street name.
    for (results.streetList(), 0..) |a, i| for (results.streetList()[i + 1 ..]) |b| {
        try std.testing.expect(!std.mem.eql(u8, map.lines[a.line].name, map.lines[b.line].name));
    };
    try std.testing.expectEqual(0, (try run(null, &map, .from("zzzz"))).places.count());
}
