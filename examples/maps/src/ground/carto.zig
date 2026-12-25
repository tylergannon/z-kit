//! How the world looks: turns one decoded OpenMapTiles vector tile into a
//! picture of the ground (no names) and a list of the names that belong on it.
//!
//! Runs on worker threads. It touches only the tile, the Cairo context it is
//! handed and memory from the allocator it is handed: no GTK, no Pango, no graph.
//! Names are not drawn here. They are placed over the finished map by the view,
//! so they never stretch with a tile or get cut at a tile's edge.
const std = @import("std");
const landmarks = @import("landmarks.zig");
const c = @import("c");
const wt = @import("world_tiles");
const prefs = @import("../prefs.zig");
const mvt = wt.mvt;
const Look = prefs.Look;

pub const Rgb = struct {
    r: f64,
    g: f64,
    b: f64,

    pub fn hex(comptime v: u24) Rgb {
        return .{
            .r = @as(f64, @floatFromInt((v >> 16) & 0xff)) / 255.0,
            .g = @as(f64, @floatFromInt((v >> 8) & 0xff)) / 255.0,
            .b = @as(f64, @floatFromInt(v & 0xff)) / 255.0,
        };
    }

    pub fn mix(a: Rgb, b: Rgb, by: f64) Rgb {
        return .{ .r = a.r + (b.r - a.r) * by, .g = a.g + (b.g - a.g) * by, .b = a.b + (b.b - a.b) * by };
    }
};

/// Every colour one look of the map uses, ground and names alike.
pub const Palette = struct {
    land: Rgb,
    water: Rgb,
    wood: Rgb,
    grass: Rgb,
    park: Rgb,
    sand: Rgb,
    ice: Rgb,
    farmland: Rgb,
    /// Built-up ground: towns seen from far out.
    urban: Rgb,
    /// Campuses: hospitals, schools, universities.
    campus: Rgb,
    industrial: Rgb,
    pitch: Rgb,
    airport: Rgb,
    runway: Rgb,
    building: Rgb,
    building_edge: Rgb,
    building_shade: Rgb,
    road: Rgb,
    road_casing: Rgb,
    arterial: Rgb,
    arterial_casing: Rgb,
    highway: Rgb,
    highway_casing: Rgb,
    path: Rgb,
    rail: Rgb,
    /// Metro, tram and light rail, where the look does not tell them apart.
    transit: Rgb,
    /// The lines of the transit look, one colour to a kind of line. They are
    /// colours of the kind, never of a service: this map's data has no line colours.
    metro: Rgb = .hex(0x2458C8),
    light_rail: Rgb = .hex(0x0A8A72),
    tram: Rgb = .hex(0x9A4BC4),
    ferry: Rgb = .hex(0x2A86B0),
    border: Rgb,
    border_minor: Rgb,
    arrow: Rgb,

    text: Rgb,
    text_minor: Rgb,
    text_road: Rgb,
    text_water: Rgb,
    text_park: Rgb,
    text_transit: Rgb,
    text_poi: Rgb,
    halo: Rgb,

    pub fn of(look: Look) *const Palette {
        return switch (look.style) {
            .explore => if (look.dark) &explore_dark else &explore_light,
            .muted => if (look.dark) &muted_dark else &muted_light,
            .transit => if (look.dark) &transit_dark else &transit_light,
        };
    }

    const explore_light: Palette = .{
        .land = .hex(0xF7F5F0),
        .water = .hex(0x9CCFF2),
        .wood = .hex(0xC2E0B4),
        .grass = .hex(0xD6ECC9),
        .park = .hex(0xC5E5B8),
        .sand = .hex(0xF3EBD2),
        .ice = .hex(0xF4F8FB),
        .farmland = .hex(0xF1F1E3),
        .urban = .hex(0xEEEBE4),
        .campus = .hex(0xF3EDE3),
        .industrial = .hex(0xECE9E6),
        .pitch = .hex(0xBDE0AE),
        .airport = .hex(0xE9E9EF),
        .runway = .hex(0xD3D4DE),
        .building = .hex(0xE6E1D8),
        .building_edge = .hex(0xCFC8BA),
        .building_shade = .hex(0xC4BCAC),
        .road = .hex(0xFFFFFF),
        .road_casing = .hex(0xD3CCBF),
        .arterial = .hex(0xFFF0BD),
        .arterial_casing = .hex(0xE6CD85),
        .highway = .hex(0xFBCB6B),
        .highway_casing = .hex(0xD79F3C),
        .path = .hex(0xD9CFBC),
        .rail = .hex(0xC6C1B8),
        .transit = .hex(0x9AA3C4),
        .border = .hex(0x9A8FA6),
        .border_minor = .hex(0xB9B1C2),
        .arrow = .hex(0xA59F93),
        .text = .hex(0x2B2A28),
        .text_minor = .hex(0x5E5A55),
        .text_road = .hex(0x5F5A54),
        .text_water = .hex(0x1F5F96),
        .text_park = .hex(0x2C6B33),
        .text_transit = .hex(0x30478F),
        .text_poi = .hex(0x6A4B2E),
        .halo = .hex(0xFFFFFF),
    };

    /// Designed for the dark, not turned inside out: deep blue-grey land, water
    /// darker than land, parks still green, roads a soft step lighter than the ground.
    const explore_dark: Palette = .{
        .land = .hex(0x2B303A),
        .water = .hex(0x162233),
        .wood = .hex(0x26392F),
        .grass = .hex(0x2A3B33),
        .park = .hex(0x274034),
        .sand = .hex(0x39382F),
        .ice = .hex(0x3D4551),
        .farmland = .hex(0x2E3338),
        .urban = .hex(0x2F3440),
        .campus = .hex(0x323644),
        .industrial = .hex(0x2E323C),
        .pitch = .hex(0x2B463A),
        .airport = .hex(0x30364A),
        .runway = .hex(0x3F4760),
        .building = .hex(0x363C49),
        .building_edge = .hex(0x444B5A),
        .building_shade = .hex(0x20242C),
        .road = .hex(0x4A5160),
        .road_casing = .hex(0x242830),
        .arterial = .hex(0x5C6170),
        .arterial_casing = .hex(0x22262E),
        .highway = .hex(0x7A6D52),
        .highway_casing = .hex(0x2A2620),
        .path = .hex(0x4B5261),
        .rail = .hex(0x5A6272),
        .transit = .hex(0x6F7CB0),
        .border = .hex(0x7C7690),
        .border_minor = .hex(0x565A6C),
        .arrow = .hex(0x8C93A3),
        .text = .hex(0xE4E7EC),
        .text_minor = .hex(0xB3B9C4),
        .text_road = .hex(0xB9BFCA),
        .text_water = .hex(0x7FB2E6),
        .text_park = .hex(0x86C592),
        .text_transit = .hex(0x9FB1F2),
        .text_poi = .hex(0xD9B892),
        .halo = .hex(0x1B1F26),
    };

    /// A quiet base for looking at a trip or a guide: colour kept for what the user adds.
    const muted_light: Palette = blk: {
        var p = explore_light;
        p.land = .hex(0xF5F4F2);
        p.water = .hex(0xC7D8E4);
        p.wood = .hex(0xDCE6D6);
        p.grass = .hex(0xE3EBDD);
        p.park = .hex(0xDAE6D3);
        p.sand = .hex(0xEFECE2);
        p.farmland = .hex(0xF1F0EB);
        p.urban = .hex(0xEFEEEB);
        p.campus = .hex(0xF0EEEA);
        p.pitch = .hex(0xD5E2CE);
        p.building = .hex(0xE9E7E3);
        p.building_edge = .hex(0xD9D6D0);
        p.building_shade = .hex(0xCFCBC4);
        p.road_casing = .hex(0xDAD7D1);
        p.arterial = .hex(0xFFFFFF);
        p.arterial_casing = .hex(0xCFCBC3);
        p.highway = .hex(0xF4EAD3);
        p.highway_casing = .hex(0xD4C6A4);
        p.text = .hex(0x45464A);
        p.text_minor = .hex(0x74757A);
        p.text_road = .hex(0x77777A);
        p.text_water = .hex(0x5F7F99);
        p.text_park = .hex(0x5C7A5E);
        p.text_poi = .hex(0x77706A);
        break :blk p;
    };

    const muted_dark: Palette = blk: {
        var p = explore_dark;
        p.land = .hex(0x2A2C31);
        p.water = .hex(0x1B2028);
        p.wood = .hex(0x2B322E);
        p.grass = .hex(0x2C332F);
        p.park = .hex(0x2B3530);
        p.sand = .hex(0x33332F);
        p.farmland = .hex(0x2C2E32);
        p.urban = .hex(0x2E3035);
        p.campus = .hex(0x303237);
        p.pitch = .hex(0x2D3832);
        p.building = .hex(0x34363C);
        p.building_edge = .hex(0x3F4249);
        p.road = .hex(0x444850);
        p.arterial = .hex(0x50545D);
        p.highway = .hex(0x5F5C55);
        p.text = .hex(0xCDD0D6);
        p.text_minor = .hex(0x9DA1AA);
        p.text_road = .hex(0xA0A4AD);
        p.text_water = .hex(0x7E94AB);
        p.text_park = .hex(0x8FA896);
        p.text_poi = .hex(0xB0A79C);
        break :blk p;
    };

    /// Rail, metro and tram lines forward; streets drawn but hushed.
    const transit_light: Palette = blk: {
        var p = muted_light;
        p.road = .hex(0xFCFCFB);
        p.road_casing = .hex(0xE4E2DD);
        p.arterial = .hex(0xFCFCFB);
        p.arterial_casing = .hex(0xDBD8D2);
        p.highway = .hex(0xF4F1EA);
        p.highway_casing = .hex(0xDAD4C6);
        p.rail = .hex(0x3D4760);
        p.transit = .hex(0x2F6FDE);
        p.text_road = .hex(0x96969A);
        p.text_transit = .hex(0x1D3F8F);
        break :blk p;
    };

    const transit_dark: Palette = blk: {
        var p = muted_dark;
        p.road = .hex(0x3A3D44);
        p.arterial = .hex(0x40444C);
        p.highway = .hex(0x484A50);
        p.rail = .hex(0xC9D1E3);
        p.transit = .hex(0x6EA0FF);
        p.metro = .hex(0x7FA8FF);
        p.light_rail = .hex(0x45C9AC);
        p.tram = .hex(0xC79BF2);
        p.ferry = .hex(0x7CC4E6);
        p.text_road = .hex(0x80848D);
        p.text_transit = .hex(0xB5CBFF);
        break :blk p;
    };
};

