//! Owns the lines people ride: their kinds, colours, ink, and when a stop beside one is named.
//!
//! Runs on worker threads, like `carto.zig`, which calls it for each tile.
const std = @import("std");
const c = @import("c");
const wt = @import("world_tiles");
const prefs = @import("../prefs.zig");
const carto = @import("carto.zig");
const mvt = wt.mvt;
const Look = prefs.Look;
const Rgb = carto.Rgb;
const Palette = carto.Palette;
const Spec = carto.Spec;
const Frame = carto.Frame;
const set = carto.set;
const is = carto.is;
const widthAt = carto.widthAt;

/// The lines of the transit look, one colour to a kind of line. They are
/// colours of the kind, never of a service: this map's data has no line colours.
pub const Lines = struct {
    metro: Rgb,
    light_rail: Rgb,
    tram: Rgb,
    ferry: Rgb,

    pub const light: Lines = .{ .metro = .hex(0x2458C8), .light_rail = .hex(0x0A8A72), .tram = .hex(0x9A4BC4), .ferry = .hex(0x2A86B0) };
    pub const dark: Lines = .{ .metro = .hex(0x7FA8FF), .light_rail = .hex(0x45C9AC), .tram = .hex(0xC79BF2), .ferry = .hex(0x7CC4E6) };
};

/// The kinds of line a traveller rides, as the map tells them apart: each by
/// its weight and pattern as well as its colour, so they differ in grey too.
pub const Mode = enum {
    rail,
    metro,
    light_rail,
    tram,
    ferry,

    pub const all = [_]Mode{ .rail, .metro, .light_rail, .tram, .ferry };

    pub fn word(mode: Mode) [:0]const u8 {
        return switch (mode) {
            .rail => "Rail",
            .metro => "Metro",
            .light_rail => "Light rail",
            .tram => "Tram",
            .ferry => "Ferry",
        };
    }

    fn rgb(mode: Mode, pal: *const Palette) Rgb {
        return switch (mode) {
            .rail => pal.rail,
            .metro => pal.lines.metro,
            .light_rail => pal.lines.light_rail,
            .tram => pal.lines.tram,
            .ferry => pal.lines.ferry,
        };
    }
};

const Ride = struct {
    mode: Mode,
    /// A yard, siding, spur or crossover: track no passenger rides along.
    minor: bool,
};

/// What kind of line a feature of the transportation layer is, if it is one to ride.
fn rideOf(feature: mvt.Feature) ?Ride {
    const minor = feature.str("service").len != 0;
    return switch (carto.roadKind(feature.str("class"))) {
        .rail => .{ .mode = .rail, .minor = minor },
        .transit => blk: {
            const subclass = feature.str("subclass");
            const mode: Mode = if (is(subclass, .{"subway"})) .metro else if (is(subclass, .{"tram"})) .tram else .light_rail;
            break :blk .{ .mode = mode, .minor = minor };
        },
        .ferry => .{ .mode = .ferry, .minor = false },
        else => null,
    };
}

/// Whether a line people ride passes close by a point of the tile: within
/// about a city block at the zoom the tile was cut for.
/// A metro or tram stop asks for a metro, light-rail or tram line (`own`): a
/// railway passing by is not its line, and a stop beside it would seem to be on it.
fn ridden(maybe: ?mvt.Layer, at: mvt.Point, own: bool) bool {
    const layer = maybe orelse return false;
    const reach: f64 = @as(f64, @floatFromInt(layer.extent)) * 0.06;
    const px: f64 = @floatFromInt(at.x);
    const py: f64 = @floatFromInt(at.y);
    for (layer.features) |feature| {
        if (feature.kind != .linestring) continue;
        const ride = rideOf(feature) orelse continue;
        if (ride.minor or ride.mode == .ferry) continue;
        if (own and ride.mode == .rail) continue;
        for (feature.paths) |path| {
            if (path.len < 2) continue;
            for (path[0 .. path.len - 1], path[1..]) |a, b| {
                const ax: f64 = @floatFromInt(a.x);
                const ay: f64 = @floatFromInt(a.y);
                const dx = @as(f64, @floatFromInt(b.x)) - ax;
                const dy = @as(f64, @floatFromInt(b.y)) - ay;
                const len2 = dx * dx + dy * dy;
                const t = if (len2 == 0) 0 else std.math.clamp(((px - ax) * dx + (py - ay) * dy) / len2, 0, 1);
                if (std.math.hypot(px - (ax + t * dx), py - (ay + t * dy)) <= reach) return true;
            }
        }
    }
    return false;
}

