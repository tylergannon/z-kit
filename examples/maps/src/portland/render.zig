//! Draws the map with Cairo and Pango. Pure output: it reads a `pins.View` and paints.
//! The `cairo_t` is borrowed from GTK; everything created here is released here.
const std = @import("std");
const c = @import("c");
const geo = @import("../geo.zig");
const mapdata = @import("mapdata.zig");
const trip = @import("../trips/trip.zig");
const pins = @import("pins.zig");
const sprites_mod = @import("sprites.zig");
pub const Sprites = sprites_mod.Sprites;
const Sprite = sprites_mod.Sprite;
const Point = geo.Point;
const Rect = geo.Rect;
const Camera = geo.Camera;
const Map = mapdata.Map;

const Rgb = struct {
    r: f64,
    g: f64,
    b: f64,

    fn hex(comptime v: u24) Rgb {
        return .{
            .r = @as(f64, @floatFromInt((v >> 16) & 0xff)) / 255.0,
            .g = @as(f64, @floatFromInt((v >> 8) & 0xff)) / 255.0,
            .b = @as(f64, @floatFromInt(v & 0xff)) / 255.0,
        };
    }
};

/// The colours of the ground in the map that ships with the app, in a light
/// and a dark form that sit beside the world map's Explore look.
pub const Ground = struct {
    land: Rgb,
    park: Rgb,
    grass: Rgb,
    wood: Rgb,
    pitch: Rgb,
    plaza: Rgb,
    water: Rgb,
    building: Rgb,
    building_edge: Rgb,
    road: Rgb,
    road_casing: Rgb,
    arterial: Rgb,
    arterial_casing: Rgb,
    motorway: Rgb,
    motorway_casing: Rgb,
    path: Rgb,
    path_casing: Rgb,
    rail: Rgb,

    pub fn of(dark: bool) *const Ground {
        return if (dark) &night else &day;
    }

    const day: Ground = .{
        .land = .hex(0xF7F5F0),
        .park = .hex(0xC5E5B8),
        .grass = .hex(0xD6ECC9),
        .wood = .hex(0xB8DDAB),
        .pitch = .hex(0xBDE0AE),
        .plaza = .hex(0xEEEAE1),
        .water = .hex(0x9CCFF2),
        .building = .hex(0xE6E1D8),
        .building_edge = .hex(0xCFC8BA),
        .road = .hex(0xFFFFFF),
        .road_casing = .hex(0xD3CCBF),
        .arterial = .hex(0xFFE9A3),
        .arterial_casing = .hex(0xE3C25F),
        .motorway = .hex(0xFBCB6B),
        .motorway_casing = .hex(0xD79F3C),
        .path = .hex(0xFBFAF6),
        .path_casing = .hex(0xD5CDBD),
        .rail = .hex(0xBDB6A9),
    };

    const night: Ground = .{
        .land = .hex(0x2B303A),
        .park = .hex(0x274034),
        .grass = .hex(0x2A3B33),
        .wood = .hex(0x26392F),
        .pitch = .hex(0x2B4236),
        .plaza = .hex(0x30343D),
        .water = .hex(0x162233),
        .building = .hex(0x353A45),
        .building_edge = .hex(0x23272F),
        .road = .hex(0x4A5060),
        .road_casing = .hex(0x22262E),
        .arterial = .hex(0x6B6650),
        .arterial_casing = .hex(0x2A2A24),
        .motorway = .hex(0x8A734A),
        .motorway_casing = .hex(0x2E2A22),
        .path = .hex(0x3D424E),
        .path_casing = .hex(0x262A32),
        .rail = .hex(0x5A6070),
    };
};

const palette = struct {
    const road_text: Rgb = .hex(0x5F5A54);
    const arterial_text: Rgb = .hex(0x4A4336);
    const park_text: Rgb = .hex(0x2C6B33);
    const water_text: Rgb = .hex(0x1F5F96);
    const saved: Rgb = .hex(0xD6336C);
    const saved_text: Rgb = .hex(0xA81F50);
    const accent: Rgb = .hex(0x0A84FF);
    const route: Rgb = .hex(0x2F7BF5);
    const route_marker: Rgb = .hex(0x1D2B4F);
    const route_other: Rgb = .hex(0x7487A8);
    const trail: Rgb = .hex(0x0C9AA6);
    const compare: Rgb = .hex(0xAF52DE);
};

/// Badge colour and the darker shade used for that category's names on the map.
pub const CategoryStyle = struct { fill: Rgb, text: Rgb };

pub fn categoryStyle(category: mapdata.Category) CategoryStyle {
    return switch (category) {
        .coffee => .{ .fill = .hex(0xD9650B), .text = .hex(0x8F3F00) },
        .food => .{ .fill = .hex(0xE2492F), .text = .hex(0xA32A14) },
        .bars => .{ .fill = .hex(0x9B4FCB), .text = .hex(0x6B2A99) },
        .shops => .{ .fill = .hex(0xC48A00), .text = .hex(0x7A5600) },
        .hotels => .{ .fill = .hex(0x5565D8), .text = .hex(0x3340A8) },
        .culture => .{ .fill = .hex(0x0E9384), .text = .hex(0x076558) },
        .parks => .{ .fill = .hex(0x3E9A48), .text = .hex(0x2C6B33) },
        .transit => .{ .fill = .hex(0x2B7BDD), .text = .hex(0x1B539C) },
    };
}

/// A category's pin badge on its own, for legends: coloured disc and pictogram.
pub fn drawBadge(cr: *c.cairo_t, category: mapdata.Category, x: f64, y: f64, r: f64) void {
    c.cairo_arc(cr, x, y, r, 0, 2 * std.math.pi);
    color(cr, categoryStyle(category).fill, 1);
    c.cairo_fill(cr);
    drawGlyph(cr, category, x, y, r / 9.5);
}

fn hexOf(rgb: Rgb) [7:0]u8 {
    var out: [7:0]u8 = undefined;
    _ = std.mem.print(&out, "#{x:0>2}{x:0>2}{x:0>2}", .{
        @as(u8, @intFromFloat(@round(rgb.r * 255))), @as(u8, @intFromFloat(@round(rgb.g * 255))), @as(u8, @intFromFloat(@round(rgb.b * 255))),
    }) catch unreachable;
    out[7] = 0;
    return out;
}

/// The darker category shade as "#rrggbb", for text on white.
pub fn categoryTextHex(category: mapdata.Category) [7:0]u8 {
    return hexOf(categoryStyle(category).text);
}

/// The category colour as "#rrggbb"
pub fn categoryHex(category: mapdata.Category) [7:0]u8 {
    return hexOf(categoryStyle(category).fill);
}

fn color(cr: *c.cairo_t, rgb: Rgb, alpha: f64) void {
    c.cairo_set_source_rgba(cr, rgb.r, rgb.g, rgb.b, alpha);
}

pub const Fonts = struct {
    road: *c.PangoFontDescription,
    arterial: *c.PangoFontDescription,
    area: *c.PangoFontDescription,
    pin: *c.PangoFontDescription,
    pin_small: *c.PangoFontDescription,
    pin_strong: *c.PangoFontDescription,

    const family = "Adwaita Sans, Inter, Cantarell, Noto Sans, sans-serif";

    pub fn init() Fonts {
        return .{
            .road = make(family ++ " Medium", 10.5),
            .arterial = make(family ++ " Semi-Bold", 11.5),
            .area = make(family ++ " Medium Italic", 11.5),
            .pin = make(family ++ " Semi-Bold", 11),
            .pin_small = make(family ++ " Semi-Bold", 10),
            .pin_strong = make(family ++ " Bold", 12.5),
        };
    }

    pub fn deinit(fonts: *Fonts) void {
        inline for (@typeInfo(Fonts).@"struct".field_names) |field| c.pango_font_description_free(@field(fonts, field));
    }

    fn make(description: [*:0]const u8, px: f64) *c.PangoFontDescription {
        const font: *c.PangoFontDescription = c.pango_font_description_from_string(description).?;
        c.pango_font_description_set_absolute_size(font, px * c.PANGO_SCALE);
        return font;
    }
};

/// Screen rectangles already taken by pins and labels this frame.
const Taken = struct {
    rects: [4096]Rect = undefined,
    len: usize = 0,

    fn free(taken: *const Taken, rect: Rect) bool {
        for (taken.rects[0..taken.len]) |r| if (r.overlaps(rect)) return false;
        return true;
    }

    fn add(taken: *Taken, rect: Rect) void {
        if (taken.len == taken.rects.len) return;
        taken.rects[taken.len] = rect;
        taken.len += 1;
    }
};