/// Which piece of ground one picture shows.
pub const Spec = struct {
    /// The map zoom this picture is sharp at (512-pixel world tiles, as web maps count).
    zoom: f32,
    /// The picture's corner and side inside its source tile, as fractions of that tile.
    fx: f64 = 0,
    fy: f64 = 0,
    frac: f64 = 1,
    /// The picture's side in window units; the Cairo context is already scaled for the display.
    side: f64 = 256,
    look: Look = .{},
};

fn set(cr: *c.cairo_t, rgb: Rgb, alpha: f64) void {
    c.cairo_set_source_rgba(cr, rgb.r, rgb.g, rgb.b, alpha);
}

/// Maps tile coordinates into the picture, and knows what is worth drawing.
const Frame = struct {
    cr: *c.cairo_t,
    k: f64,
    ox: f64,
    oy: f64,
    side: f64,

    fn init(cr: *c.cairo_t, extent: u32, spec: Spec) Frame {
        const e: f64 = @floatFromInt(extent);
        return .{ .cr = cr, .k = spec.side / (spec.frac * e), .ox = spec.fx * e, .oy = spec.fy * e, .side = spec.side };
    }

    fn x(f: Frame, p: mvt.Point) f64 {
        return (@as(f64, @floatFromInt(p.x)) - f.ox) * f.k;
    }

    fn y(f: Frame, p: mvt.Point) f64 {
        return (@as(f64, @floatFromInt(p.y)) - f.oy) * f.k;
    }

    /// Whether any of `path` comes within `margin` pixels of the picture.
    fn near(f: Frame, path: []const mvt.Point, margin: f64) bool {
        var x0 = std.math.floatMax(f64);
        var y0 = std.math.floatMax(f64);
        var x1 = -std.math.floatMax(f64);
        var y1 = -std.math.floatMax(f64);
        for (path) |p| {
            const px = f.x(p);
            const py = f.y(p);
            x0 = @min(x0, px);
            y0 = @min(y0, py);
            x1 = @max(x1, px);
            y1 = @max(y1, py);
        }
        return x1 >= -margin and y1 >= -margin and x0 <= f.side + margin and y0 <= f.side + margin;
    }

    fn trace(f: Frame, path: []const mvt.Point, close: bool) void {
        for (path, 0..) |p, i| {
            if (i == 0) c.cairo_move_to(f.cr, f.x(p), f.y(p)) else c.cairo_line_to(f.cr, f.x(p), f.y(p));
        }
        if (close) c.cairo_close_path(f.cr);
    }

    /// Adds every ring of a polygon that reaches the picture. True when any did.
    fn rings(f: Frame, feature: mvt.Feature) bool {
        var any = false;
        for (feature.paths) |ring| any = any or f.near(ring, 2);
        if (!any) return false;
        for (feature.paths) |ring| f.trace(ring, true);
        return true;
    }
};

fn is(text: []const u8, comptime options: anytype) bool {
    inline for (options) |option| if (std.mem.eql(u8, text, option)) return true;
    return false;
}

/// A width in pixels that grows with the zoom between the stops given, and is
/// nothing below the first stop.
fn widthAt(zoom: f32, comptime stops: []const [2]f32) f32 {
    if (zoom < stops[0][0]) return 0;
    inline for (stops[0 .. stops.len - 1], stops[1..]) |a, b| {
        if (zoom <= b[0]) {
            const part = (zoom - a[0]) / (b[0] - a[0]);
            return a[1] * std.math.pow(f32, b[1] / a[1], part);
        }
    }
    const last = stops[stops.len - 1];
    return last[1] * std.math.pow(f32, 1.6, zoom - last[0]);
}

const RoadKind = enum { highway, major, arterial, minor, service, path, rail, transit, ferry, none };

fn roadKind(class: []const u8) RoadKind {
    if (is(class, .{"motorway"})) return .highway;
    if (is(class, .{ "trunk", "primary" })) return .major;
    if (is(class, .{ "secondary", "tertiary" })) return .arterial;
    if (is(class, .{ "minor", "busway" })) return .minor;
    if (is(class, .{ "service", "track", "raceway" })) return .service;
    if (is(class, .{ "path", "pier" })) return .path;
    if (is(class, .{"rail"})) return .rail;
    if (is(class, .{"transit"})) return .transit;
    if (is(class, .{"ferry"})) return .ferry;
    return .none;
}

fn roadWidth(kind: RoadKind, zoom: f32, ramp: bool) f32 {
    const w = switch (kind) {
        .highway => widthAt(zoom, &.{ .{ 4, 0.7 }, .{ 7, 1.3 }, .{ 10, 2.2 }, .{ 12, 3.2 }, .{ 14, 5.5 }, .{ 16, 11 }, .{ 18, 26 } }),
        .major => widthAt(zoom, &.{ .{ 7, 0.6 }, .{ 10, 1.5 }, .{ 12, 2.6 }, .{ 14, 4.8 }, .{ 16, 10 }, .{ 18, 24 } }),
        .arterial => widthAt(zoom, &.{ .{ 9, 0.5 }, .{ 11, 1.0 }, .{ 12, 1.6 }, .{ 14, 3.6 }, .{ 16, 8 }, .{ 18, 20 } }),
        .minor => widthAt(zoom, &.{ .{ 12, 0.45 }, .{ 13, 0.9 }, .{ 14, 1.9 }, .{ 16, 6 }, .{ 18, 16 } }),
        .service => widthAt(zoom, &.{ .{ 14, 0.7 }, .{ 16, 2.6 }, .{ 18, 8 } }),
        .path => widthAt(zoom, &.{ .{ 15, 0.8 }, .{ 16, 1.2 }, .{ 18, 2.4 } }),
        .rail => widthAt(zoom, &.{ .{ 8, 0.5 }, .{ 12, 0.9 }, .{ 14, 1.3 }, .{ 18, 3 } }),
        .transit => widthAt(zoom, &.{ .{ 11, 0.6 }, .{ 14, 1.3 }, .{ 18, 3 } }),
        .ferry => widthAt(zoom, &.{ .{ 8, 0.6 }, .{ 14, 1.0 } }),
        .none => 0,
    };
    return if (ramp) w * 0.6 else w;
}

