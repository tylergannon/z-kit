//! Its own file so a mark's size is written once, for drawing it, naming it, keeping names off it and hitting it.
//!
//! Draws what the user's own tools leave on a map (`tools.zig`): dropped pins,
//! the line being measured, the point a menu was opened at, and the names
//! beside pins; and the places of the world marked there. It also answers what is under the pointer, from the same
//! numbers it draws with, so a click and the picture always agree.
//!
//! Every mark is drawn by the GPU from a few shapes, at the copy of the planet
//! nearest the middle of the view, so it costs the same anywhere and stays put
//! across the date line.

const std = @import("std");
const c = @import("c");
const ws = @import("world_services");
const geo = @import("../geo.zig");
const state = @import("../state.zig");
const prefs = @import("../prefs.zig");
const tools_mod = @import("../points/tools.zig");
const world_mod = @import("../places/world.zig");
const far = @import("../trips/far.zig");
const trip = @import("../trips/trip.zig");
const names_mod = @import("../ground/names.zig");
const guides_mod = @import("../guides/guides.zig");
const guides_ui = @import("../guides/guides_ui.zig");

const Point = geo.Point;
const Camera = geo.Camera;

/// A dropped pin: a round head on a stem, the foot of the stem on the spot.
const head_radius: f32 = 9;
const stem: f32 = 22;
const point_radius: f32 = 6.5;

pub const Hit = union(enum) {
    /// A point of the measured line.
    point: u8,
    dropped: u32,
};

pub const View = struct { cam: Camera, size: geo.Size };

const Rgba = c.GdkRGBA;
const white: Rgba = .{ .red = 1, .green = 1, .blue = 1, .alpha = 1 };
const shade: Rgba = .{ .red = 0, .green = 0, .blue = 0, .alpha = 0.35 };
const berry: Rgba = .{ .red = 0.76, .green = 0.13, .blue = 0.44, .alpha = 1 };
/// The blue of Home and Work, as on a place of the world.
const spot_blue: Rgba = .{ .red = 0.11, .green = 0.45, .blue = 0.91, .alpha = 1 };
const result_red: Rgba = .{ .red = 0.90, .green = 0.26, .blue = 0.27, .alpha = 1 };
const saved_gold: Rgba = .{ .red = 0.96, .green = 0.62, .blue = 0.04, .alpha = 1 };
const line_blue: Rgba = .{ .red = 0.04, .green = 0.48, .blue = 1.0, .alpha = 1 };
/// The measured line: a colour no map style draws roads, rails or water in.
const line_measure: Rgba = .{ .red = 1.0, .green = 0.33, .blue = 0.10, .alpha = 1 };
/// Ink and gap along the way not taken, in pixels.
const other_dash = [2]f32{ 9, 7 };
/// The way not taken, and a numbered visit.
const line_other: Rgba = .{ .red = 0.47, .green = 0.62, .blue = 0.86, .alpha = 1 };
const stop_fill: Rgba = .{ .red = 0.114, .green = 0.169, .blue = 0.31, .alpha = 1 };
/// Where the trip starts, and where it ends.
const stop_start: Rgba = .{ .red = 0.13, .green = 0.63, .blue = 0.29, .alpha = 1 };
const stop_end: Rgba = .{ .red = 0.85, .green = 0.23, .blue = 0.19, .alpha = 1 };
const line_edge: Rgba = .{ .red = 1, .green = 1, .blue = 1, .alpha = 0.95 };
const line_edge_dark: Rgba = .{ .red = 0.05, .green = 0.07, .blue = 0.10, .alpha = 0.9 };

/// How big the disc of a place of the world is, for drawing, for names and for the pointer.
fn worldRadius(kind: world_mod.Pin.Kind) f32 {
    return switch (kind) {
        .result => 7,
        .saved, .guide => 9,
        .home, .work => 10,
        .open => 11,
    };
}