const RoadStyle = struct {
    /// Width in pixels at one pixel per metre; grows slower than the zoom.
    width: f32,
    from_zoom: f32 = 0,
    fill: Rgb,
    casing: Rgb,
};

fn roadStyle(class: mapdata.RoadClass, pal: *const Ground) RoadStyle {
    const plain: RoadStyle = .{ .width = 0, .fill = pal.road, .casing = pal.road_casing };
    var style = plain;
    switch (class) {
        .motorway => style = .{ .width = 7.5, .fill = pal.motorway, .casing = pal.motorway_casing },
        .trunk => style = .{ .width = 5.5, .fill = pal.motorway, .casing = pal.motorway_casing },
        .primary => style = .{ .width = 7, .fill = pal.arterial, .casing = pal.arterial_casing },
        .secondary => style.width = 6.4,
        .tertiary => style.width = 5.5,
        .minor => style.width = 4.8,
        .service => {
            style.width = 2.6;
            style.from_zoom = 0.75;
        },
        .pedestrian => style = .{ .width = 3.4, .from_zoom = 0.5, .fill = pal.path, .casing = pal.path_casing },
        .footway, .cycleway, .steps => style = .{ .width = 1.3, .from_zoom = 1.4, .fill = pal.path, .casing = pal.path_casing },
        .tram, .rail => style = .{ .width = 1.1, .from_zoom = 0.45, .fill = pal.rail, .casing = pal.road_casing },
    }
    return style;
}

fn roadWidth(style: RoadStyle, zoom: f32) f32 {
    return style.width * std.math.pow(f32, zoom, 0.8);
}

const View = struct {
    cam: Camera,
    size: geo.Size,
    world: Rect,

    fn trace(view: View, cr: *c.cairo_t, points: []const Point) void {
        for (points, 0..) |p, i| {
            const s = view.cam.toScreen(view.size, p);
            if (i == 0) c.cairo_move_to(cr, s.x, s.y) else c.cairo_line_to(cr, s.x, s.y);
        }
    }
};

/// Paints one full map view.
/// The planned trip as the map draws it.
pub const TripOverlay = struct {
    /// The visits as they are now: the numbered markers follow these at once.
    seq: *const trip.Sequence,
    /// The directions on show, which may be the previous ones while new ones load.
    legs: *const trip.Legs,
    /// Route polylines in map metres; each leg names its slice.
    line: []const Point,
    /// The way not chosen, drawn underneath as a thin dashed line.
    other: ?Other = null,
    /// The simulated GPS trail so far, in map metres. The last point is where "you" are.
    trail: []const Point = &.{},
    /// A street chosen from the search list (an index into `Map.lines`), to highlight.
    street: ?u32 = null,

    /// The visit the inspector is on, to ring its marker.
    inspected: ?trip.VisitId = null,

    pub const Other = struct { legs: *const [trip.max_stops - 1]trip.Leg, line: []const Point };
};

/// The base map: land, parks, water, buildings and streets, with no names or pins.
/// It depends only on the camera and the colours, so workers can draw it into pictures.
pub fn drawBase(cr: *c.cairo_t, map: *const Map, cam: Camera, size: geo.Size, dark: bool) void {
    const view: View = .{ .cam = cam, .size = size, .world = cam.viewport(size).grow(30 / cam.zoom) };
    const pal = Ground.of(dark);
    color(cr, pal.land, 1);
    c.cairo_paint(cr);
    c.cairo_set_line_join(cr, c.CAIRO_LINE_JOIN_ROUND);
    c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
    drawAreas(cr, view, map, cam.zoom, false, pal);
    drawRoads(cr, view, map, cam.zoom, false, pal);
}

/// Draws one map view. With `base_done` the caller has already painted the base map.
pub fn drawMap(cr: *c.cairo_t, fonts: *const Fonts, scene: pins.View, overlay: ?TripOverlay, base_done: bool, stamps: Stamps) void {
    const map = scene.map;
    const view: View = .{ .cam = scene.cam, .size = scene.size, .world = scene.cam.viewport(scene.size).grow(30 / scene.cam.zoom) };

    if (!base_done) drawBase(cr, map, scene.cam, scene.size, stamps.dark);
    c.cairo_set_line_join(cr, c.CAIRO_LINE_JOIN_ROUND);
    c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
    if (overlay) |planned| {
        if (planned.street) |line| drawMarkedStreet(cr, view, map, line);
        drawTripRoute(cr, view, map, planned);
    }

    const layout: *c.PangoLayout = c.pango_cairo_create_layout(cr).?;
    defer c.g_object_unref(layout);
    var pen: Ink = .{ .layout = layout, .sprites = stamps.sprites, .scale = stamps.scale, .dark = stamps.dark };
    const ink = &pen;

    const pin_layout: pins.Layout = .compute(scene);
    var taken: Taken = .{};
    for (pin_layout.kind, 0..) |kind, i| {
        const p = pin_layout.at[i];
        switch (kind) {
            .hidden => {},
            .dot => taken.add(square(p, pins.dot_radius + 1)),
            .badge => taken.add(square(p, pins.badge_radius + 1)),
            .balloon => taken.add(square(.{ .x = p.x, .y = p.y - pins.balloon_lift }, pins.balloon_radius + 2)),
        }
    }
    // Room is handed out in order of importance: the selected and hovered places,
    // main street names, the other places, then side streets and parks.
    for (stamps.claimed) |held| taken.add(held);
    var pin_labels: [mapdata.max_places]?Rect = @splat(null);
    // Streets keep a share: side streets are named before the lesser-known places.
    placePinLabels(ink, fonts, scene, &pin_layout, &taken, &pin_labels, .strong);
    if (stamps.base_names) drawRoadLabels(cr, ink, fonts, view, map, &taken, true);
    placePinLabels(ink, fonts, scene, &pin_layout, &taken, &pin_labels, .well_known);
    if (stamps.base_names) drawRoadLabels(cr, ink, fonts, view, map, &taken, false);
    placePinLabels(ink, fonts, scene, &pin_layout, &taken, &pin_labels, .rest);
    if (stamps.base_names) drawAreaLabels(cr, ink, fonts, view, map, &taken);
    drawPins(cr, ink, fonts, scene, &pin_layout, &pin_labels);
    if (overlay) |planned| {
        drawTripMarkers(cr, ink, fonts, view, map, planned);
        drawTrail(cr, view, planned.trail);
    }
}

/// Every piece of the chosen street, glowing, so it is plain which line was asked for.
fn drawMarkedStreet(cr: *c.cairo_t, view: View, map: *const Map, index: u32) void {
    if (index >= map.lines.len) return;
    const name = map.lines[index].name;
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_new_path(cr);
    var any = false;
    for (map.lines) |line| {
        if (!std.mem.eql(u8, line.name, name) or !line.bounds.overlaps(view.world)) continue;
        view.trace(cr, line.points);
        any = true;
    }
    if (!any) return;
    c.cairo_set_dash(cr, null, 0, 0);
    c.cairo_set_line_width(cr, roadWidth(roadStyle(map.lines[index].class, Ground.of(false)), view.cam.zoom) + 9);
    color(cr, palette.accent, 0.3);
    c.cairo_stroke_preserve(cr);
    c.cairo_set_line_width(cr, 2.5);
    color(cr, palette.accent, 0.85);
    c.cairo_stroke(cr);
}

/// The simulated GPS trail: where "you" have been, and a blue dot where you are.
fn drawTrail(cr: *c.cairo_t, view: View, trail: []const Point) void {
    if (trail.len == 0) return;
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_new_path(cr);
    for (trail, 0..) |world, n| {
        const p = view.cam.toScreen(view.size, world);
        if (n == 0) c.cairo_move_to(cr, p.x, p.y) else c.cairo_line_to(cr, p.x, p.y);
    }
    c.cairo_set_dash(cr, null, 0, 0);
    c.cairo_set_line_width(cr, 3);
    color(cr, palette.trail, 0.9);
    c.cairo_stroke(cr);
    const head = view.cam.toScreen(view.size, trail[trail.len - 1]);
    c.cairo_arc(cr, head.x, head.y, 15, 0, 2 * std.math.pi);
    color(cr, palette.trail, 0.18);
    c.cairo_fill(cr);
    c.cairo_arc(cr, head.x, head.y, 8, 0, 2 * std.math.pi);
    c.cairo_set_source_rgba(cr, 1, 1, 1, 1);
    c.cairo_fill(cr);
    c.cairo_arc(cr, head.x, head.y, 5.5, 0, 2 * std.math.pi);
    color(cr, palette.trail, 1);
    c.cairo_fill(cr);
}