/// Paints the ground of one tile: land, green, water, borders, buildings, streets and rails.
pub fn draw(cr: *c.cairo_t, tile: *const mvt.Tile, spec: Spec) void {
    const pal = Palette.of(spec.look);
    const z = spec.zoom;
    const transit_style = spec.look.style == .transit;
    set(cr, pal.land, 1);
    c.cairo_paint(cr);
    c.cairo_set_line_join(cr, c.CAIRO_LINE_JOIN_ROUND);
    c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);

    // Built-up ground first, so the woods and lawns inside a city show on top of it.
    if (z < 13) if (tile.layer("landuse")) |layer| {
        const f: Frame = .init(cr, layer.extent, spec);
        set(cr, pal.urban, 1);
        for (layer.features) |feature| {
            if (feature.kind != .polygon or !is(feature.str("class"), .{ "residential", "suburb", "neighbourhood", "quarter" })) continue;
            if (f.rings(feature)) c.cairo_fill(cr);
        }
    };
    if (tile.layer("landcover")) |layer| {
        const f: Frame = .init(cr, layer.extent, spec);
        for (layer.features) |feature| {
            if (feature.kind != .polygon) continue;
            const class = feature.str("class");
            const rgb = if (is(class, .{"wood"})) pal.wood else if (is(class, .{"grass"})) pal.grass else if (is(class, .{"sand"})) pal.sand else if (is(class, .{"ice"})) pal.ice else if (is(class, .{"farmland"})) pal.farmland else if (is(class, .{"wetland"})) Rgb.mix(pal.grass, pal.water, 0.35) else continue;
            if (!f.rings(feature)) continue;
            // Far out, forests are a hint of green, not a blanket.
            set(cr, rgb, if (z < 9 and is(class, .{ "wood", "grass" })) 0.55 else 1);
            c.cairo_fill(cr);
        }
    }
    if (tile.layer("landuse")) |layer| {
        const f: Frame = .init(cr, layer.extent, spec);
        for (layer.features) |feature| {
            if (feature.kind != .polygon) continue;
            const class = feature.str("class");
            const rgb = if (is(class, .{ "hospital", "school", "university", "college", "kindergarten" })) pal.campus else if (is(class, .{ "industrial", "commercial", "retail", "railway", "garages", "military" })) pal.industrial else if (is(class, .{ "pitch", "playground", "track" })) pal.pitch else if (is(class, .{ "cemetery", "stadium", "zoo", "theme_park" })) pal.grass else if (is(class, .{"park"})) pal.park else continue;
            if (!f.rings(feature)) continue;
            set(cr, rgb, 1);
            c.cairo_fill(cr);
        }
    }
    if (tile.layer("park")) |layer| {
        const f: Frame = .init(cr, layer.extent, spec);
        for (layer.features) |feature| {
            // A protected area is often a heritage zone over a dense old town, not green ground.
            if (feature.kind != .polygon or is(feature.str("class"), .{"protected_area"}) or !f.rings(feature)) continue;
            // National parks and reserves: a wash, so the land inside still reads.
            set(cr, pal.park, 0.45);
            c.cairo_fill(cr);
        }
    }
    if (tile.layer("aeroway")) |layer| {
        const f: Frame = .init(cr, layer.extent, spec);
        for (layer.features) |feature| {
            const class = feature.str("class");
            if (feature.kind == .polygon) {
                if (!f.rings(feature)) continue;
                set(cr, if (is(class, .{ "runway", "taxiway", "helipad" })) pal.runway else pal.airport, 1);
                c.cairo_fill(cr);
            } else if (feature.kind == .linestring and z >= 11) {
                const w = if (is(class, .{"runway"})) widthAt(z, &.{ .{ 11, 1.5 }, .{ 14, 8 }, .{ 17, 40 } }) else widthAt(z, &.{ .{ 12, 0.6 }, .{ 14, 2 }, .{ 17, 10 } });
                var any = false;
                for (feature.paths) |path| if (f.near(path, w)) {
                    f.trace(path, false);
                    any = true;
                };
                if (!any) continue;
                c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_BUTT);
                set(cr, pal.runway, 1);
                c.cairo_set_line_width(cr, w);
                c.cairo_stroke(cr);
                c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
            }
        }
    }
    if (tile.layer("water")) |layer| {
        const f: Frame = .init(cr, layer.extent, spec);
        set(cr, pal.water, 1);
        for (layer.features) |feature| {
            if (feature.kind != .polygon) continue;
            if (feature.str("brunnel").len != 0) continue;
            if (!f.rings(feature)) continue;
            // Filled piece by piece: neighbours overlap a hair, so no seam shows between them.
            c.cairo_fill_preserve(cr);
            c.cairo_set_line_width(cr, 0.6);
            c.cairo_stroke(cr);
        }
    }
    if (tile.layer("waterway")) |layer| {
        const f: Frame = .init(cr, layer.extent, spec);
        set(cr, pal.water, 1);
        for (layer.features) |feature| {
            if (feature.kind != .linestring or feature.str("brunnel").len != 0) continue;
            const class = feature.str("class");
            const w = if (is(class, .{"river"})) widthAt(z, &.{ .{ 8, 0.7 }, .{ 12, 1.6 }, .{ 16, 5 } }) else if (is(class, .{"canal"})) widthAt(z, &.{ .{ 11, 0.6 }, .{ 16, 3 } }) else widthAt(z, &.{ .{ 12, 0.5 }, .{ 16, 2 } });
            if (w == 0) continue;
            var any = false;
            for (feature.paths) |path| if (f.near(path, w)) {
                f.trace(path, false);
                any = true;
            };
            if (!any) continue;
            c.cairo_set_line_width(cr, w);
            c.cairo_stroke(cr);
        }
    }
    if (tile.layer("boundary")) |layer| drawBorders(cr, layer, spec, pal);
    // Streets under the buildings, as on the ground; tunnels fainter, bridges on top.
    if (tile.layer("transportation")) |layer| {
        drawRoadAreas(cr, layer, spec, pal);
        drawRoads(cr, layer, spec, pal, .tunnel);
        drawRoads(cr, layer, spec, pal, .ground);
    }
    if (z >= 14) if (tile.layer("building")) |layer| drawBuildings(cr, layer, spec, pal);
    if (tile.layer("transportation")) |layer| {
        drawRoads(cr, layer, spec, pal, .bridge);
        drawRails(cr, layer, spec, pal, transit_style);
        if (z >= 16) drawArrows(cr, layer, spec, pal);
    }
}

fn drawBorders(cr: *c.cairo_t, layer: mvt.Layer, spec: Spec, pal: *const Palette) void {
    const f: Frame = .init(cr, layer.extent, spec);
    const z = spec.zoom;
    for (layer.features) |feature| {
        if (feature.kind != .linestring) continue;
        const level = feature.number("admin_level") orelse continue;
        // Lines out at sea are not borders anyone can stand on.
        if ((feature.number("maritime") orelse 0) != 0) continue;
        const country = level <= 2;
        if (!country and (level > 4 or z < 3)) continue;
        const w: f32 = if (country) widthAt(z, &.{ .{ 0, 0.8 }, .{ 4, 1.2 }, .{ 8, 1.8 }, .{ 12, 2.4 } }) else widthAt(z, &.{ .{ 3, 0.5 }, .{ 6, 0.9 }, .{ 12, 1.5 } });
        var any = false;
        for (feature.paths) |path| if (f.near(path, 2)) {
            f.trace(path, false);
            any = true;
        };
        if (!any) continue;
        const disputed = (feature.number("disputed") orelse 0) != 0;
        if (!country or disputed) {
            const dash = [_]f64{ w * 3, w * 2.5 };
            c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_BUTT);
            c.cairo_set_dash(cr, &dash, dash.len, 0);
        }
        set(cr, if (country) pal.border else pal.border_minor, if (country) 0.85 else 0.8);
        c.cairo_set_line_width(cr, w);
        c.cairo_stroke(cr);
        c.cairo_set_dash(cr, null, 0, 0);
        c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
    }
}