/// Whether a station is named yet at zoom `z`.
/// Main stations from the metro view, the metro from the neighbourhood
/// view, tram stops only close in. The transit look names them a step
/// sooner, but only beside a line this map can draw: a metro or tram
/// stop whose tracks are not in the data waits its turn as in any other
/// look, so no stop stands out on a line that is not there. Mainline
/// stations are kept either way.
pub fn namesStation(tracks: ?mvt.Layer, at: mvt.Point, subclass: []const u8, rank: f64, z: f32, transit_style: bool) bool {
    const main = is(subclass, .{"station"});
    const early: f32 = if (transit_style and (main or ridden(tracks, at, !is(subclass, .{"halt"})))) 1 else 0;
    if (main and z + early < 13 and rank > 3) return false;
    if (!main and z + early < 14) return false;
    if (!main and z + early < 15 and rank > 12) return false;
    if (is(subclass, .{ "tram_stop", "halt" }) and z + early < 16) return false;
    return true;
}

/// Whether a bus stop is named yet at zoom `z`, where `limit` is the least known place named there.
/// Bus stops only close up; the transit look brings every one of them in a step
/// sooner. They are placed after every station's name and give way to it.
pub fn namesBusStop(rank: f64, limit: f64, z: f32, transit_style: bool) bool {
    if (z < @as(f32, if (transit_style) 16 else 17)) return false;
    return transit_style or rank <= limit;
}

/// How wide a line of a kind is drawn. In the transit look the lines are what
/// the map is for, yet none grows as wide as the line of the trip being planned.
fn rideWidth(mode: Mode, zoom: f32, transit_style: bool) f32 {
    if (!transit_style) return carto.roadWidth(switch (mode) {
        .rail => .rail,
        .ferry => .ferry,
        else => .transit,
    }, zoom, false);
    const w = switch (mode) {
        .rail => widthAt(zoom, &.{ .{ 8, 1.2 }, .{ 12, 2.2 }, .{ 14, 3.0 }, .{ 18, 4.6 } }),
        .metro => widthAt(zoom, &.{ .{ 11, 1.6 }, .{ 14, 3.2 }, .{ 18, 4.4 } }),
        .light_rail => widthAt(zoom, &.{ .{ 11, 1.4 }, .{ 14, 3.0 }, .{ 18, 4.2 } }),
        .tram => widthAt(zoom, &.{ .{ 12, 1.0 }, .{ 14, 1.9 }, .{ 18, 2.8 } }),
        .ferry => widthAt(zoom, &.{ .{ 8, 1.0 }, .{ 14, 1.7 } }),
    };
    return @min(w, 4.8);
}