/// The directions between visits: a blue line along the streets, dotted when on
/// foot. A leg with no directions is a thin grey dashed straight line, so it is
/// never mistaken for a route.
fn drawTripRoute(cr: *c.cairo_t, view: View, map: *const Map, planned: TripOverlay) void {
    const legs = planned.legs;
    if (legs.seq.len < 2) return;
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    // Previous directions, kept while new ones are worked out, are drawn washed out.
    const strength: f64 = if (legs.stale) 0.4 else 1;
    if (planned.other) |other| {
        for (other.legs[0 .. legs.seq.len - 1]) |leg| {
            if (leg.state != .routed or leg.count < 2 or leg.first + leg.count > other.line.len) continue;
            c.cairo_new_path(cr);
            for (other.line[leg.first..][0..leg.count], 0..) |world, n| {
                const p = view.cam.toScreen(view.size, world);
                if (n == 0) c.cairo_move_to(cr, p.x, p.y) else c.cairo_line_to(cr, p.x, p.y);
            }
            c.cairo_set_dash(cr, null, 0, 0);
            c.cairo_set_line_width(cr, 6.5);
            c.cairo_set_source_rgba(cr, 1, 1, 1, 0.9 * strength);
            c.cairo_stroke_preserve(cr);
            const dashes = [_]f64{ 9, 7 };
            c.cairo_set_dash(cr, &dashes, dashes.len, 0);
            c.cairo_set_line_width(cr, 3.5);
            color(cr, palette.route_other, strength);
            c.cairo_stroke(cr);
        }
    }
    for (legs.leg[0 .. legs.seq.len - 1], 0..) |leg, i| {
        c.cairo_new_path(cr);
        if (leg.state == .routed) {
            if (leg.count < 2 or leg.first + leg.count > planned.line.len) continue;
            for (planned.line[leg.first..][0..leg.count], 0..) |world, n| {
                const p = view.cam.toScreen(view.size, world);
                if (n == 0) c.cairo_move_to(cr, p.x, p.y) else c.cairo_line_to(cr, p.x, p.y);
            }
            c.cairo_set_dash(cr, null, 0, 0);
            c.cairo_set_line_width(cr, 8);
            c.cairo_set_source_rgba(cr, 1, 1, 1, 0.9 * strength);
            c.cairo_stroke_preserve(cr);
            if (legs.mode == .walking) {
                // A pale band of the route's own colour under the dots: the way on
                // foot is one unbroken line to the eye, stronger than any line it crosses.
                c.cairo_set_line_width(cr, 6.5);
                color(cr, palette.route, 0.38 * strength);
                c.cairo_stroke_preserve(cr);
                const dots = [_]f64{ 0.1, 8.5 };
                c.cairo_set_dash(cr, &dots, dots.len, 0);
                c.cairo_set_line_width(cr, 5);
            } else c.cairo_set_line_width(cr, 4.5);
            color(cr, palette.route, strength);
            c.cairo_stroke(cr);
        } else {
            const a = view.cam.toScreen(view.size, visitAt(map, &legs.seq, i) orelse continue);
            const b = view.cam.toScreen(view.size, visitAt(map, &legs.seq, i + 1) orelse continue);
            c.cairo_move_to(cr, a.x, a.y);
            c.cairo_line_to(cr, b.x, b.y);
            const dashes = [_]f64{ 5, 6 };
            c.cairo_set_dash(cr, &dashes, dashes.len, 0);
            c.cairo_set_line_width(cr, 2);
            c.cairo_set_source_rgba(cr, 0.35, 0.35, 0.38, 0.8);
            c.cairo_stroke(cr);
        }
    }
}

/// Where a visit stands on this map: at its place's door, or where its point was put.
fn visitAt(map: *const Map, seq: *const trip.Sequence, i: usize) ?Point {
    if (seq.place[i]) |place| return map.places[place].at;
    const at = seq.at[i] orelse return null;
    return map.fromLatLon(.{ .lat = at.lat, .lon = at.lon });
}

/// A numbered disc beside each visit's place. Two visits to one place sit side by side.
fn drawTripMarkers(cr: *c.cairo_t, ink: *Ink, fonts: *const Fonts, view: View, map: *const Map, planned: TripOverlay) void {
    const seq = planned.seq;
    for (seq.place[0..seq.len], 0..) |maybe, i| {
        var earlier: f64 = 0;
        if (maybe) |place| for (seq.place[0..i]) |before| {
            if (before == place) earlier += 1;
        };
        const at = view.cam.toScreen(view.size, visitAt(map, seq, i) orelse continue);
        // A place has its own pin, so its number sits beside it. A plain point has none: the number is its mark.
        const x = if (maybe != null) at.x + 11 + earlier * 19 else at.x;
        const y = if (maybe != null) at.y - 12 else at.y;
        if (x < -20 or y < -20 or x > view.size.w + 20 or y > view.size.h + 20) continue;
        const r: f64 = 9;
        const inspected = planned.inspected != null and planned.inspected.? == seq.id[i];
        c.cairo_new_path(cr);
        c.cairo_arc(cr, x, y + 1, r + 1.5, 0, 2 * std.math.pi);
        c.cairo_set_source_rgba(cr, 0, 0, 0, 0.18);
        c.cairo_fill(cr);
        c.cairo_arc(cr, x, y, r + 1.5, 0, 2 * std.math.pi);
        c.cairo_set_source_rgba(cr, 1, 1, 1, 1);
        c.cairo_fill(cr);
        c.cairo_arc(cr, x, y, r, 0, 2 * std.math.pi);
        // Green where the trip starts and red where it ends, so the two read at a glance.
        if (inspected) color(cr, palette.accent, 1) else if (seq.len >= 2 and i == 0)
            c.cairo_set_source_rgba(cr, 0.13, 0.63, 0.29, 1)
        else if (seq.len >= 2 and i + 1 == seq.len)
            c.cairo_set_source_rgba(cr, 0.85, 0.23, 0.19, 1)
        else
            color(cr, palette.route_marker, 1);
        c.cairo_fill(cr);
        var buf: [8]u8 = undefined;
        const text = measure(ink, fonts.pin_small, std.mem.print(&buf, "{d}", .{i + 1}) catch "");
        c.cairo_move_to(cr, x - text.w / 2, y - text.h / 2);
        c.cairo_set_source_rgba(cr, 1, 1, 1, 1);
        ink.load();
        c.pango_cairo_show_layout(cr, ink.layout);
        c.cairo_new_path(cr);
    }
}

fn square(p: Point, r: f32) Rect {
    return .{ .x0 = p.x - r, .y0 = p.y - r, .x1 = p.x + r, .y1 = p.y + r };
}

fn drawAreas(cr: *c.cairo_t, view: View, map: *const Map, zoom: f32, overview: bool, pal: *const Ground) void {
    c.cairo_set_fill_rule(cr, c.CAIRO_FILL_RULE_EVEN_ODD);
    const order = [_]mapdata.AreaClass{ .plaza, .grass, .park, .wood, .pitch, .water, .building };
    for (order) |class| {
        if (class == .building and (overview or zoom < 0.55)) continue;
        if (overview and (class == .plaza or class == .pitch)) continue;
        var any = false;
        for (map.areas) |area| {
            if (area.class != class or !area.bounds.overlaps(view.world)) continue;
            if (area.bounds.width() * zoom < 1.5 and area.bounds.height() * zoom < 1.5) continue;
            for (area.rings) |ring| {
                view.trace(cr, ring);
                c.cairo_close_path(cr);
            }
            any = true;
        }
        if (!any) continue;
        if (class == .building and !overview and zoom >= 1.2) {
            // A uniform soft drop under every roof gives depth. The data has no
            // heights, so every building gets the same one.
            const h: f64 = std.math.clamp(1.1 * zoom, 1.4, 4);
            const path = c.cairo_copy_path(cr);
            defer c.cairo_path_destroy(path);
            c.cairo_new_path(cr);
            c.cairo_save(cr);
            c.cairo_translate(cr, 0.6 * h, h);
            c.cairo_append_path(cr, path);
            c.cairo_restore(cr);
            color(cr, pal.building_edge, 1);
            c.cairo_fill(cr);
            c.cairo_append_path(cr, path);
        }
        color(cr, switch (class) {
            .park => pal.park,
            .grass => pal.grass,
            .wood => pal.wood,
            .water => pal.water,
            .building => pal.building,
            .pitch => pal.pitch,
            .plaza => pal.plaza,
        }, 1);
        if (class == .building and zoom >= 1.0) {
            c.cairo_fill_preserve(cr);
            color(cr, pal.building_edge, 1);
            c.cairo_set_line_width(cr, 0.8);
            c.cairo_stroke(cr);
        } else c.cairo_fill(cr);
    }
}