pub const Marks = struct {
    app: *state.App,
    area: *c.GtkWidget,
    index: u8,
    /// Where a pin being dragged is now: drawn there, and put there when let go.
    carried: ?struct { id: u32, at: ws.LatLon } = null,
    /// Texts set once and kept: shaping a name costs more than drawing it.
    texts: [96]Text = undefined,
    texts_len: usize = 0,
    /// The names this frame, each where it was given room; drawn after the marks.
    plates: [128]Plate = undefined,
    plates_len: usize = 0,
    /// What the user's own marks and their names take of this frame.
    taken: Taken = .{},
    planned: Plan = .{},
    /// The star on a saved world place. Made on first use, dropped with the map.
    star: ?*c.PangoLayout = null,
    /// The symbols of guides, shaped once each.
    badges: [guides_mod.symbols.len]?*c.PangoLayout = @splat(null),

    const Plate = struct { set: Text, box: geo.Rect };
    const Plan = struct {
        m: tools_mod.Measure = .{},
        open_id: ?u32 = null,
        /// The pins that are Home and Work, which wear a house and a case.
        home: ?u32 = null,
        work: ?u32 = null,

        /// The pins that are in a guide, each with the look of the first guide it is in.
        guided: [tools_mod.max_pins]Guided = undefined,
        guided_len: usize = 0,

        const Guided = struct { pin: u32, symbol: u8, colour: u8 };

        fn spot(now: *const Plan, pin: u32) ?guides_mod.Spot {
            if (now.home == pin) return .home;
            if (now.work == pin) return .work;
            return null;
        }

        fn look(now: *const Plan, pin: u32) ?Guided {
            for (now.guided[0..now.guided_len]) |one| if (one.pin == pin) return one;
            return null;
        }
    };

    const Text = struct { key: u64, layout: *c.PangoLayout, w: f32, h: f32 };

    pub fn deinit(self: *Marks) void {
        self.clearPlates();
        self.forget();
        if (self.star) |layout| c.g_object_unref(layout);
        for (self.badges) |badge| if (badge) |layout| c.g_object_unref(layout);
    }

    /// Drops the kept texts: the fonts or the scale changed.
    pub fn forget(self: *Marks) void {
        for (self.texts[0..self.texts_len]) |text| c.g_object_unref(text.layout);
        self.texts_len = 0;
    }

    /// A plate keeps its own hold on its text, so the kept texts can be dropped under it.
    fn clearPlates(self: *Marks) void {
        for (self.plates[0..self.plates_len]) |made| c.g_object_unref(made.set.layout);
        self.plates_len = 0;
    }

    // ---- where things are ----

    pub fn onScreen(self: *const Marks, view: View, at: ws.LatLon) Point {
        const world = self.app.map.world;
        var spot = world.fromLatLon(.{ .lat = at.lat, .lon = at.lon });
        spot.x = world.nearest(view.cam.x, spot.x);
        return view.cam.spotToScreen(view.size, spot);
    }

    pub fn latLon(self: *const Marks, view: View, at: Point) ws.LatLon {
        const found = self.app.map.world.latLon(view.cam.toSpot(view.size, at));
        return .{ .lat = std.math.clamp(found.lat, -85.05, 85.05), .lon = found.lon };
    }

    fn pinAt(self: *const Marks, pin: *const tools_mod.Dropped) ws.LatLon {
        if (self.carried) |carried| if (carried.id == pin.id) return carried.at;
        return .{ .lat = pin.lat, .lon = pin.lon };
    }

    /// What of the user's own is under a point of the view, topmost first.
    pub fn hit(self: *const Marks, view: View, at: Point) ?Hit {
        const tools = &self.app.tools;
        const m = tools.measure.getUntracked() catch return null;
        if (m.on) {
            var i: usize = m.len;
            while (i != 0) {
                i -= 1;
                const on = self.onScreen(view, m.points[i]);
                if (std.math.hypot(on.x - at.x, on.y - at.y) <= point_radius + 5) return .{ .point = @intCast(i) };
            }
        }
        var guard = tools.pins.readUntracked() catch return null;
        defer guard.deinit();
        const pins = guard.value.list.slice();
        var i: usize = pins.len;
        while (i != 0) {
            i -= 1;
            const foot = self.onScreen(view, self.pinAt(&pins[i]));
            // The head, the stem, and a little around both.
            const on_head = std.math.hypot(foot.x - at.x, foot.y - stem - at.y) <= head_radius + 5;
            const on_stem = @abs(foot.x - at.x) <= 5 and at.y <= foot.y + 4 and at.y >= foot.y - stem;
            if (on_head or on_stem) return .{ .dropped = pins[i].id };
        }
        return null;
    }

    /// The world pin under a point of the window, the topmost first.
    pub fn worldPinAt(self: *const Marks, view: View, at: Point) ?world_mod.Pin {
        const marks = self.app.world.pins.getUntracked() catch return null;
        var i: usize = marks.len;
        while (i != 0) {
            i -= 1;
            const pin = marks.items[i];
            const on = self.worldPinOnScreen(view, pin);
            if (std.math.hypot(on.x - at.x, on.y - at.y) <= worldRadius(pin.kind) + 5) return pin;
        }
        return null;
    }

    /// Where on the view the thing that was hit stands: a pin's foot, a point's middle.
    pub fn standing(self: *const Marks, view: View, what: Hit) ?Point {
        const tools = &self.app.tools;
        switch (what) {
            .point => |index| {
                const m = tools.measure.getUntracked() catch return null;
                if (index >= m.len) return null;
                return self.onScreen(view, m.points[index]);
            },
            .dropped => |id| {
                var guard = tools.pins.readUntracked() catch return null;
                defer guard.deinit();
                for (guard.value.list.slice()) |*pin| if (pin.id == id) return self.onScreen(view, self.pinAt(pin));
                return null;
            },
        }
    }

    // ---- places of the world, and the room marks hold ----

    /// The room every mark holds against the map's own names, added after the
    /// `taken` claims already there. How many there are then.
    pub fn claim(self: *const Marks, claims: *[64]names_mod.Claim, taken: usize) usize {
        var n = taken;
        const world = self.app.map.world;
        const marks = self.app.world.pins.getUntracked() catch return n;
        for (marks.list()) |pin| {
            if (n == claims.len) return n;
            const at = world.unit(.{ .x = pin.x, .y = pin.y });
            claims[n] = .{ .u = at.x, .v = at.y, .dy = 0, .half = worldRadius(pin.kind) + 3 };
            n += 1;
        }
        var guard = self.app.tools.pins.readUntracked() catch return n;
        defer guard.deinit();
        for (guard.value.list.slice()) |pin| {
            if (n == claims.len) return n;
            const at = world.unit(world.fromLatLon(.{ .lat = pin.lat, .lon = pin.lon }));
            claims[n] = .{ .u = at.x, .v = at.y, .dy = -stem, .half = head_radius + 4 };
            n += 1;
        }
        // The numbered visits of a trip beyond the bundled map.
        const seq = self.app.trips.sequence.getUntracked() catch return n;
        if (seq.far) for (seq.at[0..seq.len]) |maybe| {
            const here = maybe orelse continue;
            if (n == claims.len) return n;
            const at = world.unit(world.fromLatLon(.{ .lat = here.lat, .lon = here.lon }));
            claims[n] = .{ .u = at.x, .v = at.y, .dy = 0, .half = 14 };
            n += 1;
        };
        return n;
    }

    /// Search results, saved world places and the open card's place: discs
    /// drawn by the GPU, so they cost the same anywhere on the planet. A
    /// result is a red dot, a saved place a gold one with a star, and the
    /// open place is the large one with a white centre.
    pub fn paintWorldPins(self: *Marks, snapshot: *c.GtkSnapshot, view: View) void {
        const marks = self.app.world.pins.getUntracked() catch return;
        for (marks.list()) |pin| {
            const at = self.worldPinOnScreen(view, pin);
            const r = worldRadius(pin.kind);
            if (at.x < -r or at.y < -r or at.x > view.size.w + r or at.y > view.size.h + r) continue;
            const ring: f32 = if (pin.kind == .open) 3 else 2;
            const box: c.graphene_rect_t = .{ .origin = .{ .x = at.x - r, .y = at.y - r }, .size = .{ .width = 2 * r, .height = 2 * r } };
            var round: c.GskRoundedRect = undefined;
            // Home, Work and a guide's place stand as rounded squares, so they
            // are told from results and stars by shape and not by colour alone.
            const corner: f32 = switch (pin.kind) {
                .home, .work, .guide => 4,
                else => r,
            };
            _ = c.gsk_rounded_rect_init_from_rect(&round, &box, corner);
            c.gtk_snapshot_append_outset_shadow(snapshot, &round, &shade, 0, 1, 0.5, 3);
            c.gtk_snapshot_push_rounded_clip(snapshot, &round);
            c.gtk_snapshot_append_color(snapshot, switch (pin.kind) {
                .saved => &saved_gold,
                .home, .work => &spot_blue,
                .guide => &guides_ui.tints[pin.tint % guides_ui.tints.len],
                .result, .open => &result_red,
            }, &box);
            c.gtk_snapshot_pop(snapshot);
            c.gtk_snapshot_append_border(snapshot, &round, &[4]f32{ ring, ring, ring, ring }, &[4]c.GdkRGBA{ white, white, white, white });
            switch (pin.kind) {
                .result => {},
                .home, .work => {
                    const cr = c.gtk_snapshot_append_cairo(snapshot, &box) orelse continue;
                    defer c.cairo_destroy(cr);
                    c.cairo_set_source_rgba(cr, 1, 1, 1, 1);
                    guides_ui.drawSpot(cr, if (pin.kind == .home) .home else .work, at.x, at.y, 0.72);
                },
                .guide => {
                    // Its guide's own symbol, in white on its guide's colour.
                    const which = pin.symbol % self.badges.len;
                    const layout = self.badges[which] orelse made: {
                        const fresh = c.gtk_widget_create_pango_layout(self.area, null) orelse continue;
                        var markup: [96]u8 = undefined;
                        const text = std.fmt.bufPrintSentinel(&markup, "<span size=\"8500\" weight=\"bold\">{s}</span>", .{guides_mod.symbols[which]}, 0) catch continue;
                        c.pango_layout_set_markup(fresh, text.ptr, -1);
                        self.badges[which] = fresh;
                        break :made fresh;
                    };
                    var w: c_int = 0;
                    var h: c_int = 0;
                    c.pango_layout_get_pixel_size(layout, &w, &h);
                    c.gtk_snapshot_save(snapshot);
                    c.gtk_snapshot_translate(snapshot, &c.graphene_point_t{ .x = at.x - @as(f32, @floatFromInt(w)) / 2, .y = at.y - @as(f32, @floatFromInt(h)) / 2 });
                    c.gtk_snapshot_append_layout(snapshot, layout, &white);
                    c.gtk_snapshot_restore(snapshot);
                },
                .open => {
                    const inner: c.graphene_rect_t = .{ .origin = .{ .x = at.x - 3.5, .y = at.y - 3.5 }, .size = .{ .width = 7, .height = 7 } };
                    var dot: c.GskRoundedRect = undefined;
                    _ = c.gsk_rounded_rect_init_from_rect(&dot, &inner, 3.5);
                    c.gtk_snapshot_push_rounded_clip(snapshot, &dot);
                    c.gtk_snapshot_append_color(snapshot, &white, &inner);
                    c.gtk_snapshot_pop(snapshot);
                },
                .saved => {
                    const layout = self.star orelse made: {
                        const fresh = c.gtk_widget_create_pango_layout(self.area, null) orelse continue;
                        c.pango_layout_set_markup(fresh, "<span size=\"8500\" weight=\"bold\">\u{2605}</span>", -1);
                        self.star = fresh;
                        break :made fresh;
                    };
                    var w: c_int = 0;
                    var h: c_int = 0;
                    c.pango_layout_get_pixel_size(layout, &w, &h);
                    c.gtk_snapshot_save(snapshot);
                    c.gtk_snapshot_translate(snapshot, &c.graphene_point_t{ .x = at.x - @as(f32, @floatFromInt(w)) / 2, .y = at.y - @as(f32, @floatFromInt(h)) / 2 });
                    c.gtk_snapshot_append_layout(snapshot, layout, &white);
                    c.gtk_snapshot_restore(snapshot);
                },
            }
        }
    }

    // ---- drawing ----

    fn disc(snapshot: *c.GtkSnapshot, at: Point, r: f32, fill: *const Rgba, ring: f32, ring_color: *const Rgba, shadow: bool) void {
        const box: c.graphene_rect_t = .{ .origin = .{ .x = at.x - r, .y = at.y - r }, .size = .{ .width = 2 * r, .height = 2 * r } };
        var round: c.GskRoundedRect = undefined;
        _ = c.gsk_rounded_rect_init_from_rect(&round, &box, r);
        if (shadow) c.gtk_snapshot_append_outset_shadow(snapshot, &round, &shade, 0, 1, 0.5, 3);
        c.gtk_snapshot_push_rounded_clip(snapshot, &round);
        c.gtk_snapshot_append_color(snapshot, fill, &box);
        c.gtk_snapshot_pop(snapshot);
        if (ring > 0) c.gtk_snapshot_append_border(snapshot, &round, &[4]f32{ ring, ring, ring, ring }, &[4]Rgba{ ring_color.*, ring_color.*, ring_color.*, ring_color.* });
    }

    fn bar(snapshot: *c.GtkSnapshot, x: f32, y: f32, w: f32, h: f32, color: *const Rgba) void {
        const box: c.graphene_rect_t = .{ .origin = .{ .x = x, .y = y }, .size = .{ .width = w, .height = h } };
        c.gtk_snapshot_append_color(snapshot, color, &box);
    }

    /// A text set in the app's font, kept for the frames to come.
    fn shaped(self: *Marks, words: []const u8, bold: bool) ?Text {
        if (words.len == 0) return null;
        var hash = std.hash.Wyhash.init(@intFromBool(bold));
        hash.update(words);
        const key = hash.final();
        for (self.texts[0..self.texts_len]) |kept| if (kept.key == key) return kept;
        if (self.texts_len == self.texts.len) self.forget();
        const layout = c.gtk_widget_create_pango_layout(self.area, null) orelse return null;
        c.pango_layout_set_text(layout, words.ptr, @intCast(words.len));
        const attrs = c.pango_attr_list_new();
        c.pango_attr_list_insert(attrs, c.pango_attr_weight_new(if (bold) c.PANGO_WEIGHT_BOLD else c.PANGO_WEIGHT_SEMIBOLD));
        c.pango_attr_list_insert(attrs, c.pango_attr_size_new_absolute(12 * c.PANGO_SCALE));
        c.pango_layout_set_attributes(layout, attrs);
        c.pango_attr_list_unref(attrs);
        // A long name is cut short here; the whole of it is on the card.
        c.pango_layout_set_width(layout, 170 * c.PANGO_SCALE);
        c.pango_layout_set_ellipsize(layout, c.PANGO_ELLIPSIZE_END);
        c.pango_layout_set_single_paragraph_mode(layout, 1);
        var w: c_int = 0;
        var h: c_int = 0;
        c.pango_layout_get_pixel_size(layout, &w, &h);
        // A name that fits is laid out in no box at all: inside one, right-to-left
        // writing goes to the far edge of it, away from its own plate.
        if (w < 170) c.pango_layout_set_width(layout, -1);
        const made: Text = .{ .key = key, .layout = layout, .w = @floatFromInt(w), .h = @floatFromInt(h) };
        self.texts[self.texts_len] = made;
        self.texts_len += 1;
        return made;
    }

    /// A name on a small plate, so it reads on water, parks, roads and a dark map alike.
    fn plate(snapshot: *c.GtkSnapshot, words: Text, box: geo.Rect, dark: bool) void {
        const paper: Rgba = if (dark) .{ .red = 0.13, .green = 0.14, .blue = 0.16, .alpha = 0.94 } else .{ .red = 1, .green = 1, .blue = 1, .alpha = 0.94 };
        const ink: Rgba = if (dark) .{ .red = 0.96, .green = 0.96, .blue = 0.97, .alpha = 1 } else .{ .red = 0.10, .green = 0.11, .blue = 0.13, .alpha = 1 };
        const edge: Rgba = if (dark) .{ .red = 1, .green = 1, .blue = 1, .alpha = 0.22 } else .{ .red = 0, .green = 0, .blue = 0, .alpha = 0.18 };
        const rect: c.graphene_rect_t = .{ .origin = .{ .x = box.x0, .y = box.y0 }, .size = .{ .width = box.width(), .height = box.height() } };
        var round: c.GskRoundedRect = undefined;
        _ = c.gsk_rounded_rect_init_from_rect(&round, &rect, 6);
        c.gtk_snapshot_push_rounded_clip(snapshot, &round);
        c.gtk_snapshot_append_color(snapshot, &paper, &rect);
        c.gtk_snapshot_pop(snapshot);
        c.gtk_snapshot_append_border(snapshot, &round, &[4]f32{ 1, 1, 1, 1 }, &[4]Rgba{ edge, edge, edge, edge });
        c.gtk_snapshot_save(snapshot);
        c.gtk_snapshot_translate(snapshot, &c.graphene_point_t{ .x = box.x0 + 6, .y = box.y0 + 2 });
        c.gtk_snapshot_append_layout(snapshot, words.layout, &ink);
        c.gtk_snapshot_restore(snapshot);
    }

    /// Rooms taken on this frame: a name is drawn only where nothing else is.
    const Taken = struct {
        rects: [220]geo.Rect = undefined,
        len: usize = 0,

        fn free(taken: *const Taken, box: geo.Rect) bool {
            for (taken.rects[0..taken.len]) |held| if (held.overlaps(box)) return false;
            return true;
        }

        fn take(taken: *Taken, box: geo.Rect) void {
            if (taken.len == taken.rects.len) return;
            taken.rects[taken.len] = box;
            taken.len += 1;
        }
    };

    /// Puts a name beside a mark: to its right, else its left, else under it.
    /// Left out when none of those is free, so names never pile on each other.
    fn name(self: *Marks, view: View, words: []const u8, bold: bool, centre: Point, r: f32) void {
        const taken = &self.taken;
        if (self.plates_len == self.plates.len) return;
        const set = self.shaped(words, bold) orelse return;
        const w = set.w + 12;
        const h = set.h + 4;
        const places = [_]Point{
            .{ .x = centre.x + r + 4, .y = centre.y - h / 2 },
            .{ .x = centre.x - r - 4 - w, .y = centre.y - h / 2 },
            .{ .x = centre.x - w / 2, .y = centre.y + r + 4 },
            .{ .x = centre.x - w / 2, .y = centre.y - r - 4 - h },
        };
        // A name is read whole or not at all: first a side where all of it is in
        // view. Only a mark that is itself off the edge may have its name cut by
        // that edge, so a name does not blink out as its mark slides away.
        const mark_in_view = centre.x >= 0 and centre.y >= 0 and centre.x <= view.size.w and centre.y <= view.size.h;
        for ([_]bool{ true, false }) |whole| for (places) |at| {
            const box: geo.Rect = .{ .x0 = at.x, .y0 = at.y, .x1 = at.x + w, .y1 = at.y + h };
            if (box.x1 < 0 or box.y1 < 0 or box.x0 > view.size.w or box.y0 > view.size.h) continue;
            const inside = box.x0 >= 0 and box.y0 >= 0 and box.x1 <= view.size.w and box.y1 <= view.size.h;
            if (whole and !inside) continue;
            if (!whole and mark_in_view) continue;
            if (!taken.free(box)) continue;
            taken.take(box);
            _ = c.g_object_ref(set.layout);
            self.plates[self.plates_len] = .{ .set = set, .box = box };
            self.plates_len += 1;
            return;
        };
    }

    /// Gives every mark and name of this frame its room, before anything is
    /// drawn. `busy` is room others hold already; what comes back is the room
    /// taken here, for whoever draws names after to keep off.
    pub fn plan(self: *Marks, view: View, busy: []const geo.Rect, units: prefs.Units) []const geo.Rect {
        const tools = &self.app.tools;
        self.clearPlates();
        self.taken = .{};
        self.planned = .{};
        const taken = &self.taken;
        const m = tools.measure.getUntracked() catch tools_mod.Measure{};

        // Marks first take their own room, so no name lands on a mark.
        const world_marks = self.app.world.pins.getUntracked() catch world_mod.Pins{};
        for (world_marks.list()) |mark| {
            const at = self.worldPinOnScreen(view, mark);
            const r = worldRadius(mark.kind);
            taken.take(.{ .x0 = at.x - r, .y0 = at.y - r, .x1 = at.x + r, .y1 = at.y + r });
        }
        var guard = tools.pins.readUntracked() catch return &.{};
        defer guard.deinit();
        const pins = guard.value.list.slice();
        const open_id: ?u32 = if (tools.card.getUntracked() catch null) |card| card.id else null;
        self.planned = .{ .m = m, .open_id = open_id };
        if (self.app.guides.store.readUntracked()) |held| {
            var lib = held;
            defer lib.deinit();
            if (lib.value.home) |ref| if (ref.kind == .pin) {
                self.planned.home = ref.id;
            };
            if (lib.value.work) |ref| if (ref.kind == .pin) {
                self.planned.work = ref.id;
            };
            for (lib.value.list.slice()) |*guide| for (guide.entries.slice()) |*entry| {
                if (entry.ref.kind != .pin or self.planned.look(entry.ref.id) != null) continue;
                if (self.planned.guided_len == self.planned.guided.len) break;
                self.planned.guided[self.planned.guided_len] = .{ .pin = entry.ref.id, .symbol = guide.symbol, .colour = guide.colour };
                self.planned.guided_len += 1;
            };
        } else |_| {}
        for (pins) |*pin| {
            const foot = self.onScreen(view, self.pinAt(pin));
            taken.take(.{ .x0 = foot.x - head_radius - 2, .y0 = foot.y - stem - head_radius - 2, .x1 = foot.x + head_radius + 2, .y1 = foot.y + 2 });
        }
        if (m.on) for (m.list()) |point| {
            const at = self.onScreen(view, point);
            taken.take(.{ .x0 = at.x - point_radius, .y0 = at.y - point_radius, .x1 = at.x + point_radius, .y1 = at.y + point_radius });
        };
        // All of that is this frame's own; the room of others is kept off but not handed back.
        const own = taken.len;
        for (busy) |held| taken.take(held);
        const lent = taken.len - own;

        // Names: the measured lengths, then pins, then the world's marked places.
        if (m.on) self.lengths(view, &m, units);
        for ([_]bool{ true, false }) |open_pass| for (pins) |*pin| {
            const is_open = open_id != null and open_id.? == pin.id;
            if (is_open != open_pass) continue;
            const foot = self.onScreen(view, self.pinAt(pin));
            if (foot.x < -30 or foot.y < -4 or foot.x > view.size.w + 30 or foot.y > view.size.h + stem + 30) continue;
            // Home is called Home on the map, whatever stands there.
            const words: []const u8 = if (self.planned.spot(pin.id)) |spot| switch (spot) {
                .home => "Home",
                .work => "Work",
            } else pin.title();
            self.name(view, words, is_open, .{ .x = foot.x, .y = foot.y - stem }, head_radius + 2);
        };
        self.worldNames(view, world_marks);
        // The lent room goes back out of the list: its last places are filled from the end.
        std.mem.copyForwards(geo.Rect, taken.rects[own .. taken.len - lent], taken.rects[own + lent .. taken.len]);
        taken.len -= lent;
        return taken.rects[0..taken.len];
    }

    /// Everything of the user's own on this map, and the names of the world's
    /// places marked on it, as `plan` placed them.
    pub fn paint(self: *Marks, snapshot: *c.GtkSnapshot, view: View, dark: bool) void {
        const tools = &self.app.tools;
        const m = self.planned.m;
        const open_id = self.planned.open_id;
        if (m.on) self.line(snapshot, view, &m, dark);
        var guard = tools.pins.readUntracked() catch return;
        defer guard.deinit();
        const pins = guard.value.list.slice();

        // The pins, the open one last so it is on top.
        for ([_]bool{ false, true }) |open_pass| for (pins) |*pin| {
            const is_open = open_id != null and open_id.? == pin.id;
            if (is_open != open_pass) continue;
            const foot = self.onScreen(view, self.pinAt(pin));
            if (foot.x < -30 or foot.y < -4 or foot.x > view.size.w + 30 or foot.y > view.size.h + stem + 30) continue;
            const r: f32 = if (is_open) head_radius + 2 else head_radius;
            const head: Point = .{ .x = foot.x, .y = foot.y - stem };
            // The stem, white-edged, down to the exact spot.
            bar(snapshot, foot.x - 2.5, head.y, 5, stem, &white);
            bar(snapshot, foot.x - 1.25, head.y, 2.5, stem, &berry);
            disc(snapshot, foot, 2.5, &berry, 0, &white, false);
            const spot = self.planned.spot(pin.id);
            const look = if (spot == null) self.planned.look(pin.id) else null;
            if (spot != null or look != null) {
                // Home and Work, and a pin in a guide: the pin's stem under a square
                // with the house, the case or the guide's symbol on its colour,
                // the same mark a place of the world wears.
                const side = r + 2;
                const box: c.graphene_rect_t = .{ .origin = .{ .x = head.x - side, .y = head.y - side }, .size = .{ .width = 2 * side, .height = 2 * side } };
                var square: c.GskRoundedRect = undefined;
                _ = c.gsk_rounded_rect_init_from_rect(&square, &box, 4);
                c.gtk_snapshot_append_outset_shadow(snapshot, &square, &shade, 0, 1, 0.5, 3);
                c.gtk_snapshot_push_rounded_clip(snapshot, &square);
                c.gtk_snapshot_append_color(snapshot, if (look) |worn| &guides_ui.tints[worn.colour % guides_ui.tints.len] else &spot_blue, &box);
                c.gtk_snapshot_pop(snapshot);
                c.gtk_snapshot_append_border(snapshot, &square, &[4]f32{ 2, 2, 2, 2 }, &[4]Rgba{ white, white, white, white });
                if (spot) |which| {
                    if (c.gtk_snapshot_append_cairo(snapshot, &box)) |cr| {
                        defer c.cairo_destroy(cr);
                        c.cairo_set_source_rgba(cr, 1, 1, 1, 1);
                        guides_ui.drawSpot(cr, which, head.x, head.y, 0.72);
                    }
                } else if (self.shaped(guides_mod.symbols[look.?.symbol % guides_mod.symbols.len], true)) |sign| {
                    c.gtk_snapshot_save(snapshot);
                    c.gtk_snapshot_translate(snapshot, &c.graphene_point_t{ .x = head.x - sign.w / 2, .y = head.y - sign.h / 2 });
                    c.gtk_snapshot_append_layout(snapshot, sign.layout, &white);
                    c.gtk_snapshot_restore(snapshot);
                }
            } else if (pin.saved) {
                disc(snapshot, head, r, &berry, 2, &white, true);
                disc(snapshot, head, 3, &white, 0, &white, false);
            } else {
                disc(snapshot, head, r, &white, 3, &berry, true);
                disc(snapshot, head, 2.5, &berry, 0, &white, false);
            }
        };

        for (self.plates[0..self.plates_len]) |made| plate(snapshot, made.set, made.box, dark);

        // The point a menu is open at.
        if (tools.menu.getUntracked() catch null) |menu| if (menu.pane == self.index) {
            const at = self.onScreen(view, .{ .lat = menu.lat, .lon = menu.lon });
            const halo: Rgba = .{ .red = 0.04, .green = 0.48, .blue = 1.0, .alpha = 0.22 };
            disc(snapshot, at, 13, &halo, 1.5, &line_blue, false);
            disc(snapshot, at, 4.5, &line_blue, 2, &white, true);
        };
    }

    // ---- a trip beyond the bundled map ----

    /// The trip's line from the routing service and the way not taken under it.
    /// A trip that stays on the bundled map is drawn with that map and not here.
    pub fn paintTrip(self: *Marks, snapshot: *c.GtkSnapshot, view: View, dark: bool) void {
        const trips = &self.app.trips;
        const seq = trips.sequence.getUntracked() catch return;
        if (!seq.far) return;
        const legs = trips.legs.getUntracked() catch return;
        if (legs.source == .service and !legs.none and legs.failure == .none) {
            const value = trips.service.value() catch return;
            var guard = value.readUntracked() catch return;
            defer guard.deinit();
            if (guard.value.*) |*outcome| switch (outcome.*) {
                .ok => |*found| {
                    // The route before, kept while the new one is on its way, is washed out.
                    const strength: f32 = if (legs.stale) 0.45 else 1;
                    if (found.alternate != null) self.way(snapshot, view, found.choice(!legs.alternate), false, strength, dark);
                    const chosen = found.choice(legs.alternate);
                    self.way(snapshot, view, chosen, true, strength, dark);
                    // The line runs on roads; a visit can stand off them. A dotted
                    // piece joins each end to its visit, so the line is never left hanging.
                    var told = false;
                    for (found.gaps[0..found.seq.len], found.seq.at[0..found.seq.len]) |gap, visit| if (gap) |known| {
                        told = true;
                        self.lastStretch(snapshot, view, known.road, visit, strength);
                    };
                    // The service did not say where it joined the road: the ends of the line are where.
                    if (!told and chosen.line.len != 0 and found.seq.len >= 2) {
                        self.lastStretch(snapshot, view, chosen.line[0], found.seq.at[0], strength);
                        self.lastStretch(snapshot, view, chosen.line[chosen.line.len - 1], found.seq.at[found.seq.len - 1], strength);
                    }
                },
                .err => {},
            };
        }
        self.walked(snapshot, view);
    }

    /// The simulated GPS trail along a route beyond the bundled map: where
    /// "you" have been so far, and a dot where you are. Over the route, under the visits.
    fn walked(self: *Marks, snapshot: *c.GtkSnapshot, view: View) void {
        const spots = self.app.trail.spots.items;
        if (spots.len == 0) return;
        const world = self.app.map.world;
        const last = spots[spots.len - 1];
        // The whole trail is moved round the planet together, to the copy of its head nearest the view.
        const shift = world.nearest(view.cam.x, last.x) - last.x;
        const teal: Rgba = .{ .red = 0.047, .green = 0.604, .blue = 0.651, .alpha = 0.95 };
        if (spots.len > 1) {
            const builder = c.gsk_path_builder_new();
            var pen: ?Point = null;
            for (spots) |spot| {
                const at = self.inView(view, spot, shift);
                if (pen) |before| {
                    // A step shorter than a pixel waits for the next point.
                    if (@abs(at.x - before.x) + @abs(at.y - before.y) < 1) continue;
                    c.gsk_path_builder_line_to(builder, at.x, at.y);
                } else c.gsk_path_builder_move_to(builder, at.x, at.y);
                pen = at;
            }
            const path = c.gsk_path_builder_free_to_path(builder);
            defer c.gsk_path_unref(path);
            const stroke = c.gsk_stroke_new(3.5);
            defer c.gsk_stroke_free(stroke);
            c.gsk_stroke_set_line_join(stroke, c.GSK_LINE_JOIN_ROUND);
            c.gsk_stroke_set_line_cap(stroke, c.GSK_LINE_CAP_ROUND);
            c.gtk_snapshot_append_stroke(snapshot, path, stroke, &teal);
        }
        const head = self.inView(view, last, shift);
        if (head.x < -20 or head.y < -20 or head.x > view.size.w + 20 or head.y > view.size.h + 20) return;
        var halo = teal;
        halo.alpha = 0.2;
        disc(snapshot, head, 15, &halo, 0, &white, false);
        disc(snapshot, head, 8, &white, 0, &white, true);
        disc(snapshot, head, 5.5, &teal, 0, &white, false);
    }

    /// The trip's numbered visits and the turn chosen in the list. Drawn after
    /// every other mark, so a search result or its name never hides where the trip goes.
    pub fn paintStops(self: *Marks, snapshot: *c.GtkSnapshot, view: View) void {
        const trips = &self.app.trips;
        const seq = trips.sequence.getUntracked() catch return;
        if (!seq.far) return self.nearStops(snapshot, view, &seq);
        if (trips.turn.getUntracked() catch null) |turn| switch (turn.at) {
            // A turn on the bundled map is lit in the list; the map there is drawn by other hands.
            .local => {},
            .spot => |corner| self.turnRing(snapshot, view, corner),
        };
        const inspected = trips.inspected.getUntracked() catch null;
        for (seq.at[0..seq.len], seq.id[0..seq.len], 0..) |maybe, id, i| {
            const here = maybe orelse continue;
            var at = self.onScreen(view, .{ .lat = here.lat, .lon = here.lon });
            // A second visit to the same spot stands beside the first, so both numbers show.
            for (seq.at[0..i]) |before| {
                if (before) |earlier| if (@abs(earlier.lat - here.lat) < 1e-6 and @abs(earlier.lon - here.lon) < 1e-6) {
                    at.x += 20;
                };
            }
            if (at.x < -20 or at.y < -20 or at.x > view.size.w + 20 or at.y > view.size.h + 20) continue;
            const chosen = inspected != null and inspected.? == id;
            const role = if (seq.len >= 2 and i == 0) &stop_start else if (seq.len >= 2 and i + 1 == seq.len) &stop_end else &stop_fill;
            self.numbered(snapshot, at, i + 1, if (chosen) &line_blue else role);
        }
    }

    fn numbered(self: *Marks, snapshot: *c.GtkSnapshot, at: Point, n: usize, fill: *const Rgba) void {
        disc(snapshot, at, 11, fill, 2, &white, true);
        var buf: [4]u8 = undefined;
        const number = self.shaped(std.fmt.bufPrint(&buf, "{d}", .{n}) catch return, true) orelse return;
        c.gtk_snapshot_save(snapshot);
        c.gtk_snapshot_translate(snapshot, &c.graphene_point_t{ .x = at.x - number.w / 2, .y = at.y - number.h / 2 });
        c.gtk_snapshot_append_layout(snapshot, number.layout, &white);
        c.gtk_snapshot_restore(snapshot);
    }

    /// The numbers of a trip inside the bundled map, over every other mark:
    /// a visit that is also Home, a star, a guide's place or a pin still
    /// shows its number. They stand where the map under them draws them:
    /// beside a place, which has a badge of its own, and on a bare point.
    fn nearStops(self: *Marks, snapshot: *c.GtkSnapshot, view: View, seq: *const trip.Sequence) void {
        const map = self.app.map;
        const inspected = self.app.trips.inspected.getUntracked() catch null;
        for (seq.place[0..seq.len], seq.at[0..seq.len], seq.id[0..seq.len], 0..) |maybe, spot, id, i| {
            var at: Point = undefined;
            if (maybe) |place| {
                var earlier: f32 = 0;
                for (seq.place[0..i]) |before| {
                    if (before == place) earlier += 1;
                }
                const on = view.cam.toScreen(view.size, map.places[place].at);
                at = .{ .x = on.x + 11 + earlier * 19, .y = on.y - 12 };
            } else {
                const here = spot orelse continue;
                at = self.onScreen(view, .{ .lat = here.lat, .lon = here.lon });
            }
            if (at.x < -20 or at.y < -20 or at.x > view.size.w + 20 or at.y > view.size.h + 20) continue;
            const chosen = inspected != null and inspected.? == id;
            const role = if (seq.len >= 2 and i == 0) &stop_start else if (seq.len >= 2 and i + 1 == seq.len) &stop_end else &stop_fill;
            self.numbered(snapshot, at, i + 1, if (chosen) &line_blue else role);
        }
    }

    /// The turn chosen in the list.
    fn turnRing(self: *Marks, snapshot: *c.GtkSnapshot, view: View, corner: geo.World.Spot) void {
        const world = self.app.map.world;
        const at = view.cam.spotToScreen(view.size, .{ .x = world.nearest(view.cam.x, corner.x), .y = corner.y });
        const halo: Rgba = .{ .red = 0.04, .green = 0.48, .blue = 1.0, .alpha = 0.25 };
        disc(snapshot, at, 15, &halo, 2, &line_blue, false);
        disc(snapshot, at, 5, &white, 2.5, &line_blue, true);
    }

    /// From where the road ends to where the visit stands, dotted: this part is not a road.
    fn lastStretch(self: *Marks, snapshot: *c.GtkSnapshot, view: View, end: geo.World.Spot, visit: ?trip.Spot, strength: f32) void {
        const here = visit orelse return;
        const to = self.onScreen(view, .{ .lat = here.lat, .lon = here.lon });
        const world = self.app.map.world;
        const from = view.cam.spotToScreen(view.size, .{ .x = world.nearest(view.cam.x, end.x), .y = end.y });
        // Only a short walk from the road: the service joins a visit to a road within a kilometre of it.
        const road = world.latLon(end);
        if (tools_mod.between(.{ .lat = road.lat, .lon = road.lon }, .{ .lat = here.lat, .lon = here.lon }) > 1500) return;
        if (@abs(to.x - from.x) + @abs(to.y - from.y) < 6) return;
        const builder = c.gsk_path_builder_new();
        c.gsk_path_builder_move_to(builder, from.x, from.y);
        c.gsk_path_builder_line_to(builder, to.x, to.y);
        const path = c.gsk_path_builder_free_to_path(builder);
        defer c.gsk_path_unref(path);
        const dots = c.gsk_stroke_new(3.5);
        defer c.gsk_stroke_free(dots);
        c.gsk_stroke_set_line_cap(dots, c.GSK_LINE_CAP_ROUND);
        c.gsk_stroke_set_dash(dots, &[2]f32{ 0.1, 7 }, 2);
        var ink = line_blue;
        ink.alpha *= strength;
        c.gtk_snapshot_append_stroke(snapshot, path, dots, &ink);
    }

    /// One way to make the trip, as a line on the map.
    fn way(self: *Marks, snapshot: *c.GtkSnapshot, view: View, choice: *const far.Choice, chosen: bool, strength: f32, dark: bool) void {
        const path = self.wayPath(view, choice) orelse return;
        defer c.gsk_path_unref(path);
        var edge = if (dark) line_edge_dark else line_edge;
        var ink = if (chosen) line_blue else line_other;
        edge.alpha *= strength;
        ink.alpha *= strength;
        const wide = c.gsk_stroke_new(if (chosen) 8 else 6);
        defer c.gsk_stroke_free(wide);
        const thin = c.gsk_stroke_new(if (chosen) 5 else 3.5);
        defer c.gsk_stroke_free(thin);
        for ([_]*c.GskStroke{ wide.?, thin.? }) |stroke| {
            c.gsk_stroke_set_line_join(stroke, c.GSK_LINE_JOIN_ROUND);
            c.gsk_stroke_set_line_cap(stroke, c.GSK_LINE_CAP_ROUND);
        }
        c.gtk_snapshot_append_stroke(snapshot, path, wide, &edge);
        // The way not taken is broken into dashes, so it is told from the one taken, and
        // from a railway line on the transit map, by its shape and not by its colour alone.
        if (!chosen) c.gsk_stroke_set_dash(thin, &other_dash, other_dash.len);
        c.gtk_snapshot_append_stroke(snapshot, path, thin, &ink);
    }

    /// The part of a line that is in view, as a path in view units. Points
    /// closer than a pixel are left out, and what is far outside is cut off,
    /// so a road across a continent costs what its picture costs.
    fn wayPath(self: *const Marks, view: View, choice: *const far.Choice) ?*c.GskPath {
        const points = choice.line;
        if (points.len < 2) return null;
        const world = self.app.map.world;
        const zoom: f64 = view.cam.zoom;
        const mid = (choice.x0 + choice.x1) / 2;
        const shift = world.nearest(view.cam.x, mid) - mid;
        const margin = 40;
        const half_w = (view.size.w / 2 + margin) / zoom;
        const half_h = (view.size.h / 2 + margin) / zoom;
        // The room in view, in the line's own units.
        const room: Room = .{ .x0 = view.cam.x - shift - half_w, .y0 = view.cam.y - half_h, .x1 = view.cam.x - shift + half_w, .y1 = view.cam.y + half_h };
        if (choice.x1 < room.x0 or choice.x0 > room.x1 or choice.y1 < room.y0 or choice.y0 > room.y1) return null;
        const builder = c.gsk_path_builder_new();
        var any = false;
        // Where the path's pen is, or nowhere after a piece that was out of view.
        var pen: ?Point = null;
        for (points[0 .. points.len - 1], points[1..]) |a, b| {
            const piece = room.clip(a, b) orelse {
                pen = null;
                continue;
            };
            const from = self.inView(view, piece[0], shift);
            const to = self.inView(view, piece[1], shift);
            if (pen) |last| {
                // Carrying on: a step shorter than a pixel waits for the next point.
                if (@abs(to.x - last.x) + @abs(to.y - last.y) < 1) continue;
                if (@abs(from.x - last.x) + @abs(from.y - last.y) > 1.5) c.gsk_path_builder_move_to(builder, from.x, from.y);
            } else c.gsk_path_builder_move_to(builder, from.x, from.y);
            c.gsk_path_builder_line_to(builder, to.x, to.y);
            pen = to;
            any = true;
        }
        const path = c.gsk_path_builder_free_to_path(builder);
        if (!any) {
            c.gsk_path_unref(path);
            return null;
        }
        return path;
    }

    fn inView(_: *const Marks, view: View, at: geo.World.Spot, shift: f64) Point {
        return view.cam.spotToScreen(view.size, .{ .x = at.x + shift, .y = at.y });
    }

    /// Which of the trip's two ways is under a point of the view: the one not
    /// chosen, when the point is on it and not on the chosen one.
    pub fn otherWayAt(self: *const Marks, view: View, at: Point) ?bool {
        const trips = &self.app.trips;
        const legs = trips.legs.getUntracked() catch return null;
        if (legs.source != .service or legs.none or legs.stale or !legs.has_alternate) return null;
        const value = trips.service.value() catch return null;
        var guard = value.readUntracked() catch return null;
        defer guard.deinit();
        const found = if (guard.value.*) |*outcome| switch (outcome.*) {
            .ok => |*landed| landed,
            .err => return null,
        } else return null;
        const world = self.app.map.world;
        const spot = view.cam.toSpot(view.size, at);
        const reach = 9 / @as(f64, view.cam.zoom);
        if (far.distanceToLine(world, found.choice(legs.alternate).line, spot) <= reach) return null;
        if (far.distanceToLine(world, found.choice(!legs.alternate).line, spot) > reach) return null;
        return !legs.alternate;
    }

    fn worldPinOnScreen(self: *const Marks, view: View, mark: world_mod.Pin) Point {
        const x = self.app.map.world.nearest(view.cam.x, mark.x);
        return view.cam.spotToScreen(view.size, .{ .x = x, .y = mark.y });
    }

    /// Names beside the world's marked places: the open one, the saved ones,
    /// then results in the order of the list.
    fn worldNames(self: *Marks, view: View, marks: world_mod.Pins) void {
        const world = &self.app.world;
        const rows = world.rows.getUntracked() catch world_mod.Found{};
        const card = world.card.getUntracked() catch null;
        var book = world.book.readUntracked() catch return;
        defer book.deinit();
        const saved = book.value.saved.slice();
        for ([_]world_mod.Pin.Kind{ .open, .home, .work, .saved, .guide, .result }) |kind| for (marks.list()) |mark| {
            if (mark.kind != kind) continue;
            const at = self.worldPinOnScreen(view, mark);
            if (at.x < -20 or at.y < -20 or at.x > view.size.w + 20 or at.y > view.size.h + 20) continue;
            const words: []const u8 = switch (kind) {
                .open => if (card) |open| open.place.name.text() else "",
                // A place of the bundled map is named by that map already: one name, not two.
                .saved, .guide, .home, .work => if (mark.index >= saved.len or world_mod.World.bundled(self.app.map, &saved[mark.index].place) != null) "" else switch (kind) {
                    // Home is called Home on the map, whatever stands there.
                    .home => "Home",
                    .work => "Work",
                    else => saved[mark.index].place.name.text(),
                },
                .result => if (mark.index < rows.len) rows.items[mark.index].name.text() else "",
            };
            self.name(view, words, kind == .open, at, worldRadius(kind) + 1);
        };
    }

    /// How many straight pieces a leg is drawn in: enough that it bends as the globe does.
    fn pieces(a: ws.LatLon, b: ws.LatLon) usize {
        const degrees = tools_mod.between(a, b) / 111_195.0;
        return @intFromFloat(std.math.clamp(@ceil(degrees * 1.5), 1, 96));
    }

    /// The measured line, each leg the shortest way over the globe, and a
    /// dashed leg from the last point to the pointer.
    fn line(self: *Marks, snapshot: *c.GtkSnapshot, view: View, m: *const tools_mod.Measure, dark: bool) void {
        const world = self.app.map.world;
        const pointer: ?Point = blk: {
            const pane = (self.app.panes[self.index].getUntracked() catch null) orelse break :blk null;
            if (pane.dragging.getUntracked() catch false) break :blk null;
            break :blk pane.pointer.getUntracked() catch null;
        };
        const edge = if (dark) &line_edge_dark else &line_edge;
        const span: f32 = @floatCast(world.width() * view.cam.zoom);
        // Drawn on each copy of the planet that can be in view.
        const copies: [3]f32 = .{ 0, -span, span };
        const shown: usize = if (span > view.size.w * 4) 1 else 3;

        if (m.len >= 2) {
            const builder = c.gsk_path_builder_new();
            var last_x: f64 = undefined;
            for (m.list(), 0..) |point, i| {
                if (i == 0) {
                    var spot = world.fromLatLon(.{ .lat = point.lat, .lon = point.lon });
                    spot.x = world.nearest(view.cam.x, spot.x);
                    last_x = spot.x;
                    const at = view.cam.spotToScreen(view.size, spot);
                    c.gsk_path_builder_move_to(builder, at.x, at.y);
                    continue;
                }
                const from = m.points[i - 1];
                const n = pieces(from, point);
                for (1..n + 1) |step| {
                    const on = if (step == n) point else tools_mod.along(from, point, @as(f64, @floatFromInt(step)) / @as(f64, @floatFromInt(n)));
                    var spot = world.fromLatLon(.{ .lat = on.lat, .lon = on.lon });
                    // Each piece carries on from the one before, so the line never jumps round the planet.
                    spot.x = world.nearest(last_x, spot.x);
                    last_x = spot.x;
                    const at = view.cam.spotToScreen(view.size, spot);
                    c.gsk_path_builder_line_to(builder, at.x, at.y);
                }
            }
            const path = c.gsk_path_builder_free_to_path(builder);
            defer c.gsk_path_unref(path);
            const wide = c.gsk_stroke_new(6.5);
            defer c.gsk_stroke_free(wide);
            c.gsk_stroke_set_line_join(wide, c.GSK_LINE_JOIN_ROUND);
            c.gsk_stroke_set_line_cap(wide, c.GSK_LINE_CAP_ROUND);
            const thin = c.gsk_stroke_new(3.5);
            defer c.gsk_stroke_free(thin);
            c.gsk_stroke_set_line_join(thin, c.GSK_LINE_JOIN_ROUND);
            c.gsk_stroke_set_line_cap(thin, c.GSK_LINE_CAP_ROUND);
            for (copies[0..shown]) |dx| {
                c.gtk_snapshot_save(snapshot);
                c.gtk_snapshot_translate(snapshot, &c.graphene_point_t{ .x = dx, .y = 0 });
                c.gtk_snapshot_append_stroke(snapshot, path, wide, edge);
                c.gtk_snapshot_append_stroke(snapshot, path, thin, &line_measure);
                c.gtk_snapshot_restore(snapshot);
            }
        }

        // To the pointer: where the next click would take the line.
        if (pointer) |to| if (m.len >= 1 and m.len < tools_mod.max_points) {
            const from = m.points[m.len - 1];
            const target = self.latLon(view, to);
            const builder = c.gsk_path_builder_new();
            var spot = world.fromLatLon(.{ .lat = target.lat, .lon = target.lon });
            // From the pointer back to the point, so the pointer's end is under the pointer.
            spot.x = view.cam.toSpot(view.size, to).x;
            var last_x = spot.x;
            c.gsk_path_builder_move_to(builder, to.x, to.y);
            const n = pieces(target, from);
            for (1..n + 1) |step| {
                const on = if (step == n) from else tools_mod.along(target, from, @as(f64, @floatFromInt(step)) / @as(f64, @floatFromInt(n)));
                var next = world.fromLatLon(.{ .lat = on.lat, .lon = on.lon });
                next.x = world.nearest(last_x, next.x);
                last_x = next.x;
                const at = view.cam.spotToScreen(view.size, next);
                c.gsk_path_builder_line_to(builder, at.x, at.y);
            }
            const path = c.gsk_path_builder_free_to_path(builder);
            defer c.gsk_path_unref(path);
            const wide = c.gsk_stroke_new(5.5);
            defer c.gsk_stroke_free(wide);
            const dashed = c.gsk_stroke_new(2.5);
            defer c.gsk_stroke_free(dashed);
            c.gsk_stroke_set_dash(dashed, &[2]f32{ 7, 5 }, 2);
            c.gtk_snapshot_append_stroke(snapshot, path, wide, edge);
            c.gtk_snapshot_append_stroke(snapshot, path, dashed, &line_measure);
        };

        for (m.list(), 0..) |point, i| {
            const at = self.onScreen(view, point);
            for (copies[0..shown]) |dx| {
                const here: Point = .{ .x = at.x + dx, .y = at.y };
                if (here.x < -20 or here.x > view.size.w + 20) continue;
                // The last point is the one the next leg starts from: it is filled.
                if (i + 1 == m.len) disc(snapshot, here, point_radius, &line_measure, 2.5, &white, true) else disc(snapshot, here, point_radius, &white, 2.5, &line_measure, true);
            }
        }
    }

    /// Each leg's length at its middle, the running total at each point after
    /// the first, and the length to the pointer beside it.
    fn lengths(self: *Marks, view: View, m: *const tools_mod.Measure, units: prefs.Units) void {
        var buf: [48]u8 = undefined;
        var sum: f64 = 0;
        // Totals first: where there is room for only one, the total is the one to keep.
        for (1..@max(1, m.len)) |i| {
            sum += m.leg(i);
            if (i + 1 != m.len) continue;
            var whole: [64]u8 = undefined;
            const words = std.fmt.bufPrint(&whole, "Total {s}", .{tools_mod.length(&buf, sum, units)}) catch continue;
            self.name(view, words, true, self.onScreen(view, m.points[i]), point_radius + 2);
        }
        if (m.len > 2) for (1..m.len) |i| {
            const mid = tools_mod.along(m.points[i - 1], m.points[i], 0.5);
            self.name(view, tools_mod.length(&buf, m.leg(i), units), false, self.onScreen(view, mid), 3);
        };
        const pane = (self.app.panes[self.index].getUntracked() catch null) orelse return;
        if (pane.dragging.getUntracked() catch false) return;
        const to = (pane.pointer.getUntracked() catch null) orelse return;
        if (m.len == 0 or m.len == tools_mod.max_points) return;
        // Still on the point just set: "+0 m" says nothing until the pointer has left it.
        const last = self.onScreen(view, m.points[m.len - 1]);
        if (std.math.hypot(last.x - to.x, last.y - to.y) < point_radius + 6) return;
        const next = tools_mod.between(m.points[m.len - 1], self.latLon(view, to));
        var words_buf: [80]u8 = undefined;
        const words = if (m.len >= 2)
            std.fmt.bufPrint(&words_buf, "+{s}", .{tools_mod.length(&buf, next, units)}) catch return
        else
            tools_mod.length(&buf, next, units);
        self.name(view, words, false, .{ .x = to.x + 6, .y = to.y + 14 }, 8);
    }
};