/// Strokes the path laid down as a line of one kind, in the transit look, and clears it.
/// Rail is a dark line with ties across it, the metro a broad plain line,
/// light rail two lines side by side, a tram a thin line, a ferry dashes and
/// dots: a ferry is told from a gap in a line by its dots.
fn strokeRide(cr: *c.cairo_t, mode: Mode, w: f64, pal: *const Palette, alpha: f64) void {
    c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_BUTT);
    defer {
        c.cairo_set_dash(cr, null, 0, 0);
        c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
    }
    if (mode == .ferry) {
        const dash = [_]f64{ w * 4.5, w * 1.8, w, w * 1.8 };
        c.cairo_set_dash(cr, &dash, dash.len, 0);
        set(cr, mode.rgb(pal), alpha);
        c.cairo_set_line_width(cr, w);
        return c.cairo_stroke(cr);
    }
    // A thin edge of the ground's colour keeps a line whole where it crosses another.
    set(cr, pal.land, alpha);
    c.cairo_set_line_width(cr, w + 2);
    c.cairo_stroke_preserve(cr);
    set(cr, mode.rgb(pal), alpha);
    c.cairo_set_line_width(cr, w);
    switch (mode) {
        .rail => if (w >= 2) {
            c.cairo_stroke_preserve(cr);
            const dash = [_]f64{ w * 1.2, w * 2.0 };
            c.cairo_set_dash(cr, &dash, dash.len, 0);
            set(cr, pal.land, alpha);
            c.cairo_set_line_width(cr, w * 0.42);
        },
        .light_rail => if (w >= 2.4) {
            c.cairo_stroke_preserve(cr);
            set(cr, pal.land, alpha);
            c.cairo_set_line_width(cr, w * 0.3);
        },
        .metro, .tram, .ferry => {},
    }
    c.cairo_stroke(cr);
}

/// One sample of a kind of line for the key, drawn by the same hand as the map.
pub fn drawKeyLine(cr: *c.cairo_t, mode: Mode, look: Look, x0: f64, x1: f64, y: f64) void {
    var transit_look = look;
    transit_look.style = .transit;
    c.cairo_new_path(cr);
    c.cairo_move_to(cr, x0, y);
    c.cairo_line_to(cr, x1, y);
    strokeRide(cr, mode, rideWidth(mode, 14, true), Palette.of(transit_look), 1);
}

pub fn drawRails(cr: *c.cairo_t, layer: mvt.Layer, spec: Spec, pal: *const Palette, transit_style: bool) void {
    const f: Frame = .init(cr, layer.extent, spec);
    const z = spec.zoom;
    // Yards and sidings first and faint, then the lines people ride over them:
    // the strongest kinds last. Within each, what is underground goes under.
    for ([_]bool{ true, false }) |minor| for ([_]Mode{ .ferry, .tram, .light_rail, .metro, .rail }) |mode| {
        const w = rideWidth(mode, z, transit_style);
        if (w == 0) continue;
        // Yard tracks only close in.
        if (minor and (mode == .ferry or z < 13)) continue;
        for ([_]bool{ true, false }) |tunnels| {
            var any = false;
            for (layer.features) |feature| {
                if (feature.kind != .linestring) continue;
                const ride = rideOf(feature) orelse continue;
                if (ride.mode != mode or ride.minor != minor) continue;
                if ((carto.deckOf(feature) == .tunnel) != tunnels) continue;
                for (feature.paths) |path| if (f.near(path, w + 2)) {
                    f.trace(path, false);
                    any = true;
                };
            }
            if (!any) continue;
            // Underground lines show in the transit look and stay faint otherwise.
            const under: f64 = if (!tunnels) 1 else if (transit_style) 0.8 else 0.35;
            if (minor) {
                c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_BUTT);
                set(cr, if (transit_style) mode.rgb(pal) else if (mode == .rail) pal.rail else pal.transit, 0.45 * under);
                c.cairo_set_line_width(cr, @max(0.7, w * 0.3));
                c.cairo_stroke(cr);
                c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
                continue;
            }
            if (transit_style) {
                strokeRide(cr, mode, w, pal, under);
                continue;
            }
            c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_BUTT);
            if (mode == .ferry) {
                const dash = [_]f64{ 5, 4 };
                c.cairo_set_dash(cr, &dash, dash.len, 0);
                set(cr, Rgb.mix(pal.water, pal.text_water, 0.5), 0.9);
                c.cairo_set_line_width(cr, w);
                c.cairo_stroke(cr);
            } else {
                set(cr, if (mode == .rail) pal.rail else pal.transit, under);
                c.cairo_set_line_width(cr, w);
                if (mode == .rail and z >= 14) {
                    // The railway's cross-ties: a light dash over the line.
                    c.cairo_stroke_preserve(cr);
                    const dash = [_]f64{ w * 2.5, w * 2.5 };
                    c.cairo_set_dash(cr, &dash, dash.len, 0);
                    set(cr, pal.land, 0.7);
                    c.cairo_set_line_width(cr, w * 0.5);
                }
                c.cairo_stroke(cr);
            }
            c.cairo_set_dash(cr, null, 0, 0);
            c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
        }
    };
}