fn drawRoads(cr: *c.cairo_t, view: View, map: *const Map, zoom: f32, overview: bool, pal: *const Ground) void {
    // Smallest roads first so bigger ones cover their junctions; all casings before any fill.
    const order = [_]mapdata.RoadClass{ .footway, .steps, .cycleway, .service, .pedestrian, .minor, .tertiary, .secondary, .primary, .trunk, .motorway, .tram, .rail };
    for ([_]bool{ true, false }) |casing_pass| {
        for (order) |class| {
            const style = roadStyle(class, pal);
            if (zoom < style.from_zoom and !overview) continue;
            if (overview and @backingInt(class) > @backingInt(mapdata.RoadClass.tertiary)) continue;
            const is_rail = class == .tram or class == .rail;
            const width = if (overview) @max(0.7, style.width * 0.16) else roadWidth(style, zoom);
            if (casing_pass and (is_rail or overview or width < 2.2)) continue;
            var any = false;
            for (map.lines) |line| {
                if (line.class != class or line.tunnel or !line.bounds.overlaps(view.world)) continue;
                view.trace(cr, line.points);
                any = true;
            }
            if (!any) continue;
            if (casing_pass) {
                color(cr, style.casing, 1);
                c.cairo_set_line_width(cr, width + 2);
            } else {
                const thin = !overview and !is_rail and width < 2.2;
                color(cr, if (thin and class != .motorway and class != .primary and class != .trunk) pal.road_casing else style.fill, 1);
                c.cairo_set_line_width(cr, if (is_rail) @max(1, style.width * @sqrt(zoom)) else width);
            }
            c.cairo_stroke(cr);
        }
    }
}

fn lengthOf(points: []const Point) f32 {
    var total: f32 = 0;
    for (points[1..], points[0 .. points.len - 1]) |b, a| total += std.math.hypot(b.x - a.x, b.y - a.y);
    return total;
}

fn along(points: []const Point, distance: f32) Point {
    var left = distance;
    for (points[1..], points[0 .. points.len - 1]) |b, a| {
        const seg = std.math.hypot(b.x - a.x, b.y - a.y);
        if (left <= seg and seg > 0) {
            const t = left / seg;
            return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
        }
        left -= seg;
    }
    return points[points.len - 1];
}

/// Text with a white rim so it reads over streets and buildings. The rim is the
/// same text stamped in a ring around the spot: glyph stamps come from a cache,
/// where outlining every letter as a path cost most of a frame.
/// Ready-drawn label and pin pictures to stamp from, and how sharp the display
/// is. With no `sprites` everything is drawn directly, as the tests and the
/// comparison switch do.
pub const Stamps = struct {
    sprites: ?*Sprites = null,
    scale: f64 = 1,
    /// Street and park names from the bundled map. Off when the world's map,
    /// which brings its own names, is the ground on show.
    base_names: bool = true,
    /// The ground underneath is dark: names are drawn light, with a dark outline.
    dark: bool = false,
    /// Room already taken by names drawn under this (the world's): pin names keep off it.
    claimed: []const Rect = &.{},
};

/// The text being measured and drawn. `measure` names it; the Pango layout is
/// only loaded with it when something actually has to be drawn from scratch.
const Ink = struct {
    layout: *c.PangoLayout,
    sprites: ?*Sprites,
    scale: f64,
    dark: bool = false,
    font: *const c.PangoFontDescription = undefined,
    text: []const u8 = "",
    hash: u64 = 0,
    loaded: bool = false,

    fn load(ink: *Ink) void {
        if (ink.loaded) return;
        c.pango_layout_set_font_description(ink.layout, ink.font);
        c.pango_layout_set_text(ink.layout, ink.text.ptr, @intCast(ink.text.len));
        ink.loaded = true;
    }
};

/// Text in `rgb` with a white outline, its corner at x, y. Stamped from a picture
/// when there is a set of them, drawn directly otherwise.
fn haloText(cr: *c.cairo_t, ink: *Ink, x: f64, y: f64, rgb: Rgb, halo: f64) void {
    if (ink.sprites) |sprites| {
        if (textSprite(cr, ink, sprites, rgb, halo)) |sprite| return stamp(cr, sprite, ink.scale, x, y);
    }
    ink.load();
    haloDirect(cr, ink.layout, x, y, rgb, halo, ink.dark);
}

/// On dark ground the outline is dark and the text is the same hue, lifted towards white.
fn haloDirect(cr: *c.cairo_t, layout: *c.PangoLayout, x: f64, y: f64, rgb: Rgb, halo: f64, dark: bool) void {
    const r = halo * 0.45;
    const d = r * 0.7071;
    const ring = [_][2]f64{ .{ r, 0 }, .{ -r, 0 }, .{ 0, r }, .{ 0, -r }, .{ d, d }, .{ -d, d }, .{ d, -d }, .{ -d, -d } };
    if (dark) c.cairo_set_source_rgba(cr, 0.07, 0.08, 0.11, 0.9) else c.cairo_set_source_rgba(cr, 1, 1, 1, 0.9);
    for (ring) |offset| {
        c.cairo_move_to(cr, x + offset[0], y + offset[1]);
        c.pango_cairo_show_layout(cr, layout);
    }
    c.cairo_move_to(cr, x, y);
    if (dark) c.cairo_set_source_rgba(cr, rgb.r + (1 - rgb.r) * 0.62, rgb.g + (1 - rgb.g) * 0.62, rgb.b + (1 - rgb.b) * 0.62, 1) else color(cr, rgb, 1);
    c.pango_cairo_show_layout(cr, layout);
    // Leave no current point behind, or the next arc would draw a line from here.
    c.cairo_new_path(cr);
}

/// Puts a picture down with its anchor at x, y in the current drawing space,
/// snapped to whole device pixels so it is copied, not resampled.
fn stamp(cr: *c.cairo_t, sprite: Sprite, scale: f64, x: f64, y: f64) void {
    var ax = x;
    var ay = y;
    c.cairo_user_to_device(cr, &ax, &ay);
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_identity_matrix(cr);
    c.cairo_scale(cr, 1 / scale, 1 / scale);
    c.cairo_set_source_surface(cr, sprite.surface, @round(ax * scale) + @as(f64, @floatFromInt(sprite.dx)), @round(ay * scale) + @as(f64, @floatFromInt(sprite.dy)));
    c.cairo_pattern_set_filter(c.cairo_get_source(cr), c.CAIRO_FILTER_NEAREST);
    c.cairo_paint(cr);
}

fn packRgb(rgb: Rgb) u32 {
    return @as(u32, @intFromFloat(@round(rgb.r * 255))) << 16 | @as(u32, @intFromFloat(@round(rgb.g * 255))) << 8 | @as(u32, @intFromFloat(@round(rgb.b * 255)));
}

fn scaleCode(scale: f64) u32 {
    return @intFromFloat(@round(scale * 120));
}

/// A blank picture to draw into at device sharpness, or null when there is no memory.
fn blankSprite(w: f64, h: f64) ?struct { *c.cairo_surface_t, *c.cairo_t } {
    if (w < 1 or h < 1 or w > 4096 or h > 1024) return null;
    const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, @intFromFloat(w), @intFromFloat(h)) orelse return null;
    if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) {
        c.cairo_surface_destroy(surface);
        return null;
    }
    const into = c.cairo_create(surface) orelse {
        c.cairo_surface_destroy(surface);
        return null;
    };
    c.cairo_set_line_join(into, c.CAIRO_LINE_JOIN_ROUND);
    c.cairo_set_line_cap(into, c.CAIRO_LINE_CAP_ROUND);
    return .{ surface, into };
}