/// Squares, platforms and piers: ground you walk on, drawn as areas.
fn drawRoadAreas(cr: *c.cairo_t, layer: mvt.Layer, spec: Spec, pal: *const Palette) void {
    if (spec.zoom < 13) return;
    const f: Frame = .init(cr, layer.extent, spec);
    for (layer.features) |feature| {
        if (feature.kind != .polygon) continue;
        if (!f.rings(feature)) continue;
        const class = feature.str("class");
        set(cr, if (is(class, .{"pier"})) pal.land else if (is(class, .{"bridge"})) pal.road_casing else Rgb.mix(pal.land, pal.road, 0.55), 1);
        c.cairo_fill(cr);
    }
}

const Deck = enum { tunnel, ground, bridge };

fn deckOf(feature: mvt.Feature) Deck {
    const brunnel = feature.str("brunnel");
    return if (is(brunnel, .{"tunnel"})) .tunnel else if (is(brunnel, .{"bridge"})) .bridge else .ground;
}

/// One level of streets: all the edges first, then the surfaces, lesser streets
/// first so a main road runs unbroken across its side streets.
fn drawRoads(cr: *c.cairo_t, layer: mvt.Layer, spec: Spec, pal: *const Palette, deck: Deck) void {
    const f: Frame = .init(cr, layer.extent, spec);
    const z = spec.zoom;
    const order = [_]RoadKind{ .path, .service, .minor, .arterial, .major, .highway };
    const fade: f64 = if (deck == .tunnel) 0.45 else 1;
    for ([_]bool{ true, false }) |casing| {
        for (order) |kind| {
            // Colour is for the roads that carry you across town; the rest are white.
            const fill = switch (kind) {
                .highway => pal.highway,
                .major => pal.arterial,
                .path => pal.path,
                else => pal.road,
            };
            const edge = switch (kind) {
                .highway => pal.highway_casing,
                .major => pal.arterial_casing,
                else => pal.road_casing,
            };
            var any = false;
            var width: f32 = 0;
            for (layer.features) |feature| {
                if (feature.kind != .linestring) continue;
                const class = feature.str("class");
                if (roadKind(class) != kind or deckOf(feature) != deck) continue;
                const subclass = feature.str("subclass");
                if (kind == .path and is(subclass, .{"platform"})) continue;
                const ramp = (feature.number("ramp") orelse 0) != 0;
                const w = roadWidth(kind, z, ramp);
                if (w == 0) continue;
                // Cairo strokes one width at a time: ramps are narrower, so they go out first.
                if (any and w != width) {
                    strokeRoad(cr, kind, casing, width, fill, edge, fade, z);
                    any = false;
                }
                width = w;
                for (feature.paths) |path| if (f.near(path, w + 2)) {
                    f.trace(path, false);
                    any = true;
                };
            }
            if (any) strokeRoad(cr, kind, casing, width, fill, edge, fade, z);
        }
    }
}

