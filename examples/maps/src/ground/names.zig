//! Owns which of the world's names stand over one map view, where, and how each is drawn.
//!
//! UI thread only. `layer.zig` offers it the names that came with the pictures on show.
const std = @import("std");
const c = @import("c");
const geo = @import("../geo.zig");
const carto = @import("carto.zig");
const prefs = @import("../prefs.zig");
const worldview = @import("worldview.zig");
const Look = prefs.Look;
const lookCode = worldview.lookCode;
const Sight = worldview.Sight;

/// A name of the world's on the map, and the place it names.
pub const Named = struct {
    kind: carto.LabelKind,
    group: carto.PoiGroup,
    /// Where the place is, as fractions of the planet.
    u: f64,
    v: f64,
    name: [72]u8,
    name_len: u8,

    pub fn text(n: *const Named) []const u8 {
        return n.name[0..n.name_len];
    }

    /// What kind of place it is, in a word or two.
    pub fn word(n: *const Named) []const u8 {
        return switch (n.kind) {
            .country => "Country",
            .state => "Region",
            .city => "City",
            .town => "Town",
            .village => "Village",
            .suburb => "Neighbourhood",
            .water => "Water",
            .park => "Park",
            .peak => "Peak",
            .airport => "Airport",
            .station => "Station",
            .landmark => "Landmark",
            .poi => switch (n.group) {
                .none => "Place",
                .food => "Food and drink",
                .shop => "Shop",
                .lodging => "Place to stay",
                .culture => "Culture",
                .park => "Park",
                .transit => "Transit",
                .health => "Health",
                .learning => "School",
                .civic => "Public building",
            },
            .continent, .ocean, .shield, .highway, .road, .street => "",
        };
    }
};

/// Room on the map that something of the app's own (a pin) has taken: the
/// world's names keep off it. A square, `half` window pixels each way from a
/// spot given as fractions of the planet, moved `dy` pixels down the window.
pub const Claim = struct { u: f64, v: f64, dy: f32 = 0, half: f32 };