/// The picture of the current text at the current rotation, drawn now if it is new.
fn textSprite(cr: *c.cairo_t, ink: *Ink, sprites: *Sprites, rgb: Rgb, halo: f64) ?Sprite {
    var m: c.cairo_matrix_t = undefined;
    c.cairo_get_matrix(cr, &m);
    const turn: i32 = @intFromFloat(@round(std.math.atan2(m.yx, m.xx) * 512));
    const key: sprites_mod.Key = .{
        .hash = ink.hash,
        .len = @intCast(ink.text.len),
        .font = @intFromPtr(ink.font),
        // The top bit tells a dark-ground picture from a light one of the same colour.
        .rgb = packRgb(rgb) | (@as(u32, @intFromBool(ink.dark)) << 31),
        .halo = @intFromFloat(@round(halo * 10)),
        .turn = turn,
        .scale = scaleCode(ink.scale),
    };
    if (sprites.get(key)) |sprite| return sprite;
    const size = measure(ink, ink.font, ink.text);
    const angle = @as(f64, @floatFromInt(turn)) / 512;
    const pad = halo + 2;
    var x0: f64 = std.math.floatMax(f64);
    var y0: f64 = std.math.floatMax(f64);
    var x1: f64 = -std.math.floatMax(f64);
    var y1: f64 = -std.math.floatMax(f64);
    for ([_][2]f64{ .{ -pad, -pad }, .{ size.w + pad, -pad }, .{ -pad, size.h + pad }, .{ size.w + pad, size.h + pad } }) |corner| {
        const rx = (corner[0] * @cos(angle) - corner[1] * @sin(angle)) * ink.scale;
        const ry = (corner[0] * @sin(angle) + corner[1] * @cos(angle)) * ink.scale;
        x0 = @min(x0, @floor(rx));
        y0 = @min(y0, @floor(ry));
        x1 = @max(x1, @ceil(rx));
        y1 = @max(y1, @ceil(ry));
    }
    const surface, const into = blankSprite(x1 - x0, y1 - y0) orelse return null;
    defer c.cairo_destroy(into);
    // The same font rendering as the window's own surface, so a stamp matches direct text.
    const options = c.cairo_font_options_create();
    defer c.cairo_font_options_destroy(options);
    c.cairo_surface_get_font_options(c.cairo_get_target(cr), options);
    c.cairo_set_font_options(into, options);
    c.cairo_translate(into, -x0, -y0);
    c.cairo_scale(into, ink.scale, ink.scale);
    c.cairo_rotate(into, angle);
    ink.load();
    c.pango_cairo_update_layout(into, ink.layout);
    haloDirect(into, ink.layout, 0, 0, rgb, halo, ink.dark);
    c.pango_cairo_update_layout(cr, ink.layout);
    return sprites.put(key, .{ .surface = surface, .dx = @intFromFloat(x0), .dy = @intFromFloat(y0) });
}

/// Names the text to draw next and says how big it is. Sizes are remembered, so a
/// name already seen costs no text layout at all.
fn measure(ink: *Ink, font: *const c.PangoFontDescription, text: []const u8) geo.Size {
    // By content, not by address: callers format different names into one buffer.
    const hash = std.hash.Wyhash.hash(1, text);
    if (ink.font != font or ink.hash != hash or ink.text.len != text.len) ink.loaded = false;
    ink.font = font;
    ink.text = text;
    ink.hash = hash;
    const key: Sprites.SizeKey = .{ .hash = ink.hash, .len = @intCast(text.len), .font = @intFromPtr(font) };
    if (ink.sprites) |sprites| if (sprites.size(key)) |known| return known;
    ink.load();
    var w: c_int = 0;
    var h: c_int = 0;
    c.pango_layout_get_pixel_size(ink.layout, &w, &h);
    const size: geo.Size = .{ .w = @floatFromInt(w), .h = @floatFromInt(h) };
    if (ink.sprites) |sprites| sprites.putSize(key, size);
    return size;
}

/// The ground the bundled map covers, in window pixels.
fn coverage(view: View, map: *const Map) Rect {
    const a = view.cam.toScreen(view.size, .{ .x = map.bounds.x0, .y = map.bounds.y0 });
    const b = view.cam.toScreen(view.size, .{ .x = map.bounds.x1, .y = map.bounds.y1 });
    return .{ .x0 = a.x, .y0 = a.y, .x1 = b.x, .y1 = b.y };
}

fn drawRoadLabels(cr: *c.cairo_t, ink: *Ink, fonts: *const Fonts, view: View, map: *const Map, taken: *Taken, arterial_pass: bool) void {
    const zoom = view.cam.zoom;
    if (zoom < 0.42) return;
    const edge = coverage(view, map);
    // Labels repeat at a spacing fixed in metres per zoom band, so they hold still while panning.
    const spacing = std.math.pow(f32, 2, @ceil(@log2(420 / zoom)));
    const screen: Rect = .{ .x0 = 0, .y0 = 0, .x1 = view.size.w, .y1 = view.size.h };
    const Placed = struct { name: [*]const u8, at: Point };
    var placed: [96]Placed = undefined;
    var n_placed: usize = 0;

    for (map.lines) |line| {
        if (line.name.len == 0 or line.tunnel or !line.bounds.overlaps(view.world)) continue;
        const arterial = switch (line.class) {
            .motorway, .trunk => continue,
            .primary, .secondary => true,
            .tertiary, .minor => false,
            .pedestrian, .service => if (zoom < 2.2) continue else false,
            else => continue,
        };
        if (arterial != arterial_pass) continue;
        if (!arterial and zoom < 0.8) continue;
        const total = lengthOf(line.points);
        const text = measure(ink, if (arterial) fonts.arterial else fonts.road, line.name);
        const half = (text.w / 2 + 6) / zoom;
        if (total < half * 2) continue;

        var s: f32 = if (total < spacing) total / 2 else spacing / 2;
        while (s < total) : (s += spacing) {
            const at = std.math.clamp(s, half, total - half);
            const mid = view.cam.toScreen(view.size, along(line.points, at));
            if (!screen.grow(-8).contains(mid)) continue;
            const a = view.cam.toScreen(view.size, along(line.points, at - half));
            const b = view.cam.toScreen(view.size, along(line.points, at + half));
            // Names stay inside the ground this map covers.
            if (!edge.contains(a) or !edge.contains(b)) continue;
            // Only sit on stretches straight enough that flat text follows the street.
            if (@abs((mid.x - a.x) * (b.y - a.y) - (mid.y - a.y) * (b.x - a.x)) / @max(1, std.math.hypot(b.x - a.x, b.y - a.y)) > 2.5) continue;
            const repeat = for (placed[0..n_placed]) |p| {
                if (p.name == line.name.ptr and std.math.hypot(p.at.x - mid.x, p.at.y - mid.y) < 260) break true;
            } else false;
            if (repeat) continue;

            var angle = std.math.atan2(b.y - a.y, b.x - a.x);
            if (angle > std.math.pi / 2.0 + 0.01) angle -= std.math.pi else if (angle < -std.math.pi / 2.0 + 0.01) angle += std.math.pi;
            // Cover the slanted text with a row of small squares for overlap tests.
            const steps: usize = @intFromFloat(@max(2, @ceil(text.w / text.h)));
            var boxes: [48]Rect = undefined;
            const count = @min(steps + 1, boxes.len);
            var clear = true;
            for (boxes[0..count], 0..) |*box, i| {
                const t = (@as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(count - 1)) - 0.5) * text.w;
                box.* = square(.{ .x = mid.x + @cos(angle) * t, .y = mid.y + @sin(angle) * t }, text.h / 2 + 2);
                if (!taken.free(box.*)) clear = false;
            }
            if (!clear) continue;
            for (boxes[0..count]) |box| taken.add(box);
            if (n_placed < placed.len) {
                placed[n_placed] = .{ .name = line.name.ptr, .at = mid };
                n_placed += 1;
            }

            c.cairo_save(cr);
            c.cairo_translate(cr, mid.x, mid.y);
            c.cairo_rotate(cr, angle);
            haloText(cr, ink, -text.w / 2, -text.h / 2, if (arterial) palette.arterial_text else palette.road_text, 3.2);
            c.cairo_restore(cr);
        }
    }
}