// ---------------------------------------------------------------------------

const tile_fixtures = @import("tile_fixtures");
const testing = std.testing;
const Shot = carto.Shot;
const labels = carto.labels;
const Labels = carto.Labels;
const LabelKind = carto.LabelKind;

// A single horizontal segment with room to probe both ends and the six-percent reach.
fn testTrack(comptime class: []const u8, comptime subclass: []const u8, comptime service: []const u8) mvt.Layer {
    const feature: mvt.Feature = .{
        .id = 1,
        .kind = .linestring,
        .paths = &.{&.{ .{ .x = 100, .y = 100 }, .{ .x = 900, .y = 100 } }},
        .dictionary = &.{
            .keys = &.{ "class", "subclass", "service" },
            .values = &.{ .{ .string = class }, .{ .string = subclass }, .{ .string = service } },
        },
        .tags = &.{ .{ .key = 0, .value = 0 }, .{ .key = 1, .value = 1 }, .{ .key = 2, .value = 2 } },
    };
    return .{ .name = "transportation", .extent = 1000, .features = &.{feature}, .storage = &.{} };
}

test "transit class and subclass select a mode, service tracks stay minor" {
    const Case = struct { layer: mvt.Layer, ride: ?Ride };
    for ([_]Case{
        .{ .layer = testTrack("rail", "", ""), .ride = .{ .mode = .rail, .minor = false } },
        .{ .layer = testTrack("transit", "subway", ""), .ride = .{ .mode = .metro, .minor = false } },
        .{ .layer = testTrack("transit", "light_rail", ""), .ride = .{ .mode = .light_rail, .minor = false } },
        .{ .layer = testTrack("transit", "", ""), .ride = .{ .mode = .light_rail, .minor = false } },
        .{ .layer = testTrack("transit", "tram", ""), .ride = .{ .mode = .tram, .minor = false } },
        .{ .layer = testTrack("rail", "", "yard"), .ride = .{ .mode = .rail, .minor = true } },
        .{ .layer = testTrack("transit", "tram", "siding"), .ride = .{ .mode = .tram, .minor = true } },
        .{ .layer = testTrack("ferry", "", "regular"), .ride = .{ .mode = .ferry, .minor = false } },
        .{ .layer = testTrack("busway", "", ""), .ride = null },
    }) |case| try testing.expectEqual(case.ride, rideOf(case.layer.features[0]));
}

test "transit line ink follows the light and dark palettes" {
    const light = Palette.of(.{ .style = .transit });
    const dark = Palette.of(.{ .style = .transit, .dark = true });
    const Ink = struct { mode: Mode, day: Rgb, night: Rgb };
    for ([_]Ink{
        .{ .mode = .rail, .day = .hex(0x3D4760), .night = .hex(0xC9D1E3) },
        .{ .mode = .metro, .day = .hex(0x2458C8), .night = .hex(0x7FA8FF) },
        .{ .mode = .light_rail, .day = .hex(0x0A8A72), .night = .hex(0x45C9AC) },
        .{ .mode = .tram, .day = .hex(0x9A4BC4), .night = .hex(0xC79BF2) },
        .{ .mode = .ferry, .day = .hex(0x2A86B0), .night = .hex(0x7CC4E6) },
    }) |ink| {
        try testing.expectEqual(ink.day, ink.mode.rgb(light));
        try testing.expectEqual(ink.night, ink.mode.rgb(dark));
    }
}