fn strokeRoad(cr: *c.cairo_t, kind: RoadKind, casing: bool, w: f32, fill: Rgb, edge: Rgb, fade: f64, z: f32) void {
    if (kind == .path) {
        // Footpaths: a dotted line, no edge.
        if (casing) return c.cairo_new_path(cr);
        const dash = [_]f64{ w * 1.6, w * 1.9 };
        c.cairo_set_dash(cr, &dash, dash.len, 0);
        set(cr, fill, fade);
        c.cairo_set_line_width(cr, w);
        c.cairo_stroke(cr);
        c.cairo_set_dash(cr, null, 0, 0);
        return;
    }
    if (casing) {
        // A thin line has no room for an edge; it would only thicken it.
        const rim: f32 = if (w < 1.4) 0 else if (z < 12) 0.7 else 1.0;
        if (rim == 0) return c.cairo_new_path(cr);
        set(cr, edge, fade);
        c.cairo_set_line_width(cr, w + 2 * rim);
        c.cairo_stroke(cr);
        return;
    }
    set(cr, fill, fade);
    c.cairo_set_line_width(cr, w);
    c.cairo_stroke(cr);
}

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
            .metro => pal.metro,
            .light_rail => pal.light_rail,
            .tram => pal.tram,
            .ferry => pal.ferry,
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
    return switch (roadKind(feature.str("class"))) {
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

/// How wide a line of a kind is drawn. In the transit look the lines are what
/// the map is for, yet none grows as wide as the line of the trip being planned.
fn rideWidth(mode: Mode, zoom: f32, transit_style: bool) f32 {
    if (!transit_style) return roadWidth(switch (mode) {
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
        set(cr, pal.ferry, alpha);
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

fn drawRails(cr: *c.cairo_t, layer: mvt.Layer, spec: Spec, pal: *const Palette, transit_style: bool) void {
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
                if ((deckOf(feature) == .tunnel) != tunnels) continue;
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

/// Footprints, and from close in a little depth: a shade on the side away from
/// the light, longer for a taller building.
fn drawBuildings(cr: *c.cairo_t, layer: mvt.Layer, spec: Spec, pal: *const Palette) void {
    const f: Frame = .init(cr, layer.extent, spec);
    const z = spec.zoom;
    const alpha: f64 = if (z < 15) 0.6 else 1;
    if (z >= 16) {
        const per_metre = widthAt(z, &.{ .{ 16, 0.035 }, .{ 19, 0.14 } });
        for (layer.features) |feature| {
            if (feature.kind != .polygon) continue;
            const height = feature.number("render_height") orelse 0;
            if (height < 6) continue;
            var any = false;
            for (feature.paths) |ring| any = any or f.near(ring, 12);
            if (!any) continue;
            const lift = std.math.clamp(height * per_metre, 0.8, 9);
            c.cairo_save(cr);
            c.cairo_translate(cr, lift * 0.55, lift);
            for (feature.paths) |ring| f.trace(ring, true);
            set(cr, pal.building_shade, 0.38);
            c.cairo_fill(cr);
            c.cairo_restore(cr);
        }
    }
    var any = false;
    for (layer.features) |feature| {
        if (feature.kind != .polygon) continue;
        if (f.rings(feature)) any = true;
    }
    if (!any) return;
    set(cr, pal.building, alpha);
    c.cairo_fill_preserve(cr);
    if (z >= 15) {
        set(cr, pal.building_edge, 1);
        c.cairo_set_line_width(cr, 0.7);
        c.cairo_stroke(cr);
    } else c.cairo_new_path(cr);
}

/// One-way streets get small arrowheads along them, close in.
fn drawArrows(cr: *c.cairo_t, layer: mvt.Layer, spec: Spec, pal: *const Palette) void {
    const f: Frame = .init(cr, layer.extent, spec);
    const z = spec.zoom;
    const gap: f64 = 150;
    for (layer.features) |feature| {
        if (feature.kind != .linestring) continue;
        const way = feature.number("oneway") orelse 0;
        if (way == 0) continue;
        const kind = roadKind(feature.str("class"));
        if (kind == .path or kind == .rail or kind == .transit or kind == .ferry or kind == .none or kind == .highway) continue;
        const w = roadWidth(kind, z, false);
        if (w < 5) continue;
        const size = @min(w * 0.32, 4.5);
        for (feature.paths) |path| {
            if (!f.near(path, 4)) continue;
            // Arrow spots are counted from the line's own start, so the pictures either
            // side of a tile edge agree on where they fall.
            var walked: f64 = 0;
            var next: f64 = gap / 2;
            for (path[0 .. path.len - 1], path[1..]) |a, b| {
                const ax = f.x(a);
                const ay = f.y(a);
                const dx = f.x(b) - ax;
                const dy = f.y(b) - ay;
                const len = std.math.hypot(dx, dy);
                if (len == 0) continue;
                while (next <= walked + len) : (next += gap) {
                    const part = (next - walked) / len;
                    const px = ax + dx * part;
                    const py = ay + dy * part;
                    if (px < -8 or py < -8 or px > f.side + 8 or py > f.side + 8) continue;
                    const dir: f64 = if (way < 0) -1 else 1;
                    const ux = dx / len * dir;
                    const uy = dy / len * dir;
                    c.cairo_move_to(cr, px - ux * size - uy * size * 0.8, py - uy * size + ux * size * 0.8);
                    c.cairo_line_to(cr, px + ux * size, py + uy * size);
                    c.cairo_line_to(cr, px - ux * size + uy * size * 0.8, py - uy * size - ux * size * 0.8);
                }
                walked += len;
            }
        }
    }
    set(cr, pal.arrow, 0.9);
    c.cairo_set_line_width(cr, 1.1);
    c.cairo_stroke(cr);
}

// ---------------------------------------------------------------------------
// Names

pub const LabelKind = enum(u8) {
    continent,
    country,
    state,
    city,
    town,
    village,
    suburb,
    ocean,
    water,
    park,
    peak,
    airport,
    station,
    /// One of the world's best-known sights, from `landmarks.zig`.
    landmark,
    poi,
    /// A main road's number in a small plate.
    shield,
    highway,
    road,
    street,

    /// Lower is placed first when names compete for room.
    pub fn order(kind: LabelKind) u8 {
        return switch (kind) {
            .country, .continent => 0,
            .city => 1,
            .state, .ocean => 2,
            .town => 3,
            .station, .airport, .landmark => 4,
            .shield, .highway => 5,
            .suburb, .village => 6,
            .road => 7,
            .water, .park, .peak => 8,
            .street => 9,
            .poi => 10,
        };
    }

    /// Names drawn along a line rather than at a spot.
    pub fn along(kind: LabelKind) bool {
        return kind == .highway or kind == .road or kind == .street;
    }
};

/// What a point of interest is, for its symbol's colour.
pub const PoiGroup = enum(u8) { none, food, shop, lodging, culture, park, transit, health, learning, civic };

pub const Label = struct {
    kind: LabelKind,
    group: PoiGroup = .none,
    /// OpenMapTiles' own importance within the kind; lower matters more.
    rank: u8,
    /// Where it sits, as fractions of the world's Mercator square.
    x: f64,
    y: f64,
    /// For names along a line: its direction (kept upright), and how many
    /// pixels of straight-enough line there are at the picture's own zoom.
    angle: f32 = 0,
    room: f32 = 0,
    text: []const u8,
    /// The name in its own script, when that differs.
    local: []const u8 = "",
    /// Text and kind in one number, for telling the same name apart from others.
    id: u64 = 0,
    /// Filled in by the view the first time it measures the name.
    w: f32 = 0,
    h: f32 = 0,
};

/// A street's name as maps print it: "Northwest 6th Avenue" as "NW 6th Ave".
/// Only a leading compass word and a final street word are shortened, and only
/// these English ones, so "Avenue des Champs-Élysées" and "Calle Mayor" are
/// left alone. The words are the ones the bundled Portland map was built with
/// (`tools/build_fixture.py`), so a street reads the same on both.
fn shortStreet(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    // Compass words lead a name, street words end one. ("West" and "East" stay
    // long, as the bundled map has them.)
    const leads = [_][2][]const u8{
        .{ "Southwest", "SW" }, .{ "Northwest", "NW" }, .{ "Southeast", "SE" }, .{ "Northeast", "NE" },
        .{ "North", "N" },      .{ "South", "S" },
    };
    const ends = [_][2][]const u8{
        .{ "Street", "St" }, .{ "Avenue", "Ave" }, .{ "Boulevard", "Blvd" }, .{ "Parkway", "Pkwy" },
        .{ "Drive", "Dr" },  .{ "Road", "Rd" },    .{ "Place", "Pl" },       .{ "Court", "Ct" },
    };
    const first_end = std.mem.findScalar(u8, name, ' ') orelse return a.dupe(u8, name);
    const last_start = std.mem.findScalarLast(u8, name, ' ').? + 1;
    var first = name[0..first_end];
    var last = name[last_start..];
    for (leads) |pair| {
        if (std.mem.eql(u8, first, pair[0])) first = pair[1];
    }
    for (ends) |pair| {
        if (std.mem.eql(u8, last, pair[0])) last = pair[1];
    }
    return std.mem.concat(a, u8, &.{ first, name[first_end..last_start], last });
}

test "street names are shortened at their ends only, and only the English words" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("NW 6th Ave", try shortStreet(a, "Northwest 6th Avenue"));
    try testing.expectEqualStrings("W Burnside St", try shortStreet(a, "W Burnside St"));
    try testing.expectEqualStrings("West Burnside St", try shortStreet(a, "West Burnside Street"));
    try testing.expectEqualStrings("Avenue des Champs-Élysées", try shortStreet(a, "Avenue des Champs-Élysées"));
    try testing.expectEqualStrings("Broadway", try shortStreet(a, "Broadway"));
    try testing.expectEqualStrings("Street Rd", try shortStreet(a, "Street Road"));
    try testing.expectEqualStrings("N Avenue Rd", try shortStreet(a, "North Avenue Road"));
}

/// The names for one picture. Owns their text.
pub const Labels = struct {
    arena: std.heap.ArenaAllocator,
    items: []Label = &.{},

    pub fn deinit(self: *Labels) void {
        self.arena.deinit();
    }

    pub fn bytes(self: *const Labels) usize {
        return self.arena.queryCapacity();
    }
};

/// Which language's names to prefer, as a tile key ("name:en"), from the user's locale.
pub const Language = struct {
    key_buf: [16]u8 = undefined,
    key_len: u8 = 0,

    pub fn from(locale: []const u8) Language {
        var lang: Language = .{};
        var n: usize = 0;
        while (n < locale.len and n < 3 and std.ascii.isAlphabetic(locale[n])) n += 1;
        if (n < 2 or std.ascii.eqlIgnoreCase(locale[0..n], "C")) return .en;
        const made = std.fmt.bufPrint(&lang.key_buf, "name:{s}", .{locale[0..n]}) catch return .en;
        for (lang.key_buf[5..made.len]) |*ch| ch.* = std.ascii.toLower(ch.*);
        lang.key_len = @intCast(made.len);
        return lang;
    }

    pub const en: Language = blk: {
        var lang: Language = .{};
        @memcpy(lang.key_buf[0..7], "name:en");
        lang.key_len = 7;
        break :blk lang;
    };

    fn key(lang: *const Language) []const u8 {
        return lang.key_buf[0..lang.key_len];
    }
};

const Names = struct { text: []const u8, local: []const u8 };

/// The name to show: the user's language, else a Latin-script name, else the
/// local one. `local` is the name in its own script when that is different.
/// Whether a name is written outside the Latin alphabet (Greek onwards in Unicode).
fn otherScript(name: []const u8) bool {
    var it: std.unicode.Utf8Iterator = .{ .bytes = name, .i = 0 };
    while (it.nextCodepoint()) |cp| if (cp >= 0x370) return true;
    return false;
}

fn namesOf(feature: mvt.Feature, lang: *const Language) Names {
    var text = feature.str(lang.key());
    if (text.len == 0) text = feature.str("name:en");
    if (text.len == 0) text = feature.str("name:latin");
    var own = feature.str("name:nonlatin");
    // The tile store keeps only the local name and the user's language, so the
    // local name stands in when it is written in another script.
    if (own.len == 0 and otherScript(feature.str("name"))) own = feature.str("name");
    if (text.len == 0) text = feature.str("name");
    return .{ .text = text, .local = if (own.len != 0 and !std.mem.eql(u8, own, text)) own else "" };
}

fn poiGroup(class: []const u8, subclass: []const u8) PoiGroup {
    if (is(class, .{ "restaurant", "fast_food", "cafe", "bar", "beer", "ice_cream", "bakery" })) return .food;
    if (is(class, .{ "shop", "grocery", "clothing_store", "alcohol_shop", "music", "library" }) and !is(subclass, .{"library"})) return .shop;
    if (is(class, .{"lodging"})) return .lodging;
    if (is(class, .{ "museum", "art_gallery", "attraction", "castle", "monument", "theatre", "cinema", "place_of_worship", "stadium", "zoo", "aquarium" })) return .culture;
    if (is(class, .{ "park", "garden", "golf", "campsite", "playground", "pitch" })) return .park;
    if (is(class, .{ "railway", "bus", "ferry_terminal", "aerialway", "airport" })) return .transit;
    if (is(class, .{ "hospital", "pharmacy", "doctors", "dentist" })) return .health;
    if (is(class, .{ "college", "school", "library" })) return .learning;
    if (is(class, .{ "town_hall", "police", "post", "fire_station", "embassy" })) return .civic;
    return .none;
}

/// Collects the names for the piece of ground `spec` covers. `source` is the
/// tile `tile` was loaded as.
/// Countries by land area, largest first (ISO 3166 two-letter codes): the order
/// they claim room for their names in. Anything not listed follows, by tile rank.
const countries_by_size = "RU CA US CN BR AU IN AR KZ DZ CD SA MX ID SD LY IR MN PE TD NE AO ML ZA CO ET BO MR EG TZ NG VE PK NA MZ TR CL ZM MM AF SO CF UA MG BW KE FR YE TH ES TM CM PG SE UZ MA IQ PY ZW JP DE CG FI VN MY NO CI PL OM IT PH EC BF NZ GA GN GB UG GH RO LA GY BY KG SN SY KH UY";

fn countryOrder(iso: []const u8, rank: f64) u8 {
    if (iso.len == 2) {
        var i: usize = 0;
        while (i + 2 <= countries_by_size.len) : (i += 3) {
            if (std.ascii.eqlIgnoreCase(countries_by_size[i..][0..2], iso)) return @intCast(i / 3);
        }
    }
    return @intFromFloat(std.math.clamp(100 + rank, 100, 255));
}

pub fn labels(gpa: std.mem.Allocator, tile: *const mvt.Tile, source: wt.mercator.TileCoord, spec: Spec, lang: *const Language) !Labels {
    var out: Labels = .{ .arena = .init(gpa) };
    errdefer out.deinit();
    const a = out.arena.allocator();
    var list: std.ArrayList(Label) = .empty;
    const z = spec.zoom;
    const n: f64 = @floatFromInt(@as(u32, 1) << @intCast(source.z));
    const transit_style = spec.look.style == .transit;

    const Spot = struct {
        fx: f64,
        fy: f64,
        frac: f64,
        n: f64,
        sx: f64,
        sy: f64,

        /// A tile point as fractions of its source tile, if this picture owns it.
        fn inside(s: @This(), p: mvt.Point, extent: u32) ?[2]f64 {
            const e: f64 = @floatFromInt(extent);
            const u = @as(f64, @floatFromInt(p.x)) / e;
            const v = @as(f64, @floatFromInt(p.y)) / e;
            if (u < s.fx or v < s.fy or u >= s.fx + s.frac or v >= s.fy + s.frac) return null;
            return .{ (s.sx + u) / s.n, (s.sy + v) / s.n };
        }
    };
    const spot: Spot = .{ .fx = spec.fx, .fy = spec.fy, .frac = spec.frac, .n = n, .sx = @floatFromInt(source.x), .sy = @floatFromInt(source.y) };

    if (tile.layer("place")) |layer| for (layer.features) |feature| {
        if (feature.kind != .point or feature.paths.len == 0 or feature.paths[0].len == 0) continue;
        const class = feature.str("class");
        const rank: f64 = feature.number("rank") orelse 99;
        const kind: LabelKind = if (is(class, .{"continent"})) (if (z < 1.5) .continent else continue) else if (is(class, .{"country"})) (if (z <= 7.5 and rank <= z + 1.5) .country else continue) else if (is(class, .{ "state", "province" })) (if (z >= 4 and z <= 8.5 and rank <= z - 1) .state else continue) else if (is(class, .{"city"})) .city else if (is(class, .{"town"})) .town else if (is(class, .{ "village", "hamlet", "isolated_dwelling" })) (if (z >= 11) .village else continue) else if (is(class, .{ "suburb", "quarter", "neighbourhood" })) (if (z >= 12 and (z >= 14 or !is(class, .{"neighbourhood"}))) .suburb else continue) else if (is(class, .{ "island", "islet" })) (if (z >= 9) .village else continue) else continue;
        const at = spot.inside(feature.paths[0][0], layer.extent) orelse continue;
        const names = namesOf(feature, lang);
        if (names.text.len == 0) continue;
        // The city's own name means nothing once a few blocks fill the window.
        if (kind == .city and (z < 2.5 or z >= 14.5) or kind == .town and z >= 15.5) continue;
        // Capitals come first among cities of a rank; countries go by size, since
        // the tile gives Belgium and Germany the same rank.
        const capital = (feature.number("capital") orelse 9) <= 2;
        try list.append(a, .{
            .kind = kind,
            .rank = if (kind == .country) countryOrder(feature.str("iso_a2"), rank) else @intFromFloat(std.math.clamp(rank * 2 + @as(f64, if (capital) 0 else 1), 0, 255)),
            .x = at[0],
            .y = at[1],
            .text = try a.dupe(u8, names.text),
            // Far out there is room for a country or for its second line, not both.
            .local = if (kind == .suburb or kind == .village or kind == .country and z < 3.5) "" else try a.dupe(u8, names.local),
        });
    };
    if (tile.layer("water_name")) |layer| for (layer.features) |feature| {
        if (feature.kind != .point or feature.paths.len == 0 or feature.paths[0].len == 0) continue;
        const class = feature.str("class");
        const at = spot.inside(feature.paths[0][0], layer.extent) orelse continue;
        const names = namesOf(feature, lang);
        if (names.text.len == 0) continue;
        try list.append(a, .{ .kind = if (is(class, .{ "ocean", "sea" })) .ocean else .water, .rank = if (is(class, .{"ocean"})) 0 else 1, .x = at[0], .y = at[1], .text = try a.dupe(u8, names.text) });
    };
    if (z >= 8) if (tile.layer("park")) |layer| for (layer.features) |feature| {
        if (feature.kind != .point or feature.paths.len == 0 or feature.paths[0].len == 0) continue;
        const at = spot.inside(feature.paths[0][0], layer.extent) orelse continue;
        const names = namesOf(feature, lang);
        if (names.text.len == 0) continue;
        const rank: f64 = feature.number("rank") orelse 9;
        try list.append(a, .{ .kind = .park, .rank = @intFromFloat(std.math.clamp(rank, 0, 255)), .x = at[0], .y = at[1], .text = try a.dupe(u8, names.text) });
    };
    if (z >= 11) if (tile.layer("mountain_peak")) |layer| for (layer.features) |feature| {
        if (feature.kind != .point or feature.paths.len == 0 or feature.paths[0].len == 0) continue;
        const at = spot.inside(feature.paths[0][0], layer.extent) orelse continue;
        const names = namesOf(feature, lang);
        if (names.text.len == 0) continue;
        const rank: f64 = feature.number("rank") orelse 9;
        const text = if (feature.number("ele")) |ele| try std.fmt.allocPrint(a, "{s}\n{d:.0} m", .{ names.text, ele }) else try a.dupe(u8, names.text);
        try list.append(a, .{ .kind = .peak, .rank = @intFromFloat(std.math.clamp(rank, 0, 255)), .x = at[0], .y = at[1], .text = text });
    };
    if (z >= 9) if (tile.layer("aerodrome_label")) |layer| for (layer.features) |feature| {
        if (feature.kind != .point or feature.paths.len == 0 or feature.paths[0].len == 0) continue;
        const at = spot.inside(feature.paths[0][0], layer.extent) orelse continue;
        const names = namesOf(feature, lang);
        if (names.text.len == 0) continue;
        const international = is(feature.str("class"), .{"international"});
        if (!international and z < 11) continue;
        try list.append(a, .{ .kind = .airport, .group = .transit, .rank = if (international) 0 else 1, .x = at[0], .y = at[1], .text = try a.dupe(u8, names.text) });
    };
    if (z >= 12) if (tile.layer("poi")) |layer| for (layer.features) |feature| {
        if (feature.kind != .point or feature.paths.len == 0 or feature.paths[0].len == 0) continue;
        const class = feature.str("class");
        const subclass = feature.str("subclass");
        const rank: f64 = feature.number("rank") orelse 99;
        const station = is(class, .{"railway"}) and is(subclass, .{ "station", "subway", "halt", "tram_stop", "light_rail" });
        const bus = is(class, .{"bus"});
        if (station) {
            // Main stations from the metro view, the metro from the neighbourhood
            // view, tram stops only close in. The transit look names them a step
            // sooner, but only beside a line this map can draw: a metro or tram
            // stop whose tracks are not in the data waits its turn as in any other
            // look, so no stop stands out on a line that is not there. Mainline
            // stations are kept either way.
            const main = is(subclass, .{"station"});
            const early: f32 = if (transit_style and (main or ridden(tile.layer("transportation"), feature.paths[0][0], !is(subclass, .{"halt"})))) 1 else 0;
            if (main and z + early < 13 and rank > 3) continue;
            if (!main and z + early < 14) continue;
            if (!main and z + early < 15 and rank > 12) continue;
            if (is(subclass, .{ "tram_stop", "halt" }) and z + early < 16) continue;
        } else {
            // Few places, chosen well: the best-known first, more with each zoom.
            const limit: f64 = if (z < 14) 0 else if (z < 15) 4 else if (z < 16) 12 else if (z < 17) 40 else if (z < 18) 120 else 999;
            if (bus) {
                // Bus stops only close up; the transit look brings every one of them in a step
                // sooner. They are placed after every station's name and give way to it.
                if (z < @as(f32, if (transit_style) 16 else 17)) continue;
                if (!transit_style and rank > limit) continue;
            } else if (rank > limit or transit_style and z < 16) continue;
            if (is(subclass, .{ "post_box", "parcel_locker", "bench", "waste_basket", "recycling", "vending_machine", "bicycle_parking", "parking" })) continue;
        }
        const at = spot.inside(feature.paths[0][0], layer.extent) orelse continue;
        const names = namesOf(feature, lang);
        if (names.text.len == 0) continue;
        try list.append(a, .{
            .kind = if (station) .station else .poi,
            .group = if (station) .transit else poiGroup(class, subclass),
            .rank = @intFromFloat(std.math.clamp(rank, 0, 255)),
            .x = at[0],
            .y = at[1],
            .text = try a.dupe(u8, names.text),
            .local = if (station) try a.dupe(u8, names.local) else "",
        });
    };
    // The sights everyone knows, from the city view on.
    if (z >= 13) for (&landmarks.all) |*sight| {
        const at = sight.unit();
        const u = at[0] * n - spot.sx;
        const v = at[1] * n - spot.sy;
        if (u < spot.fx or v < spot.fy or u >= spot.fx + spot.frac or v >= spot.fy + spot.frac) continue;
        try list.append(a, .{ .kind = .landmark, .group = .culture, .rank = 0, .x = at[0], .y = at[1], .text = sight.name });
    };
    // Motorway and trunk road numbers, from the regional view until street names take over.
    if (z >= 8 and z < 15) if (tile.layer("transportation_name")) |layer| {
        for (layer.features) |feature| {
            if (feature.kind != .linestring or roadKind(feature.str("class")) != .highway) continue;
            var ref = feature.str("ref");
            if (std.mem.findScalar(u8, ref, ';')) |end| ref = ref[0..end];
            if (ref.len == 0 or ref.len > 6) continue;
            for (feature.paths) |path| {
                if (path.len < 2) continue;
                // A third of the way along, so it does not sit on the road's name in the middle.
                const first = path[(path.len - 1) / 3];
                const at = spot.inside(first, layer.extent) orelse continue;
                try list.append(a, .{ .kind = .shield, .rank = 0, .x = at[0], .y = at[1], .text = try a.dupe(u8, ref) });
            }
        }
    };
    if (z >= 10) if (tile.layer("transportation_name")) |layer| {
        const e: f64 = @floatFromInt(layer.extent);
        const px_per_unit = spec.side / (spec.frac * e);
        for (layer.features) |feature| {
            if (feature.kind != .linestring) continue;
            const kind_of = roadKind(feature.str("class"));
            const kind: LabelKind = switch (kind_of) {
                .highway, .major => .highway,
                .arterial => if (z >= 12) .road else continue,
                .minor => if (z >= 14) .street else continue,
                .service, .path => if (z >= 16) .street else continue,
                else => continue,
            };
            const names = namesOf(feature, lang);
            if (names.text.len == 0) continue;
            // The longest nearly straight run is where a name reads best.
            for (feature.paths) |path| {
                var best_len: f64 = 0;
                var best: [2]usize = .{ 0, 0 };
                var start: usize = 0;
                var run: f64 = 0;
                var i: usize = 1;
                while (i < path.len) : (i += 1) {
                    const seg = std.math.hypot(@as(f64, @floatFromInt(path[i].x - path[i - 1].x)), @as(f64, @floatFromInt(path[i].y - path[i - 1].y)));
                    const bends = i >= 2 and i - 1 > start and turn(path[i - 2], path[i - 1], path[i]) > 0.35;
                    if (bends) {
                        start = i - 1;
                        run = 0;
                    }
                    run += seg;
                    if (run > best_len) {
                        best_len = run;
                        best = .{ start, i };
                    }
                }
                const room = best_len * px_per_unit;
                if (room < 40) continue;
                // The middle of that run, by distance.
                var left = best_len / 2;
                var mid = path[best[0]];
                var dir: [2]f64 = .{ 1, 0 };
                i = best[0] + 1;
                while (i <= best[1]) : (i += 1) {
                    const dx: f64 = @floatFromInt(path[i].x - path[i - 1].x);
                    const dy: f64 = @floatFromInt(path[i].y - path[i - 1].y);
                    const seg = std.math.hypot(dx, dy);
                    if (seg >= left and seg > 0) {
                        const part = left / seg;
                        mid = .{ .x = path[i - 1].x + @as(i32, @intFromFloat(dx * part)), .y = path[i - 1].y + @as(i32, @intFromFloat(dy * part)) };
                        dir = .{ dx, dy };
                        break;
                    }
                    left -= seg;
                }
                const at = spot.inside(mid, layer.extent) orelse continue;
                // The overall lie of the run, turned so the name is never upside down.
                const ex: f64 = @floatFromInt(path[best[1]].x - path[best[0]].x);
                const ey: f64 = @floatFromInt(path[best[1]].y - path[best[0]].y);
                var angle = if (ex == 0 and ey == 0) std.math.atan2(dir[1], dir[0]) else std.math.atan2(ey, ex);
                if (angle > std.math.pi / 2.0) angle -= std.math.pi;
                if (angle < -std.math.pi / 2.0) angle += std.math.pi;
                try list.append(a, .{
                    .kind = kind,
                    .rank = switch (kind_of) {
                        .highway => 0,
                        .major => 1,
                        .arterial => 2,
                        .minor => 3,
                        else => 4,
                    },
                    .x = at[0],
                    .y = at[1],
                    .angle = @floatCast(angle),
                    .room = @floatCast(room),
                    .text = try shortStreet(a, names.text),
                });
            }
        }
    };
    for (list.items) |*label| {
        var hash: std.hash.Wyhash = .init(@backingInt(label.kind));
        hash.update(label.text);
        label.id = hash.final();
    }
    out.items = list.items;
    return out;
}

/// How sharply the line turns at `b`, in radians.
fn turn(a: mvt.Point, b: mvt.Point, d: mvt.Point) f64 {
    const ax: f64 = @floatFromInt(b.x - a.x);
    const ay: f64 = @floatFromInt(b.y - a.y);
    const bx: f64 = @floatFromInt(d.x - b.x);
    const by: f64 = @floatFromInt(d.y - b.y);
    return @abs(std.math.atan2(ax * by - ay * bx, ax * bx + ay * by));
}

// ---------------------------------------------------------------------------

const tile_fixtures = @import("tile_fixtures");
const testing = std.testing;

/// Draws a capture into a plain picture and returns it, for the tests below.
const Shot = struct {
    surface: *c.cairo_surface_t,
    const side = 512;

    fn take(bytes: []const u8, spec: Spec) !Shot {
        var tile = try mvt.decode(testing.allocator, bytes);
        defer tile.deinit();
        const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_RGB24, side, side).?;
        const cr = c.cairo_create(surface).?;
        defer c.cairo_destroy(cr);
        var s = spec;
        s.side = side;
        draw(cr, &tile, s);
        try testing.expectEqual(@as(c_uint, c.CAIRO_STATUS_SUCCESS), c.cairo_status(cr));
        c.cairo_surface_flush(surface);
        return .{ .surface = surface };
    }

    fn deinit(shot: *Shot) void {
        c.cairo_surface_destroy(shot.surface);
    }

    fn pixels(shot: *const Shot) []const u8 {
        return c.cairo_image_surface_get_data(shot.surface)[0 .. side * side * 4];
    }

    /// The share of pixels within a little of `rgb`.
    fn share(shot: *const Shot, rgb: Rgb) f64 {
        const px = shot.pixels();
        var hits: usize = 0;
        var i: usize = 0;
        while (i < px.len) : (i += 4) {
            const db = @abs(@as(f64, @floatFromInt(px[i])) / 255 - rgb.b);
            const dg = @abs(@as(f64, @floatFromInt(px[i + 1])) / 255 - rgb.g);
            const dr = @abs(@as(f64, @floatFromInt(px[i + 2])) / 255 - rgb.r);
            if (db + dg + dr < 0.03) hits += 1;
        }
        return @as(f64, @floatFromInt(hits)) / (side * side);
    }

    /// Average brightness, 0 to 1.
    fn light(shot: *const Shot) f64 {
        const px = shot.pixels();
        var sum: f64 = 0;
        var i: usize = 0;
        while (i < px.len) : (i += 4) sum += @as(f64, @floatFromInt(@as(u32, px[i]) + px[i + 1] + px[i + 2])) / 765;
        return sum / (side * side);
    }

    /// Saves the picture when `ZKIT_MAPS_SHOTS` names a folder, for looking at.
    fn save(shot: *const Shot, name: []const u8) void {
        const dir = c.g_getenv("ZKIT_MAPS_SHOTS") orelse return;
        var buf: [512]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }, 0) catch return;
        _ = c.cairo_surface_write_to_png(shot.surface, path.ptr);
    }
};

test "the world tile is mostly ocean and land, in every look, and dark is dark" {
    const world = tile_fixtures.bytes("world.pbf");
    for ([_]prefs.MapStyle{ .explore, .muted, .transit }) |style| {
        var light: Shot = try .take(world, .{ .zoom = 2, .look = .{ .style = style } });
        defer light.deinit();
        var dark: Shot = try .take(world, .{ .zoom = 2, .look = .{ .style = style, .dark = true } });
        defer dark.deinit();
        var name: [64]u8 = undefined;
        light.save(std.fmt.bufPrint(&name, "world-{t}-light", .{style}) catch unreachable);
        dark.save(std.fmt.bufPrint(&name, "world-{t}-dark", .{style}) catch unreachable);
        const pal = Palette.of(.{ .style = style });
        const night = Palette.of(.{ .style = style, .dark = true });
        // Tile 2/2/1 is Europe, Africa's north and western Asia: plenty of both.
        try testing.expect(light.share(pal.water) > 0.15);
        try testing.expect(light.share(pal.land) > 0.15);
        try testing.expect(dark.share(night.water) > 0.15);
        try testing.expect(dark.share(night.land) > 0.15);
        try testing.expect(light.light() > 0.75);
        try testing.expect(dark.light() < 0.25);
    }
}

test "city tiles draw streets and buildings; close in, one corner of the tile fills the picture" {
    inline for (.{ "tokyo", "paris", "portland" }) |city| {
        const bytes = tile_fixtures.bytes(city ++ ".pbf");
        const pal = Palette.of(.{});
        var whole: Shot = try .take(bytes, .{ .zoom = 14 });
        defer whole.deinit();
        whole.save(city ++ "-14");
        // Streets and buildings both take real room, and the ground still shows.
        try testing.expect(whole.share(pal.road) + whole.share(pal.arterial) + whole.share(pal.highway) > 0.03);
        try testing.expect(whole.share(pal.land) < 0.9);
        var close: Shot = try .take(bytes, .{ .zoom = 17, .fx = 0.75, .fy = 0.25, .frac = 0.125 });
        defer close.deinit();
        close.save(city ++ "-17");
        try testing.expect(close.share(pal.building) > 0.02);
        var dark: Shot = try .take(bytes, .{ .zoom = 15, .fx = 0.25, .fy = 0.25, .frac = 0.5, .look = .{ .dark = true } });
        defer dark.deinit();
        dark.save(city ++ "-15-dark");
        try testing.expect(dark.light() < 0.3);
        var transit: Shot = try .take(bytes, .{ .zoom = 14, .look = .{ .style = .transit } });
        defer transit.deinit();
        transit.save(city ++ "-14-transit");
    }
}

test "names: cities in the user's language with the local script beside, streets along their lines" {
    var tile = try mvt.decode(testing.allocator, tile_fixtures.bytes("tokyo.pbf"));
    defer tile.deinit();
    const source: wt.mercator.TileCoord = .{ .z = 14, .x = 14552, .y = 6451 };
    var found = try labels(testing.allocator, &tile, source, .{ .zoom = 14 }, &.en);
    defer found.deinit();
    var streets: usize = 0;
    var stations: usize = 0;
    var both_scripts: usize = 0;
    var pois: usize = 0;
    for (found.items) |label| {
        try testing.expect(label.text.len != 0 and label.id != 0);
        // Everything sits inside this tile's piece of the world.
        try testing.expect(label.x >= 14552.0 / 16384.0 and label.x < 14553.0 / 16384.0);
        try testing.expect(label.y >= 6451.0 / 16384.0 and label.y < 6452.0 / 16384.0);
        if (label.kind.along()) {
            streets += 1;
            try testing.expect(label.room >= 40);
            try testing.expect(label.angle >= -std.math.pi / 2.0 - 1e-3 and label.angle <= std.math.pi / 2.0 + 1e-3);
        }
        if (label.kind == .station) stations += 1;
        if (label.kind == .poi) pois += 1;
        if (label.local.len != 0) {
            both_scripts += 1;
            try testing.expect(!std.mem.eql(u8, label.local, label.text));
        }
    }
    try testing.expect(streets > 10);
    try testing.expect(stations > 3);
    try testing.expect(both_scripts > 3);
    // At this zoom only the best-known places are offered, not six thousand.
    try testing.expect(pois < 60);

    // The same ground in four pictures: each name belongs to exactly one of them.
    var total: usize = 0;
    for ([_][2]f64{ .{ 0, 0 }, .{ 0.5, 0 }, .{ 0, 0.5 }, .{ 0.5, 0.5 } }) |corner| {
        var quarter = try labels(testing.allocator, &tile, source, .{ .zoom = 14, .fx = corner[0], .fy = corner[1], .frac = 0.5, .side = 128 }, &.en);
        defer quarter.deinit();
        total += quarter.items.len;
    }
    try testing.expect(total <= found.items.len and total + 20 > found.items.len);

    // French names for a French reader, where the tile has them.
    try testing.expectEqualStrings("name:fr", Language.from("fr_FR.UTF-8").key());
    try testing.expectEqualStrings("name:en", Language.from("C").key());
    var world = try mvt.decode(testing.allocator, tile_fixtures.bytes("world.pbf"));
    defer world.deinit();
    const fr: Language = .from("fr_FR.UTF-8");
    var names = try labels(testing.allocator, &world, .{ .z = 2, .x = 2, .y = 1 }, .{ .zoom = 2 }, &fr);
    defer names.deinit();
    var germany = false;
    var states: usize = 0;
    for (names.items) |label| {
        if (label.kind == .country and std.mem.eql(u8, label.text, "Allemagne")) germany = true;
        if (label.kind == .state) states += 1;
    }
    try testing.expect(germany);
    // The world view names countries, not eleven hundred provinces.
    try testing.expectEqual(0, states);
    try testing.expect(names.items.len < 200);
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
                try testing.expect(shot.share(pal.metro) > 0.001);
                try testing.expect(shot.share(pal.ferry) > 0.0003);
                try testing.expectEqual(0, shot.share(pal.tram));
            }
            if (n == 2) {
                // Portland's yard and siding tracks are drawn thin and faint: at the
                // weight of the lines people ride, a third more of the picture would be rail.
                try testing.expect(shot.share(pal.rail) < 0.005);
                try testing.expect(shot.share(pal.tram) > 0.001);
                try testing.expect(shot.share(pal.light_rail) > 0.0001);
                try testing.expectEqual(0, shot.share(pal.metro));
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