fn drawAreaLabels(cr: *c.cairo_t, ink: *Ink, fonts: *const Fonts, view: View, map: *const Map, taken: *Taken) void {
    const zoom = view.cam.zoom;
    const edge = coverage(view, map);
    for (map.areas) |area| {
        if (area.name.len == 0 or !area.bounds.overlaps(view.world)) continue;
        const rgb = switch (area.class) {
            .park, .grass, .wood, .pitch => palette.park_text,
            .water => palette.water_text,
            else => continue,
        };
        if (area.bounds.width() * zoom < 46 or area.bounds.height() * zoom < 22) continue;
        const text = measure(ink, fonts.area, area.name);
        // Keep the name inside the part of the shape that is on screen.
        const visible: Rect = .{
            .x0 = @max(area.bounds.x0, view.world.x0),
            .y0 = @max(area.bounds.y0, view.world.y0),
            .x1 = @min(area.bounds.x1, view.world.x1),
            .y1 = @min(area.bounds.y1, view.world.y1),
        };
        const world_at = if (area.class == .water) visible.center() else area.bounds.center();
        const at = view.cam.toScreen(view.size, world_at);
        const box: Rect = .{ .x0 = at.x - text.w / 2 - 4, .y0 = at.y - text.h / 2 - 2, .x1 = at.x + text.w / 2 + 4, .y1 = at.y + text.h / 2 + 2 };
        if (box.x0 < 4 or box.y0 < 4 or box.x1 > view.size.w - 4 or box.y1 > view.size.h - 4) continue;
        if (box.x0 < edge.x0 or box.y0 < edge.y0 or box.x1 > edge.x1 or box.y1 > edge.y1) continue;
        if (!taken.free(box)) continue;
        taken.add(box);
        haloText(cr, ink, at.x - text.w / 2, at.y - text.h / 2, rgb, 3);
    }
}

/// What a pin's label says. The branch ("Downtown") is only spelled out for the
/// selected and hovered place, where there is always room made for it.
fn pinLabel(buf: *[200]u8, place: mapdata.Place, strong: bool) []const u8 {
    if (!strong or place.branch.len == 0) return place.name;
    return std.mem.print(buf, "{s} — {s}", .{ place.name, place.branch }) catch place.name;
}

fn isStrong(scene: pins.View, kind: pins.Kind, i: usize) bool {
    return kind == .balloon or (scene.hovered != null and scene.hovered.? == i);
}

const LabelPass = enum { strong, well_known, rest };

fn placePinLabels(ink: *Ink, fonts: *const Fonts, scene: pins.View, pin_layout: *const pins.Layout, taken: *Taken, out: *[mapdata.max_places]?Rect, pass: LabelPass) void {
    const strong_pass = pass == .strong;
    const screen: Rect = .{ .x0 = 2, .y0 = 2, .x1 = scene.size.w - 2, .y1 = scene.size.h - 2 };
    // Better-known places ask for label room first, so zooming in adds names
    // instead of swapping them.
    for (0..4) |rank| for (scene.map.places, 0..) |place, i| {
        if (@min(place.rank, 3) != rank) continue;
        if (!strong_pass and (rank <= 1) != (pass == .well_known)) continue;
        const kind = pin_layout.kind[i];
        // The selected and hovered places always get their name; the rest take what room is left.
        const strong = isStrong(scene, kind, i);
        if (strong != strong_pass or kind == .hidden or kind == .dot) continue;
        var buf: [200]u8 = undefined;
        const text = measure(ink, pinFont(fonts, scene, kind), pinLabel(&buf, place, strong));
        const p = pin_layout.at[i];
        const candidates: [3]Point = if (kind == .balloon)
            .{ .{ .x = p.x - text.w / 2, .y = p.y + 5 }, .{ .x = p.x + pins.balloon_radius + 5, .y = p.y - pins.balloon_lift - text.h / 2 }, .{ .x = p.x - pins.balloon_radius - 5 - text.w, .y = p.y - pins.balloon_lift - text.h / 2 } }
        else
            .{ .{ .x = p.x + pins.badge_radius + 5, .y = p.y - text.h / 2 }, .{ .x = p.x - pins.badge_radius - 5 - text.w, .y = p.y - text.h / 2 }, .{ .x = p.x - text.w / 2, .y = p.y + pins.badge_radius + 4 } };
        // Prefer a spot that is fully on screen; a strong label settles for any spot.
        placed: for ([_]bool{ true, false }) |must_fit| {
            if (!must_fit and !strong) break;
            for (candidates) |corner| {
                const box: Rect = .{ .x0 = corner.x - 3, .y0 = corner.y - 1, .x1 = corner.x + text.w + 3, .y1 = corner.y + text.h + 1 };
                if (must_fit and (box.x0 < screen.x0 or box.y0 < screen.y0 or box.x1 > screen.x1 or box.y1 > screen.y1)) continue;
                if (must_fit and !taken.free(box)) continue;
                taken.add(box);
                out[i] = box;
                break :placed;
            }
        }
    };
}

/// Place names shrink a little when the map is zoomed out and crowded.
fn pinFont(fonts: *const Fonts, scene: pins.View, kind: pins.Kind) *const c.PangoFontDescription {
    if (kind == .balloon) return fonts.pin_strong;
    return if (scene.cam.zoom < 1.0) fonts.pin_small else fonts.pin;
}

fn drawPins(cr: *c.cairo_t, ink: *Ink, fonts: *const Fonts, scene: pins.View, pin_layout: *const pins.Layout, labels: *const [mapdata.max_places]?Rect) void {
    // Dots, then badges, then the hovered badge, then the selected balloon on top.
    const hovered: usize = scene.hovered orelse std.math.maxInt(usize);
    for ([_]pins.Kind{ .dot, .badge, .balloon }) |pass| {
        for (0..scene.map.places.len) |i| {
            if (pin_layout.kind[i] != pass or i == hovered) continue;
            drawPin(cr, ink, fonts, scene, pin_layout, labels, i);
        }
        if (pass == .badge) if (scene.hovered) |h| if (pin_layout.kind[h] == .badge) drawPin(cr, ink, fonts, scene, pin_layout, labels, h);
    }
    if (scene.hovered) |h| if (pin_layout.kind[h] == .balloon) drawPin(cr, ink, fonts, scene, pin_layout, labels, h);
}

/// A pin's shape with its point at `p`: a dot, a round badge or the selected balloon.
fn pinShape(cr: *c.cairo_t, kind: pins.Kind, category: mapdata.Category, saved: bool, hovered: bool, p: Point) void {
    const style: CategoryStyle = if (saved) .{ .fill = palette.saved, .text = palette.saved_text } else categoryStyle(category);
    const tau = 2 * std.math.pi;
    switch (kind) {
        .hidden => return,
        .dot => {
            c.cairo_arc(cr, p.x, p.y, pins.dot_radius, 0, tau);
            color(cr, style.fill, 1);
            c.cairo_fill_preserve(cr);
            c.cairo_set_source_rgba(cr, 1, 1, 1, 1);
            c.cairo_set_line_width(cr, 1.4);
            c.cairo_stroke(cr);
        },
        .badge => {
            const r: f64 = if (hovered) pins.badge_radius + 2 else pins.badge_radius;
            c.cairo_arc(cr, p.x, p.y + 1.5, r + 1, 0, tau);
            c.cairo_set_source_rgba(cr, 0, 0, 0, 0.16);
            c.cairo_fill(cr);
            c.cairo_arc(cr, p.x, p.y, r, 0, tau);
            color(cr, style.fill, 1);
            c.cairo_fill_preserve(cr);
            c.cairo_set_source_rgba(cr, 1, 1, 1, 1);
            c.cairo_set_line_width(cr, 1.8);
            c.cairo_stroke(cr);
            if (saved) drawStar(cr, p.x, p.y, 1) else drawGlyph(cr, category, p.x, p.y, 1);
        },
        .balloon => {
            const cy = p.y - pins.balloon_lift;
            const r: f64 = pins.balloon_radius;
            // Ground shadow under the tip, then a teardrop: a circle with a tail to the place.
            c.cairo_save(cr);
            c.cairo_translate(cr, p.x, p.y);
            c.cairo_scale(cr, 1, 0.45);
            c.cairo_arc(cr, 0, 0, 6, 0, tau);
            c.cairo_restore(cr);
            c.cairo_set_source_rgba(cr, 0, 0, 0, 0.22);
            c.cairo_fill(cr);
            const spread = 0.62;
            c.cairo_new_path(cr);
            c.cairo_arc(cr, p.x, cy, r, std.math.pi / 2.0 + spread, std.math.pi / 2.0 - spread + tau);
            c.cairo_line_to(cr, p.x, p.y - 1);
            c.cairo_close_path(cr);
            color(cr, style.fill, 1);
            c.cairo_fill_preserve(cr);
            color(cr, style.text, 1);
            c.cairo_set_line_width(cr, 1.2);
            c.cairo_stroke(cr);
            c.cairo_arc(cr, p.x, cy, r - 3.2, 0, tau);
            c.cairo_set_source_rgba(cr, 1, 1, 1, 0.22);
            c.cairo_fill(cr);
            if (saved) drawStar(cr, p.x, cy, 1.45) else drawGlyph(cr, category, p.x, cy, 1.45);
        },
    }
}