/// A box in the map's own units, and the part of a straight piece inside it.
pub const Room = struct {
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,

    const Spot = geo.World.Spot;

    pub fn clip(room: Room, a: Spot, b: Spot) ?[2]Spot {
        var enter: f64 = 0;
        var leave: f64 = 1;
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        const edges = [4][2]f64{ .{ -dx, a.x - room.x0 }, .{ dx, room.x1 - a.x }, .{ -dy, a.y - room.y0 }, .{ dy, room.y1 - a.y } };
        for (edges) |edge| {
            if (edge[0] == 0) {
                if (edge[1] < 0) return null;
                continue;
            }
            const at = edge[1] / edge[0];
            if (edge[0] < 0) enter = @max(enter, at) else leave = @min(leave, at);
            if (enter > leave) return null;
        }
        return .{ .{ .x = a.x + dx * enter, .y = a.y + dy * enter }, .{ .x = a.x + dx * leave, .y = a.y + dy * leave } };
    }
};

test "a piece of a line is cut to the room in view" {
    const t = std.testing;
    const room: Room = .{ .x0 = 0, .y0 = 0, .x1 = 10, .y1 = 10 };
    // Wholly inside: as it is.
    try t.expectEqual([2]Room.Spot{ .{ .x = 1, .y = 1 }, .{ .x = 9, .y = 2 } }, room.clip(.{ .x = 1, .y = 1 }, .{ .x = 9, .y = 2 }).?);
    // Through: cut at both walls.
    const cut = room.clip(.{ .x = -10, .y = 5 }, .{ .x = 30, .y = 5 }).?;
    try t.expectApproxEqAbs(0, cut[0].x, 1e-9);
    try t.expectApproxEqAbs(10, cut[1].x, 1e-9);
    // Past it: nothing.
    try t.expectEqual(null, room.clip(.{ .x = -5, .y = -5 }, .{ .x = 20, .y = -1 }));
    try t.expectEqual(null, room.clip(.{ .x = 11, .y = 0 }, .{ .x = 11, .y = 10 }));
}