test "ridden includes six percent of the tile extent up to and around a segment end" {
    var tracks = testTrack("transit", "subway", "");
    try testing.expect(ridden(tracks, .{ .x = 500, .y = 160 }, true));
    try testing.expect(!ridden(tracks, .{ .x = 500, .y = 161 }, true));
    try testing.expect(ridden(tracks, .{ .x = 936, .y = 148 }, true));
    try testing.expect(!ridden(tracks, .{ .x = 937, .y = 148 }, true));
    tracks.extent = 2000;
    try testing.expect(ridden(tracks, .{ .x = 500, .y = 220 }, true));
    try testing.expect(!ridden(tracks, .{ .x = 500, .y = 221 }, true));
}

test "station ranks and nearby passenger tracks set the first zoom for each stop" {
    const metro = testTrack("transit", "subway", "");
    const rail = testTrack("rail", "", "");
    const at: mvt.Point = .{ .x = 500, .y = 160 };
    const Stop = struct { subclass: []const u8, rank: f64, tracks: ?mvt.Layer, normal: f32, transit: f32 };
    for ([_]Stop{
        .{ .subclass = "station", .rank = 4, .tracks = null, .normal = 13, .transit = 12 },
        .{ .subclass = "subway", .rank = 12, .tracks = metro, .normal = 14, .transit = 13 },
        .{ .subclass = "light_rail", .rank = 13, .tracks = metro, .normal = 15, .transit = 14 },
        .{ .subclass = "tram_stop", .rank = 1, .tracks = metro, .normal = 16, .transit = 15 },
        .{ .subclass = "halt", .rank = 1, .tracks = rail, .normal = 16, .transit = 15 },
        .{ .subclass = "subway", .rank = 1, .tracks = rail, .normal = 14, .transit = 14 },
        .{ .subclass = "tram_stop", .rank = 1, .tracks = null, .normal = 16, .transit = 16 },
    }) |stop| {
        for ([_]bool{ false, true }) |transit_style| {
            const z = if (transit_style) stop.transit else stop.normal;
            try testing.expect(!namesStation(stop.tracks, at, stop.subclass, stop.rank, z - 0.01, transit_style));
            try testing.expect(namesStation(stop.tracks, at, stop.subclass, stop.rank, z, transit_style));
        }
    }
    try testing.expect(namesStation(null, at, "station", 3, 12, false));
    try testing.expect(!namesStation(metro, .{ .x = 500, .y = 161 }, "subway", 1, 13, true));
    try testing.expect(!namesStation(testTrack("transit", "subway", "spur"), at, "subway", 1, 13, true));
    try testing.expect(!namesStation(testTrack("ferry", "", ""), at, "halt", 1, 15, true));
}