/// The picture of one pin shape. There are only a few dozen: kind, category, saved, hovered.
fn pinSprite(sprites: *Sprites, scale: f64, kind: pins.Kind, category: mapdata.Category, saved: bool, hovered: bool) ?Sprite {
    const code = @as(u64, @backingInt(kind)) | @as(u64, @backingInt(category)) << 4 | @as(u64, @intFromBool(saved)) << 12 | @as(u64, @intFromBool(hovered)) << 13;
    const key: sprites_mod.Key = .{ .hash = code, .len = 0, .font = 0, .rgb = 0, .halo = 0, .turn = 0, .scale = scaleCode(scale) };
    if (sprites.get(key)) |sprite| return sprite;
    // Room for the widest shape (a hovered badge with its shadow) and the tallest (the balloon).
    const half: f64 = @ceil(20 * scale);
    const up: f64 = if (kind == .balloon) @ceil((pins.balloon_lift + pins.balloon_radius + 4) * scale) else half;
    const surface, const into = blankSprite(half * 2, up + half) orelse return null;
    defer c.cairo_destroy(into);
    c.cairo_translate(into, half, up);
    c.cairo_scale(into, scale, scale);
    pinShape(into, kind, category, saved, hovered, .{ .x = 0, .y = 0 });
    return sprites.put(key, .{ .surface = surface, .dx = -@as(i32, @intFromFloat(half)), .dy = -@as(i32, @intFromFloat(up)) });
}

fn drawPin(cr: *c.cairo_t, ink: *Ink, fonts: *const Fonts, scene: pins.View, pin_layout: *const pins.Layout, labels: *const [mapdata.max_places]?Rect, i: usize) void {
    const p = pin_layout.at[i];
    const place = scene.map.places[i];
    const saved = scene.saved.isSet(i);
    const hovered = scene.hovered != null and scene.hovered.? == i;
    // Saved places keep one colour and a star whatever their category, so they
    // read as "mine" at a glance.
    const style: CategoryStyle = if (saved) .{ .fill = palette.saved, .text = palette.saved_text } else categoryStyle(place.category);
    if (pin_layout.kind[i] == .hidden) return;
    const stamped = if (ink.sprites) |sprites| pinSprite(sprites, ink.scale, pin_layout.kind[i], place.category, saved, hovered) else null;
    if (stamped) |sprite| stamp(cr, sprite, ink.scale, p.x, p.y) else pinShape(cr, pin_layout.kind[i], place.category, saved, hovered, p);
    if (labels[i]) |box| {
        var buf: [200]u8 = undefined;
        const kind = pin_layout.kind[i];
        _ = measure(ink, pinFont(fonts, scene, kind), pinLabel(&buf, place, isStrong(scene, kind, i)));
        haloText(cr, ink, box.x0 + 3, box.y0 + 1, style.text, 3.4);
    }
}

/// A category's white pictogram, drawn in a box about eleven units wide around
/// (x, y) and scaled by `k`. Public so the legend chips can show the same shapes.
pub fn drawGlyph(cr: *c.cairo_t, category: mapdata.Category, x: f64, y: f64, k: f64) void {
    const pi = std.math.pi;
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_translate(cr, x, y);
    c.cairo_scale(cr, k, k);
    c.cairo_set_source_rgba(cr, 1, 1, 1, 1);
    c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
    c.cairo_set_line_join(cr, c.CAIRO_LINE_JOIN_ROUND);
    c.cairo_new_path(cr);
    switch (category) {
        .coffee => {
            // Mug: flat top, rounded bottom, handle on the right.
            c.cairo_translate(cr, -0.8, 0.3);
            c.cairo_move_to(cr, -4.2, -3.2);
            c.cairo_line_to(cr, 3.4, -3.2);
            c.cairo_line_to(cr, 3.4, 0.6);
            c.cairo_curve_to(cr, 3.4, 3.0, 1.8, 4.2, -0.4, 4.2);
            c.cairo_curve_to(cr, -2.6, 4.2, -4.2, 3.0, -4.2, 0.6);
            c.cairo_close_path(cr);
            c.cairo_fill(cr);
            c.cairo_arc(cr, 3.9, -0.5, 2.1, -pi / 2.0, pi / 2.0);
            c.cairo_set_line_width(cr, 1.3);
            c.cairo_stroke(cr);
        },
        .food => {
            // Fork on the left, knife on the right.
            c.cairo_set_line_width(cr, 1.15);
            for ([_]f64{ -4.0, -2.5, -1.0 }) |tx| {
                c.cairo_move_to(cr, tx, -4.8);
                c.cairo_line_to(cr, tx, -1.8);
            }
            c.cairo_move_to(cr, -4.0, -1.8);
            c.cairo_curve_to(cr, -4.0, -0.2, -1.0, -0.2, -1.0, -1.8);
            c.cairo_move_to(cr, -2.5, -0.6);
            c.cairo_line_to(cr, -2.5, 4.8);
            c.cairo_stroke(cr);
            c.cairo_move_to(cr, 2.0, -4.9);
            c.cairo_curve_to(cr, 4.4, -3.8, 4.4, -0.6, 2.9, 0.6);
            c.cairo_line_to(cr, 2.0, 0.6);
            c.cairo_close_path(cr);
            c.cairo_fill(cr);
            c.cairo_set_line_width(cr, 1.4);
            c.cairo_move_to(cr, 2.5, 0.2);
            c.cairo_line_to(cr, 2.5, 4.8);
            c.cairo_stroke(cr);
        },
        .bars => {
            // Cocktail glass.
            c.cairo_move_to(cr, -4.6, -4.4);
            c.cairo_line_to(cr, 4.6, -4.4);
            c.cairo_line_to(cr, 0, 0.6);
            c.cairo_close_path(cr);
            c.cairo_fill(cr);
            c.cairo_set_line_width(cr, 1.3);
            c.cairo_move_to(cr, 0, 0.2);
            c.cairo_line_to(cr, 0, 4.4);
            c.cairo_move_to(cr, -2.6, 4.5);
            c.cairo_line_to(cr, 2.6, 4.5);
            c.cairo_stroke(cr);
        },
        .shops => {
            // Shopping bag with a handle.
            c.cairo_move_to(cr, -4.0, -1.6);
            c.cairo_line_to(cr, 4.0, -1.6);
            c.cairo_line_to(cr, 4.4, 4.6);
            c.cairo_line_to(cr, -4.4, 4.6);
            c.cairo_close_path(cr);
            c.cairo_fill(cr);
            c.cairo_arc(cr, 0, -2.0, 2.1, pi, 2.0 * pi);
            c.cairo_set_line_width(cr, 1.3);
            c.cairo_stroke(cr);
        },
        .hotels => {
            // Bed seen from the side: headboard, pillow, mattress, foot.
            c.cairo_set_line_width(cr, 1.5);
            c.cairo_move_to(cr, -4.7, -3.6);
            c.cairo_line_to(cr, -4.7, 3.8);
            c.cairo_move_to(cr, 4.7, 0.6);
            c.cairo_line_to(cr, 4.7, 3.8);
            c.cairo_stroke(cr);
            c.cairo_rectangle(cr, -4.7, 0.2, 9.4, 2.2);
            c.cairo_fill(cr);
            c.cairo_arc(cr, -2.3, -1.5, 1.4, 0, 2.0 * pi);
            c.cairo_fill(cr);
            c.cairo_move_to(cr, 0, 0.2);
            c.cairo_line_to(cr, 0, -1.6);
            c.cairo_curve_to(cr, 3.2, -1.6, 4.7, -1.0, 4.7, 0.2);
            c.cairo_close_path(cr);
            c.cairo_fill(cr);
        },
        .culture => {
            // A museum front: pediment, three columns, a step.
            c.cairo_move_to(cr, -5.0, -1.8);
            c.cairo_line_to(cr, 0, -5.0);
            c.cairo_line_to(cr, 5.0, -1.8);
            c.cairo_close_path(cr);
            c.cairo_fill(cr);
            for ([_]f64{ -3.9, -0.75, 2.4 }) |cx| c.cairo_rectangle(cr, cx, -0.9, 1.5, 3.6);
            c.cairo_rectangle(cr, -5.0, 3.3, 10.0, 1.4);
            c.cairo_fill(cr);
        },
        .parks => {
            // A round tree.
            c.cairo_arc(cr, 0, -1.3, 3.8, 0, 2.0 * pi);
            c.cairo_fill(cr);
            c.cairo_rectangle(cr, -0.8, 1.6, 1.6, 3.3);
            c.cairo_fill(cr);
        },
        .transit => {
            // The front of a tram: body with a windscreen and two lamps cut out.
            c.cairo_set_fill_rule(cr, c.CAIRO_FILL_RULE_EVEN_ODD);
            c.cairo_move_to(cr, -3.7, -2.9);
            c.cairo_curve_to(cr, -3.7, -4.2, -2.9, -4.8, -1.8, -4.8);
            c.cairo_line_to(cr, 1.8, -4.8);
            c.cairo_curve_to(cr, 2.9, -4.8, 3.7, -4.2, 3.7, -2.9);
            c.cairo_line_to(cr, 3.7, 3.0);
            c.cairo_line_to(cr, -3.7, 3.0);
            c.cairo_close_path(cr);
            c.cairo_rectangle(cr, -2.5, -3.4, 5.0, 2.7);
            c.cairo_new_sub_path(cr);
            c.cairo_arc(cr, -1.9, 1.2, 0.75, 0, 2.0 * pi);
            c.cairo_new_sub_path(cr);
            c.cairo_arc(cr, 1.9, 1.2, 0.75, 0, 2.0 * pi);
            c.cairo_fill(cr);
            c.cairo_set_line_width(cr, 1.2);
            c.cairo_move_to(cr, -2.2, 3.2);
            c.cairo_line_to(cr, -3.4, 5.0);
            c.cairo_move_to(cr, 2.2, 3.2);
            c.cairo_line_to(cr, 3.4, 5.0);
            c.cairo_stroke(cr);
        },
    }
}