/// The names on show over one view, as ready-made textures.
pub const Names = struct {
    gpa: std.mem.Allocator,
    /// What was offered this round, then what was chosen.
    offered: std.ArrayList(Offer) = .empty,
    placed: std.ArrayList(Placed) = .empty,
    sprites: std.AutoHashMapUnmanaged(SpriteKey, Sprite) = .empty,
    sizes: std.AutoHashMapUnmanaged(SpriteKey, ?Sprite) = .empty,
    sprite_bytes: usize = 0,
    round: u32 = 0,
    /// For measuring and drawing text.
    scratch: ?*c.cairo_surface_t = null,
    layout: ?*c.PangoLayout = null,
    fonts: [font_count]?*c.PangoFontDescription = @splat(null),

    /// The last placing ran out of its time for drawing new names; the rest come next frame.
    unfinished: bool = false,
    fresh: u32 = 0,
    /// Ground where places are someone else's to show.
    skip: ?[4]f64 = null,
    /// Room the app's pins hold, and a number that changes when they do.
    claims: std.ArrayList(Claim) = .empty,
    claims_mark: u64 = 0,
    claims_new: bool = false,

    // What the placing on show was worked out for.
    generation: u64 = std.math.maxInt(u64),
    look: u8 = 0,
    span: f64 = 0,
    u0: f64 = 0,
    v0: f64 = 0,
    when: i64 = 0,
    made: u64 = 0,

    /// Most pixel memory the name textures may hold.
    pub const budget = 16 << 20;
    /// Names drawn for the first time in one frame, at most: each costs a
    /// fraction of a millisecond, and a frame has sixteen in all.
    const fresh_per_frame = 10;
    const font_count = @typeInfo(Face).@"enum".field_names.len;
    const max_pois = 25;

    const Offer = struct { label: *carto.Label, x: f32, y: f32, natural: f32 };
    const Placed = struct {
        /// Where it sits, as fractions of the planet, and the picture to put there.
        u: f64,
        v: f64,
        texture: *c.GdkTexture,
        w: f32,
        h: f32,
        /// How far the picture's centre is from the spot, in device pixels.
        dy: f32,
        angle: f32,
        id: u64,
        /// What it names, and where that is: a click on the name is a click on the place.
        kind: carto.LabelKind = .poi,
        group: carto.PoiGroup = .none,
        at_u: f64 = 0,
        at_v: f64 = 0,
        name: [72]u8 = undefined,
        name_len: u8 = 0,
    };
    const SpriteKey = struct { id: u64, look: u8, sharp: u16 };
    const Sprite = struct { texture: *c.GdkTexture, w: f32, h: f32, dy: f32, bytes: usize, used: u32 };
    const Face = enum { country, city, city_small, town, small, water, park, station, poi, highway, road, shield };

    pub fn init(gpa: std.mem.Allocator) Names {
        return .{ .gpa = gpa };
    }

    pub fn deinit(names: *Names) void {
        var it = names.sprites.valueIterator();
        while (it.next()) |held| c.g_object_unref(held.texture);
        names.sprites.deinit(names.gpa);
        names.sizes.deinit(names.gpa);
        names.offered.deinit(names.gpa);
        names.placed.deinit(names.gpa);
        names.claims.deinit(names.gpa);
        if (names.layout) |layout| c.g_object_unref(layout);
        if (names.scratch) |surface| c.cairo_surface_destroy(surface);
        for (names.fonts) |maybe| if (maybe) |f| c.pango_font_description_free(f);
    }

    /// Takes the room pins hold this frame. A different set means placing again.
    pub fn claim(names: *Names, claims: []const Claim) void {
        var hash = std.hash.Wyhash.init(claims.len);
        hash.update(std.mem.sliceAsBytes(claims));
        const mark = hash.final();
        if (mark == names.claims_mark) return;
        names.claims.clearRetainingCapacity();
        names.claims.appendSlice(names.gpa, claims) catch {};
        names.claims_mark = mark;
        // Like a slide: placed again soon, but not on every frame of a drag.
        names.claims_new = true;
    }

    /// Where the names on show sit, in window units, as squares along each one
    /// (a slanted street name is not its whole bounding box). Only those touching
    /// `within`. Returns how many squares were written.
    pub fn boxes(names: *const Names, sight: Sight, within: geo.Rect, out: []geo.Rect) usize {
        var n: usize = 0;
        const sharp: f32 = @floatCast(sight.sharp);
        for (names.placed.items) |p| {
            const cx: f32 = @floatCast((p.u - sight.u0) * sight.span);
            const cy: f32 = @floatCast((p.v - sight.v0) * sight.span);
            const w = p.w / sharp;
            const h = p.h / sharp;
            if (p.angle == 0) {
                const box: geo.Rect = .{ .x0 = cx - w / 2, .y0 = cy + p.dy / sharp - h / 2, .x1 = cx + w / 2, .y1 = cy + p.dy / sharp + h / 2 };
                if (!box.overlaps(within)) continue;
                if (n == out.len) return n;
                out[n] = box;
                n += 1;
                continue;
            }
            const steps: usize = @intFromFloat(@max(2, @ceil(w / h)));
            for (0..steps) |i| {
                const along = (@as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps - 1)) - 0.5) * (w - h);
                const x = cx + @cos(p.angle) * along;
                const y = cy + @sin(p.angle) * along;
                const box: geo.Rect = .{ .x0 = x - h / 2, .y0 = y - h / 2, .x1 = x + h / 2, .y1 = y + h / 2 };
                if (!box.overlaps(within)) continue;
                if (n == out.len) return n;
                out[n] = box;
                n += 1;
            }
        }
        return n;
    }

    /// A picture is going away: nothing placed may point into it any more.
    /// The named place whose name (or the spot it names) is under a point of
    /// the window. Roads, seas and continents are not places to open a card for.
    pub fn under(names: *const Names, sight: Sight, point: geo.Point) ?Named {
        const sharp: f32 = @floatCast(sight.sharp);
        var i: usize = names.placed.items.len;
        while (i != 0) {
            i -= 1;
            const p = &names.placed.items[i];
            if (p.name_len == 0) continue;
            switch (p.kind) {
                .continent, .ocean, .shield, .highway, .road, .street => continue,
                else => {},
            }
            const cx: f32 = @floatCast((p.u - sight.u0) * sight.span);
            const cy: f32 = @floatCast((p.v - sight.v0) * sight.span);
            const w = p.w / sharp;
            const h = p.h / sharp;
            const box: geo.Rect = .{ .x0 = cx - w / 2 - 3, .y0 = cy + p.dy / sharp - h / 2 - 3, .x1 = cx + w / 2 + 3, .y1 = cy + p.dy / sharp + h / 2 + 3 };
            if (!box.contains(point) and std.math.hypot(cx - point.x, cy - point.y) > 9) continue;
            return .{ .kind = p.kind, .group = p.group, .u = p.at_u, .v = p.at_v, .name = p.name, .name_len = p.name_len };
        }
        return null;
    }

    pub fn forget(names: *Names) void {
        names.offered.clearRetainingCapacity();
        names.generation = std.math.maxInt(u64);
    }

    /// Whether the names need placing again: new ground, a new look, a zoom, or
    /// a slide far enough that new names have come into the window. While the
    /// map is moving this is checked a few times a second, not every frame;
    /// between times the names ride along with the ground.
    pub fn stale(names: *Names, generation: u64, sight: Sight, look: u8, now: i64, moving: bool) bool {
        if (names.generation == std.math.maxInt(u64) or names.unfinished) return true;
        const changed = names.generation != generation or names.look != look or names.claims_new;
        const zoomed = @abs(@log2(sight.span / names.span)) > 0.04;
        const slid = @max(@abs(sight.u0 - names.u0), @abs(sight.v0 - names.v0)) * sight.span > 96;
        if (!changed and !zoomed and !slid) return false;
        return !moving or now - names.when > 90 * std.time.us_per_ms;
    }

    pub fn begin(names: *Names, generation: u64, sight: Sight, look: u8, now: i64) void {
        names.offered.clearRetainingCapacity();
        names.placed.clearRetainingCapacity();
        names.generation = generation;
        names.look = look;
        names.span = sight.span;
        names.u0 = sight.u0;
        names.v0 = sight.v0;
        names.when = now;
        names.round +%= 1;
        names.claims_new = false;
        names.unfinished = false;
        names.fresh = 0;
    }

    pub fn offer(names: *Names, label: *carto.Label, sight: Sight, natural: f64) void {
        if (names.skip) |r| {
            // A name's middle may sit outside and its letters reach in: keep a margin clear.
            const m = 80 / sight.span;
            if (label.x >= r[0] - m and label.x <= r[2] + m and label.y >= r[1] - m and label.y <= r[3] + m) return;
        }
        // The copy of the planet nearest the window's middle.
        var u = label.x;
        const mid = sight.u0 + sight.w / 2 / sight.span;
        u += @round(mid - u);
        const x = (u - sight.u0) * sight.span;
        const y = (label.y - sight.v0) * sight.span;
        if (x < -200 or y < -100 or x > sight.w + 200 or y > sight.h + 100) return;
        names.offered.append(names.gpa, .{ .label = label, .x = @floatCast(x), .y = @floatCast(y), .natural = @floatCast(natural) }) catch {};
    }

    pub fn settle(names: *Names, sight: Sight, look: Look) void {
        std.mem.sort(Offer, names.offered.items, {}, struct {
            fn before(_: void, a: Offer, b: Offer) bool {
                const ka = a.label.kind.order();
                const kb = b.label.kind.order();
                if (ka != kb) return ka < kb;
                if (a.label.rank != b.label.rank) return a.label.rank < b.label.rank;
                if (a.label.id != b.label.id) return a.label.id < b.label.id;
                // The same name twice: the one nearer the top-left, always, so it does not hop.
                return if (a.y != b.y) a.y < b.y else a.x < b.x;
            }
        }.before);
        var taken: [512]geo.Rect = undefined;
        var taken_len: usize = 0;
        // Pins first: they were there before any name is chosen.
        for (names.claims.items) |held| {
            if (taken_len == taken.len / 2) break;
            const x: f32 = @floatCast((held.u - sight.u0) * sight.span);
            const y: f32 = @as(f32, @floatCast((held.v - sight.v0) * sight.span)) + held.dy;
            if (x < -held.half or y < -held.half or x > sight.w + held.half or y > sight.h + held.half) continue;
            taken[taken_len] = .{ .x0 = x - held.half, .y0 = y - held.half, .x1 = x + held.half, .y1 = y + held.half };
            taken_len += 1;
        }
        var pois: usize = 0;
        const sharp_code: u16 = @intFromFloat(@round(sight.sharp * 120));
        const code = lookCode(look);
        for (names.offered.items) |o| {
            const label = o.label;
            if (label.kind == .poi and pois >= max_pois) continue;
            if (taken_len == taken.len) break;
            // Every name's box covers its own spot, so a spot already covered can never fit.
            const covered = for (taken[0..taken_len]) |b| {
                if (o.x > b.x0 and o.x < b.x1 and o.y > b.y0 and o.y < b.y1) break true;
            } else false;
            if (covered) continue;
            const pic = names.sizeOf(label, look, code, sight.sharp, sharp_code) orelse continue;
            const w = pic.w / @as(f32, @floatCast(sight.sharp));
            const h = pic.h / @as(f32, @floatCast(sight.sharp));
            const dy = pic.dy / @as(f32, @floatCast(sight.sharp));
            var box: geo.Rect = undefined;
            if (label.kind.along()) {
                // A street's name must fit on the street.
                if (w > label.room * o.natural * 0.9) continue;
                const cos = @abs(@cos(label.angle));
                const sin = @abs(@sin(label.angle));
                const bw = (w * cos + h * sin) / 2;
                const bh = (w * sin + h * cos) / 2;
                box = .{ .x0 = o.x - bw, .y0 = o.y - bh, .x1 = o.x + bw, .y1 = o.y + bh };
            } else box = .{ .x0 = o.x - w / 2, .y0 = o.y + dy - h / 2, .x1 = o.x + w / 2, .y1 = o.y + dy + h / 2 };
            // Half a name at the window's edge is worse than none.
            if (box.x1 < 0 or box.y1 < 0 or box.x0 > sight.w or box.y0 > sight.h) continue;
            const roomy = box.grow(if (label.kind == .poi or label.kind == .station) 6 else 3);
            const clear = for (taken[0..taken_len]) |r| {
                if (r.overlaps(roomy)) break false;
            } else true;
            if (!clear) continue;
            // The same name again only a good way off: a long street is named every so often, not every block.
            const apart: f32 = if (label.kind.along()) 420 else 260;
            const repeated = for (names.placed.items) |p| {
                if (p.id != label.id) continue;
                const px = (p.u - sight.u0) * sight.span;
                const py = (p.v - sight.v0) * sight.span;
                if (std.math.hypot(px - o.x, py - o.y) < apart) break true;
            } else false;
            if (repeated) continue;
            // Only a name that will be shown is worth drawing. One still waiting for its
            // turn keeps its place, so a lesser name does not flash up there meanwhile.
            const art = names.spriteOf(label, look, code, sight.sharp, sharp_code) orelse {
                taken[taken_len] = box;
                taken_len += 1;
                if (label.kind == .poi) pois += 1;
                continue;
            };
            taken[taken_len] = box;
            taken_len += 1;
            if (label.kind == .poi) pois += 1;
            names.placed.append(names.gpa, .{
                .u = sight.u0 + @as(f64, o.x) / sight.span,
                .v = sight.v0 + @as(f64, o.y) / sight.span,
                .texture = art.texture,
                .w = pic.w,
                .h = pic.h,
                .dy = pic.dy,
                .angle = if (label.kind.along()) label.angle else 0,
                .id = label.id,
                .kind = label.kind,
                .group = label.group,
                .at_u = label.x,
                .at_v = label.y,
            }) catch break;
            // The text is copied: the picture it came from can go before the name does.
            const kept = &names.placed.items[names.placed.items.len - 1];
            var keep = @min(label.text.len, kept.name.len);
            while (keep > 0 and keep < label.text.len and label.text[keep] & 0xC0 == 0x80) keep -= 1;
            @memcpy(kept.name[0..keep], label.text[0..keep]);
            kept.name_len = @intCast(keep);
        }
        names.offered.clearRetainingCapacity();
        names.sweep();
    }

    /// Drops name textures not used for a while once they pass the budget.
    fn sweep(names: *Names) void {
        if (names.sprite_bytes <= budget) return;
        var it = names.sprites.iterator();
        while (it.next()) |entry| {
            if (names.round -% entry.value_ptr.used < 2) continue;
            // A texture on show this round is never dropped: `placed` holds it.
            names.sprite_bytes -= entry.value_ptr.bytes;
            c.g_object_unref(entry.value_ptr.texture);
            names.sprites.removeByPtr(entry.key_ptr);
        }
    }

    pub fn draw(names: *Names, snapshot: *c.GtkSnapshot, sight: Sight) void {
        for (names.placed.items) |p| {
            // Whole device pixels, so the text is copied, never resampled.
            const cx = @round((p.u - sight.u0) * sight.span * sight.sharp);
            const cy = @round((p.v - sight.v0) * sight.span * sight.sharp);
            if (p.angle == 0) {
                const where = worldview.rect(cx - @floor(p.w / 2), cy + p.dy - @floor(p.h / 2), p.w, p.h);
                c.gtk_snapshot_append_texture(snapshot, p.texture, &where);
            } else {
                c.gtk_snapshot_save(snapshot);
                const at: c.graphene_point_t = .{ .x = @floatCast(cx), .y = @floatCast(cy) };
                c.gtk_snapshot_translate(snapshot, &at);
                c.gtk_snapshot_rotate(snapshot, std.math.radiansToDegrees(p.angle));
                const where = worldview.rect(-@floor(p.w / 2), -@floor(p.h / 2), p.w, p.h);
                c.gtk_snapshot_append_texture(snapshot, p.texture, &where);
                c.gtk_snapshot_restore(snapshot);
            }
        }
    }

    fn font(names: *Names, face: Face) *c.PangoFontDescription {
        const i = @backingInt(face);
        if (names.fonts[i]) |f| return f;
        const family = "Adwaita Sans, Inter, Cantarell, Noto Sans, Noto Sans CJK JP, Noto Sans Arabic, sans-serif";
        const spec: struct { [*:0]const u8, f64 } = switch (face) {
            .country => .{ family ++ " Semi-Bold", 13.5 },
            .city => .{ family ++ " Bold", 15 },
            .city_small => .{ family ++ " Semi-Bold", 13 },
            .town => .{ family ++ " Semi-Bold", 12 },
            .small => .{ family ++ " Medium", 11 },
            .water => .{ family ++ " Medium Italic", 11.5 },
            .park => .{ family ++ " Medium", 11 },
            .station => .{ family ++ " Semi-Bold", 11 },
            .poi => .{ family ++ " Medium", 10.5 },
            .highway => .{ family ++ " Semi-Bold", 11 },
            .road => .{ family ++ " Medium", 10.5 },
            .shield => .{ family ++ " Bold", 9.5 },
        };
        const made: *c.PangoFontDescription = c.pango_font_description_from_string(spec[0]).?;
        c.pango_font_description_set_absolute_size(made, spec[1] * c.PANGO_SCALE);
        names.fonts[i] = made;
        return made;
    }

    /// What a name's picture is remembered by. A name's `id` is who it is; the
    /// picture also depends on whether its second line, in its own script, is
    /// drawn, and that comes and goes with the zoom. One id for both would fit
    /// the two-line picture into the one-line box, or the other way round.
    fn pictureId(label: *const carto.Label) u64 {
        return if (label.local.len == 0) label.id else label.id ^ std.hash.Wyhash.hash(0x6c6f63616c, label.local);
    }

    /// How big a name's picture will be, measured once. Null when it cannot be drawn.
    fn sizeOf(names: *Names, label: *const carto.Label, look: Look, code: u8, sharp: f64, sharp_code: u16) ?Sprite {
        const key: SpriteKey = .{ .id = pictureId(label), .look = 0, .sharp = sharp_code };
        if (names.sizes.get(key)) |known| return known;
        if (names.sizes.count() > 32768) names.sizes.clearRetainingCapacity();
        const found = names.make(label, look, code, sharp, sharp_code, true);
        names.sizes.put(names.gpa, key, found) catch {};
        return found;
    }

    /// The texture of one name in this look, drawn now if it is new. Null when
    /// it cannot be drawn: no memory, or no font on this computer has its letters.
    fn spriteOf(names: *Names, label: *const carto.Label, look: Look, code: u8, sharp: f64, sharp_code: u16) ?Sprite {
        const key: SpriteKey = .{ .id = pictureId(label), .look = code, .sharp = sharp_code };
        if (names.sprites.getPtr(key)) |found| {
            found.used = names.round;
            return found.*;
        }
        if (names.fresh >= fresh_per_frame) {
            names.unfinished = true;
            return null;
        }
        names.fresh += 1;
        return names.make(label, look, code, sharp, sharp_code, false);
    }

    fn make(names: *Names, label: *const carto.Label, look: Look, code: u8, sharp: f64, sharp_code: u16, only_size: bool) ?Sprite {
        const key: SpriteKey = .{ .id = pictureId(label), .look = code, .sharp = sharp_code };
        if (names.scratch == null) {
            names.scratch = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 1, 1);
            const cr = c.cairo_create(names.scratch) orelse return null;
            defer c.cairo_destroy(cr);
            names.layout = c.pango_cairo_create_layout(cr);
        }
        const layout = names.layout orelse return null;
        const pal = carto.Palette.of(look);
        const face: Face, const rgb: carto.Rgb = switch (label.kind) {
            .continent, .country => .{ .country, pal.text },
            .state => .{ .small, pal.text_minor },
            .city => .{ if (label.rank < 12) .city else .city_small, pal.text },
            .town => .{ .town, pal.text },
            .village, .suburb => .{ .small, pal.text_minor },
            .ocean, .water => .{ .water, pal.text_water },
            .park, .peak => .{ .park, pal.text_park },
            .airport, .station => .{ .station, pal.text_transit },
            .landmark => .{ .station, poiText(pal, label.group) },
            .poi => .{ .poi, poiText(pal, label.group) },
            .shield => .{ .shield, pal.text_road },
            .highway => .{ .highway, pal.text_road },
            .road, .street => .{ .road, pal.text_road },
        };
        c.pango_layout_set_font_description(layout, names.font(face));
        c.pango_layout_set_alignment(layout, c.PANGO_ALIGN_CENTER);
        c.pango_layout_set_width(layout, if (label.kind.along()) -1 else 150 * c.PANGO_SCALE);
        c.pango_layout_set_wrap(layout, c.PANGO_WRAP_WORD);
        // The name in the user's language, with the local script under it where
        // that differs and this computer can show it.
        var buf: [320]u8 = undefined;
        var text = label.text;
        if (label.kind == .state or label.kind == .country or label.kind == .continent) text = upper(&buf, text);
        var with_local = false;
        if (label.local.len != 0 and text.len + label.local.len + 1 <= buf.len) {
            var both: [320]u8 = undefined;
            const joined = std.fmt.bufPrint(&both, "{s}\n{s}", .{ text, label.local }) catch text;
            c.pango_layout_set_text(layout, joined.ptr, @intCast(joined.len));
            with_local = c.pango_layout_get_unknown_glyphs_count(layout) == 0;
        }
        if (!with_local) {
            c.pango_layout_set_text(layout, text.ptr, @intCast(text.len));
            if (c.pango_layout_get_unknown_glyphs_count(layout) != 0) return null;
        }
        if (label.kind == .country or label.kind == .state or label.kind == .ocean) {
            const attrs = c.pango_attr_list_new();
            defer c.pango_attr_list_unref(attrs);
            c.pango_attr_list_insert(attrs, c.pango_attr_letter_spacing_new(@intFromFloat(1.2 * @as(f64, c.PANGO_SCALE))));
            c.pango_layout_set_attributes(layout, attrs);
        } else c.pango_layout_set_attributes(layout, null);
        var ink: c.PangoRectangle = undefined;
        var logical: c.PangoRectangle = undefined;
        c.pango_layout_get_pixel_extents(layout, &ink, &logical);
        const dotted = label.kind == .poi or label.kind == .station or label.kind == .airport or label.kind == .peak or label.kind == .landmark;
        if (label.kind == .shield) return names.plate(key, layout, pal, look, sharp, logical, only_size);
        const dot: f64 = if (!dotted) 0 else if (label.kind == .poi) 4 else 4.5;
        const pad = 3.0;
        const text_w: f64 = @floatFromInt(logical.width);
        const text_h: f64 = @floatFromInt(logical.height);
        const w = @ceil((text_w + 2 * pad) * sharp);
        const top = if (dotted) dot * 2 + 3 else 0;
        const h = @ceil((text_h + 2 * pad + top) * sharp);
        if (w < 1 or h < 1 or w > 2048 or h > 512) return null;
        if (only_size) return .{ .texture = undefined, .w = @floatCast(w), .h = @floatCast(h), .dy = if (dotted) @floatCast(@round(h / 2 - (dot + 1.5) * sharp)) else 0, .bytes = 0, .used = 0 };
        const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, @intFromFloat(w), @intFromFloat(h)) orelse return null;
        defer c.cairo_surface_destroy(surface);
        if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return null;
        {
            const cr = c.cairo_create(surface) orelse return null;
            defer c.cairo_destroy(cr);
            c.cairo_scale(cr, sharp, sharp);
            c.pango_cairo_update_layout(cr, layout);
            if (dotted) {
                // The spot itself: a small disc in the kind's colour, ringed so it reads on any ground.
                const cx = (text_w + 2 * pad) / 2;
                const cy = dot + 1.5;
                c.cairo_arc(cr, cx, cy, dot + 1.2, 0, 2 * std.math.pi);
                c.cairo_set_source_rgba(cr, pal.halo.r, pal.halo.g, pal.halo.b, 0.95);
                c.cairo_fill(cr);
                c.cairo_arc(cr, cx, cy, dot, 0, 2 * std.math.pi);
                c.cairo_set_source_rgba(cr, rgb.r, rgb.g, rgb.b, 1);
                c.cairo_fill(cr);
            }
            // An outline in the ground's colour, then the letters: readable over anything.
            c.cairo_move_to(cr, pad - @as(f64, @floatFromInt(logical.x)), pad + top - @as(f64, @floatFromInt(logical.y)));
            c.pango_cairo_layout_path(cr, layout);
            c.cairo_set_line_join(cr, c.CAIRO_LINE_JOIN_ROUND);
            c.cairo_set_line_width(cr, 3.2);
            c.cairo_set_source_rgba(cr, pal.halo.r, pal.halo.g, pal.halo.b, if (look.dark) 0.85 else 0.92);
            c.cairo_stroke_preserve(cr);
            c.cairo_set_source_rgba(cr, rgb.r, rgb.g, rgb.b, 1);
            c.cairo_fill(cr);
        }
        c.cairo_surface_flush(surface);
        const stride: usize = @intCast(c.cairo_image_surface_get_stride(surface));
        const size = stride * @as(usize, @intFromFloat(h));
        const bytes = c.g_bytes_new(c.cairo_image_surface_get_data(surface), size) orelse return null;
        defer c.g_bytes_unref(bytes);
        const texture = c.gdk_memory_texture_new(@intFromFloat(w), @intFromFloat(h), c.GDK_MEMORY_B8G8R8A8_PREMULTIPLIED, bytes, stride) orelse return null;
        const made: Sprite = .{
            .texture = @ptrCast(texture),
            .w = @floatCast(w),
            .h = @floatCast(h),
            // A dotted name hangs under its spot; the others sit centred on theirs.
            .dy = if (dotted) @floatCast(@round(h / 2 - (dot + 1.5) * sharp)) else 0,
            .bytes = size,
            .used = names.round,
        };
        names.sprites.put(names.gpa, key, made) catch {
            c.g_object_unref(texture);
            return null;
        };
        names.sprite_bytes += size;
        names.made += 1;
        return made;
    }

    /// A road number: dark figures on a pale rounded plate with a thin rim (pale on dark at night).
    fn plate(names: *Names, key: SpriteKey, layout: *c.PangoLayout, pal: *const carto.Palette, look: Look, sharp: f64, logical: c.PangoRectangle, only_size: bool) ?Sprite {
        const text_w: f64 = @floatFromInt(logical.width);
        const text_h: f64 = @floatFromInt(logical.height);
        const side = 4.5;
        const w = @ceil((@max(text_w, text_h - 2) + 2 * side + 2) * sharp);
        const h = @ceil((text_h + 4) * sharp);
        if (w < 1 or h < 1 or w > 512 or h > 256) return null;
        if (only_size) return .{ .texture = undefined, .w = @floatCast(w), .h = @floatCast(h), .dy = 0, .bytes = 0, .used = 0 };
        const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, @intFromFloat(w), @intFromFloat(h)) orelse return null;
        defer c.cairo_surface_destroy(surface);
        if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return null;
        {
            const cr = c.cairo_create(surface) orelse return null;
            defer c.cairo_destroy(cr);
            c.cairo_scale(cr, sharp, sharp);
            c.pango_cairo_update_layout(cr, layout);
            const bw = w / sharp - 2;
            const bh = h / sharp - 2;
            const r = 3.5;
            c.cairo_new_sub_path(cr);
            c.cairo_arc(cr, 1 + bw - r, 1 + r, r, -std.math.pi / 2.0, 0);
            c.cairo_arc(cr, 1 + bw - r, 1 + bh - r, r, 0, std.math.pi / 2.0);
            c.cairo_arc(cr, 1 + r, 1 + bh - r, r, std.math.pi / 2.0, std.math.pi);
            c.cairo_arc(cr, 1 + r, 1 + r, r, std.math.pi, 1.5 * std.math.pi);
            c.cairo_close_path(cr);
            const face: carto.Rgb = if (look.dark) .{ .r = 0.24, .g = 0.25, .b = 0.29 } else .{ .r = 1, .g = 1, .b = 1 };
            c.cairo_set_source_rgba(cr, face.r, face.g, face.b, 0.96);
            c.cairo_fill_preserve(cr);
            c.cairo_set_source_rgba(cr, pal.text_road.r, pal.text_road.g, pal.text_road.b, 0.55);
            c.cairo_set_line_width(cr, 1);
            c.cairo_stroke(cr);
            c.cairo_move_to(cr, (w / sharp - text_w) / 2 - @as(f64, @floatFromInt(logical.x)), (h / sharp - text_h) / 2 - @as(f64, @floatFromInt(logical.y)));
            c.cairo_set_source_rgba(cr, pal.text_road.r, pal.text_road.g, pal.text_road.b, 1);
            c.pango_cairo_show_layout(cr, layout);
        }
        c.cairo_surface_flush(surface);
        const stride: usize = @intCast(c.cairo_image_surface_get_stride(surface));
        const size = stride * @as(usize, @intFromFloat(h));
        const bytes = c.g_bytes_new(c.cairo_image_surface_get_data(surface), size) orelse return null;
        defer c.g_bytes_unref(bytes);
        const texture = c.gdk_memory_texture_new(@intFromFloat(w), @intFromFloat(h), c.GDK_MEMORY_B8G8R8A8_PREMULTIPLIED, bytes, stride) orelse return null;
        const made: Sprite = .{ .texture = @ptrCast(texture), .w = @floatCast(w), .h = @floatCast(h), .dy = 0, .bytes = size, .used = names.round };
        names.sprites.put(names.gpa, key, made) catch {
            c.g_object_unref(texture);
            return null;
        };
        names.sprite_bytes += size;
        names.made += 1;
        return made;
    }

    fn poiText(pal: *const carto.Palette, group: carto.PoiGroup) carto.Rgb {
        return switch (group) {
            .park => pal.text_park,
            .transit => pal.text_transit,
            else => pal.text_poi,
        };
    }

    /// ASCII letters in capitals; other scripts as they are.
    fn upper(buf: []u8, text: []const u8) []const u8 {
        if (text.len > buf.len) return text;
        for (text, 0..) |ch, i| buf[i] = std.ascii.toUpper(ch);
        return buf[0..text.len];
    }
};