test "transit: rail, metro, light rail, tram and ferry are told apart, yards are not passenger lines, and the key is drawn as the map is" {
    // What the three cities hold, by kind.
    const Count = struct { main: [Mode.all.len]usize = @splat(0), minor: usize = 0 };
    var counts: [3]Count = @splat(.{});
    inline for (.{ "tokyo", "paris", "portland" }, 0..) |city, n| {
        var tile = try mvt.decode(testing.allocator, tile_fixtures.bytes(city ++ ".pbf"));
        defer tile.deinit();
        for (tile.layer("transportation").?.features) |feature| {
            if (feature.kind != .linestring) continue;
            const ride = rideOf(feature) orelse continue;
            // A track with a service of its own (yard, siding, spur, crossover) is never a passenger line.
            try testing.expectEqual(feature.str("service").len != 0, ride.minor);
            if (ride.minor) counts[n].minor += 1 else counts[n].main[@backingInt(ride.mode)] += 1;
        }
        // In light and in dark, each kind the city has shows in its own colour.
        for ([_]bool{ false, true }) |dark| {
            const pal = Palette.of(.{ .style = .transit, .dark = dark });
            var shot: Shot = try .take(tile_fixtures.bytes(city ++ ".pbf"), .{ .zoom = 14, .look = .{ .style = .transit, .dark = dark } });
            defer shot.deinit();
            if (dark) shot.save(city ++ "-14-transit-dark");
            try testing.expect(shot.share(pal.rail) > 0.0001);
            if (n == 1) {
                try testing.expect(shot.share(pal.lines.metro) > 0.001);
                try testing.expect(shot.share(pal.lines.ferry) > 0.0003);
                try testing.expectEqual(0, shot.share(pal.lines.tram));
            }
            if (n == 2) {
                // Portland's yard and siding tracks are drawn thin and faint: at the
                // weight of the lines people ride, a third more of the picture would be rail.
                try testing.expect(shot.share(pal.rail) < 0.005);
                try testing.expect(shot.share(pal.lines.tram) > 0.001);
                try testing.expect(shot.share(pal.lines.light_rail) > 0.0001);
                try testing.expectEqual(0, shot.share(pal.lines.metro));
            }
        }
    }
    const at = struct {
        fn of(mode: Mode) usize {
            return @backingInt(mode);
        }
    }.of;
    // Tokyo: mainline and metro, and yard tracks. Paris: metro, mainline and a ferry. Portland: light rail and tram.
    try testing.expect(counts[0].main[at(.rail)] != 0 and counts[0].main[at(.metro)] != 0 and counts[0].minor != 0);
    try testing.expect(counts[1].main[at(.metro)] != 0 and counts[1].main[at(.ferry)] != 0 and counts[1].main[at(.tram)] == 0);
    try testing.expect(counts[2].main[at(.light_rail)] != 0 and counts[2].main[at(.tram)] != 0 and counts[2].main[at(.metro)] == 0);

    // No line of the transit look is as wide as the line of the trip being planned (5 units of ink).
    for (Mode.all) |mode| {
        var zoom: f32 = 8;
        while (zoom <= 20) : (zoom += 0.5) try testing.expect(rideWidth(mode, zoom, true) < 5);
    }

    // The key's five samples differ from one another with the colour taken away: by weight or by pattern.
    const w = 64;
    const h = 12;
    var grey: [Mode.all.len][w * h]f64 = undefined;
    for ([_]bool{ false, true }) |dark| {
        for (Mode.all, &grey) |mode, *row| {
            const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_RGB24, w, h).?;
            defer c.cairo_surface_destroy(surface);
            const cr = c.cairo_create(surface).?;
            defer c.cairo_destroy(cr);
            const look: Look = .{ .style = .transit, .dark = dark };
            const pal = Palette.of(look);
            set(cr, pal.land, 1);
            c.cairo_paint(cr);
            drawKeyLine(cr, mode, look, 0, w, h / 2);
            c.cairo_surface_flush(surface);
            const px = c.cairo_image_surface_get_data(surface)[0 .. w * h * 4];
            var inked: usize = 0;
            for (row, 0..) |*value, i| {
                value.* = (0.114 * @as(f64, @floatFromInt(px[i * 4])) + 0.587 * @as(f64, @floatFromInt(px[i * 4 + 1])) + 0.299 * @as(f64, @floatFromInt(px[i * 4 + 2]))) / 255;
                const ground = 0.114 * pal.land.b + 0.587 * pal.land.g + 0.299 * pal.land.r;
                if (@abs(value.* - ground) > 0.15) inked += 1;
            }
            // Each is plainly there on its ground, in grey as in colour.
            try testing.expect(inked >= 40);
        }
        for (0..Mode.all.len) |a| for (a + 1..Mode.all.len) |b| {
            var differing: usize = 0;
            for (grey[a], grey[b]) |one, other| {
                if (@abs(one - other) > 0.15) differing += 1;
            }
            try testing.expect(differing >= 24);
        };
    }
}