pub fn drawStar(cr: *c.cairo_t, x: f64, y: f64, k: f64) void {
    c.cairo_new_path(cr);
    for (0..10) |i| {
        const r: f64 = if (i % 2 == 0) 6.2 * k else 2.7 * k;
        const a = -std.math.pi / 2.0 + @as(f64, @floatFromInt(i)) * std.math.pi / 5.0;
        const px = x + @cos(a) * r;
        const py = y + 0.4 * k + @sin(a) * r;
        if (i == 0) c.cairo_move_to(cr, px, py) else c.cairo_line_to(cr, px, py);
    }
    c.cairo_close_path(cr);
    c.cairo_set_source_rgba(cr, 1, 1, 1, 1);
    c.cairo_fill(cr);
}

/// One pane's view as a tinted box on the overview, from corner `a` to corner
/// `b` in the overview's pixels. A view too small to see is a small box round its middle.
pub fn drawOverviewBox(cr: *c.cairo_t, size: geo.Size, a: Point, b: Point, pane: u8, active: bool) void {
    const least: f32 = 9;
    var x0 = a.x;
    var y0 = a.y;
    var x1 = b.x;
    var y1 = b.y;
    if (x1 - x0 < least) {
        const mid = (x0 + x1) / 2;
        x0 = mid - least / 2.0;
        x1 = mid + least / 2.0;
    }
    if (y1 - y0 < least) {
        const mid = (y0 + y1) / 2;
        y0 = mid - least / 2.0;
        y1 = mid + least / 2.0;
    }
    const x = std.math.clamp(x0, 1, size.w - 5);
    const y = std.math.clamp(y0, 1, size.h - 5);
    const w = @max(4, std.math.clamp(x1, 5, size.w - 1) - x);
    const h = @max(4, std.math.clamp(y1, 5, size.h - 1) - y);
    const rgb = if (pane == 0) palette.accent else palette.compare;
    c.cairo_rectangle(cr, x, y, w, h);
    color(cr, rgb, if (active) 0.18 else 0.08);
    c.cairo_fill_preserve(cr);
    color(cr, rgb, if (active) 1 else 0.7);
    c.cairo_set_line_width(cr, if (active) 1.8 else 1.2);
    c.cairo_stroke(cr);
}

pub fn drawScaleBar(cr: *c.cairo_t, pixels: f32, height: f32) void {
    const y = height - 3;
    for ([_]bool{ true, false }) |halo| {
        c.cairo_move_to(cr, 1.5, y - 5);
        c.cairo_line_to(cr, 1.5, y);
        c.cairo_line_to(cr, 1.5 + pixels, y);
        c.cairo_line_to(cr, 1.5 + pixels, y - 5);
        if (halo) c.cairo_set_source_rgba(cr, 1, 1, 1, 0.9) else c.cairo_set_source_rgba(cr, 0.25, 0.25, 0.27, 1);
        c.cairo_set_line_width(cr, if (halo) 4 else 1.5);
        c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_SQUARE);
        c.cairo_set_line_join(cr, c.CAIRO_LINE_JOIN_MITER);
        c.cairo_stroke(cr);
    }
}

/// The colour of the thin frame on the map the sidebar is following: that pane's overview colour.
pub fn activeFrameColor(pane: u8) [3]f64 {
    const rgb = if (pane == 0) palette.accent else palette.compare;
    return .{ rgb.r, rgb.g, rgb.b };
}

test "stamped labels and pins look the same as drawing them directly" {
    const t = std.testing;
    var map = try Map.load(t.allocator, Map.embedded);
    defer map.deinit();
    var fonts: Fonts = .init();
    defer fonts.deinit();
    var sprites: Sprites = .init(t.allocator);
    defer sprites.deinit();
    const w = 900;
    const h = 600;
    var shown: mapdata.PlaceSet = .empty;
    for (0..map.places.len) |place| shown.set(place);
    var saved: mapdata.PlaceSet = .empty;
    saved.set(5);
    const scene: pins.View = .{
        .map = &map,
        .cam = .{ .x = map.places[3].at.x, .y = map.places[3].at.y, .zoom = 2 },
        .size = .{ .w = w, .h = h },
        .shown = shown,
        .selected = 3,
        .hovered = 4,
        .saved = saved,
    };
    var pictures: [3][]const u8 = undefined;
    var surfaces: [3]*c.cairo_surface_t = undefined;
    // Directly, then stamped while the pictures are being made, then stamped from the kept ones.
    for (&pictures, &surfaces, 0..) |*bytes, *surface, pass| {
        surface.* = c.cairo_image_surface_create(c.CAIRO_FORMAT_RGB24, w, h).?;
        const cr = c.cairo_create(surface.*).?;
        defer c.cairo_destroy(cr);
        drawMap(cr, &fonts, scene, null, false, .{ .sprites = if (pass == 0) null else &sprites });
        c.cairo_surface_flush(surface.*);
        bytes.* = c.cairo_image_surface_get_data(surface.*)[0 .. w * h * 4];
    }
    defer for (surfaces) |surface| c.cairo_surface_destroy(surface);
    try t.expect(sprites.made > 20);
    const made = sprites.made;
    try t.expectEqualSlices(u8, pictures[1], pictures[2]);
    try t.expectEqual(made, sprites.made);
    // Against direct drawing: the same marks, give or take soft edges landing on whole pixels.
    var differ: usize = 0;
    var i: usize = 0;
    while (i < pictures[0].len) : (i += 4) {
        var d: u32 = 0;
        for (0..3) |k| d = @max(d, @abs(@as(i32, pictures[0][i + k]) - @as(i32, pictures[1][i + k])));
        if (d > 48) differ += 1;
    }
    try t.expect(differ * 100 < w * h);
}