test "transit: a stop is named early only beside a line the map can draw; bus stops come close up, after every station" {
    var tile = try mvt.decode(testing.allocator, tile_fixtures.bytes("tokyo.pbf"));
    defer tile.deinit();
    const tracks = tile.layer("transportation");
    const extent: i32 = @intCast(tile.layer("poi").?.extent);
    var inside: usize = 0;
    var beyond_without: usize = 0;
    for (tile.layer("poi").?.features) |feature| {
        if (!is(feature.str("class"), .{"railway"}) or !is(feature.str("subclass"), .{"subway"})) continue;
        const p = feature.paths[0][0];
        if (p.x >= 0 and p.y >= 0 and p.x < extent and p.y < extent) {
            // Every metro station of this picture has its line in the data.
            try testing.expect(ridden(tracks, p, true));
            inside += 1;
        } else if (!ridden(tracks, p, true)) beyond_without += 1;
    }
    try testing.expect(inside > 10);
    // Past the tile's edge the lines are cut off: stations there are found to have none.
    try testing.expect(beyond_without > 5);
    try testing.expect(!ridden(null, .{ .x = 100, .y = 100 }, false));
    // A railway passing a metro station is not that station's line: asked for
    // its own kind of line, a point on the mainline alone finds none.
    var on_rail_only: usize = 0;
    for (tracks.?.features) |feature| {
        if (feature.kind != .linestring) continue;
        const ride = rideOf(feature) orelse continue;
        if (ride.mode != .rail or ride.minor) continue;
        for (feature.paths) |path| for (path) |p| {
            try testing.expect(ridden(tracks, p, false));
            if (!ridden(tracks, p, true)) on_rail_only += 1;
        };
    }
    try testing.expect(on_rail_only != 0);

    const source: wt.mercator.TileCoord = .{ .z = 14, .x = 14552, .y = 6451 };
    const Tally = struct {
        stations: usize = 0,
        buses: usize = 0,
        fn of(found: *const Labels) @This() {
            var out: @This() = .{};
            for (found.items) |label| {
                if (label.kind == .station) out.stations += 1;
                if (label.kind == .poi and label.group == .transit) out.buses += 1;
            }
            return out;
        }
    };
    // The metro view: the transit look names metro stations a step before the others do.
    var plain13 = try labels(testing.allocator, &tile, source, .{ .zoom = 13 }, &.en);
    defer plain13.deinit();
    var transit13 = try labels(testing.allocator, &tile, source, .{ .zoom = 13, .look = .{ .style = .transit } }, &.en);
    defer transit13.deinit();
    try testing.expect(Tally.of(&transit13).stations > Tally.of(&plain13).stations);
    try testing.expectEqual(0, Tally.of(&transit13).buses);
    // Bus stops: none at the neighbourhood view, there from one step closer in the
    // transit look and two in the others; and a station is always placed before them.
    var transit15 = try labels(testing.allocator, &tile, source, .{ .zoom = 15, .look = .{ .style = .transit } }, &.en);
    defer transit15.deinit();
    try testing.expectEqual(0, Tally.of(&transit15).buses);
    var transit16 = try labels(testing.allocator, &tile, source, .{ .zoom = 16, .look = .{ .style = .transit } }, &.en);
    defer transit16.deinit();
    try testing.expect(Tally.of(&transit16).buses > 20);
    var plain16 = try labels(testing.allocator, &tile, source, .{ .zoom = 16 }, &.en);
    defer plain16.deinit();
    try testing.expectEqual(0, Tally.of(&plain16).buses);
    try testing.expect(LabelKind.station.order() < LabelKind.poi.order());
}
