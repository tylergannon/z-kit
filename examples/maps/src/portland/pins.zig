//! Decides how each place pin is drawn at a camera, without touching Cairo, so
//! drawing and pointer hit-testing always agree.
//!
//! With hundreds of places, not all can be badges. Importance decides who claims
//! room first: the selected place, saved places, then places by `rank`. How deep
//! into the ranks the map goes depends on zoom. A search or category filter lifts
//! that limit, because then every match is something the user asked to see.
const std = @import("std");
const geo = @import("../geo.zig");
const mapdata = @import("mapdata.zig");
const Point = geo.Point;
const PlaceSet = mapdata.PlaceSet;
const PlaceIndex = mapdata.PlaceIndex;

pub const Kind = enum(u8) { hidden, dot, badge, balloon };

pub const badge_radius: f32 = 11;
pub const dot_radius: f32 = 4;
pub const balloon_radius: f32 = 16;
/// The balloon floats this far above the place so its tail points at it.
pub const balloon_lift: f32 = 30;

pub const View = struct {
    map: *const mapdata.Map,
    cam: geo.Camera,
    size: geo.Size,
    shown: PlaceSet,
    /// A search or category filter is active: every match may be a badge.
    focused: bool = false,
    /// The transit look is on: from the neighbourhood view in, every stop is
    /// something the user came to see, as a search's matches are.
    riding: bool = false,
    selected: ?PlaceIndex = null,
    hovered: ?PlaceIndex = null,
    saved: PlaceSet = .empty,
    /// Places with a visit in the trip.
    in_trip: PlaceSet = .empty,
};

/// The deepest rank drawn as a badge at a zoom, and whether the places that
/// found no room for one still show as bare dots. Dots without names are noise
/// until the map is close enough to tell them apart (about level 17).
fn depth(zoom: f32) struct { badge: u8, dots: bool } {
    if (zoom < 0.75) return .{ .badge = 0, .dots = false };
    if (zoom < 1.4) return .{ .badge = 1, .dots = false };
    if (zoom < 2.4) return .{ .badge = 2, .dots = false };
    return .{ .badge = 3, .dots = true };
}

/// The most badges a plain view shows: a map names a few places well, not all of them.
pub const max_badges = 25;

pub const Layout = struct {
    kind: [mapdata.max_places]Kind = @splat(.hidden),
    at: [mapdata.max_places]Point = undefined,
    /// Places drawn large so far, for spacing tests.
    large: [mapdata.max_places]PlaceIndex = undefined,
    large_len: usize = 0,

    pub fn compute(view: View) Layout {
        var out: Layout = .{};
        const places = view.map.places;
        const limit = depth(view.cam.zoom);
        const screen: geo.Rect = .{ .x0 = -40, .y0 = -40, .x1 = view.size.w + 40, .y1 = view.size.h + 60 };
        // First pass: who is on screen at all, as a dot.
        var may_badge: PlaceSet = .empty;
        var keep: PlaceSet = .empty;
        var badges: usize = 0;
        const stops = view.riding and view.map.world.level(view.cam.zoom) >= 15;
        for (places, 0..) |place, i| {
            out.at[i] = view.cam.toScreen(view.size, place.at);
            // Your own places stay on the map whatever the search and chips say:
            // you are usually choosing something else near them.
            const mine = view.saved.isSet(i) or view.in_trip.isSet(i) or (view.selected != null and view.selected.? == i);
            if (!(view.shown.isSet(i) or mine) or !screen.contains(out.at[i])) continue;
            const kept = mine or view.focused or (stops and place.category == .transit);
            if (kept) keep.set(i);
            if (kept or place.rank <= limit.badge) {
                out.kind[i] = .dot;
                may_badge.set(i);
            }
        }
        if (view.selected) |s| if (s < places.len and screen.contains(out.at[s])) {
            out.kind[s] = .balloon;
            out.claim(s);
        };
        // Saved places claim room first, then each rank in turn, in a fixed order, so
        // panning never reshuffles pins.
        for (0..5) |pass| {
            for (places, 0..) |place, i| {
                if (out.kind[i] != .dot or !may_badge.isSet(i)) continue;
                const saved = view.saved.isSet(i) or view.in_trip.isSet(i);
                if (if (pass == 0) !saved else (saved or place.rank != pass - 1)) continue;
                if (!keep.isSet(i) and badges >= max_badges) continue;
                if (out.roomFor(i)) {
                    out.kind[i] = .badge;
                    out.claim(@intCast(i));
                    if (!keep.isSet(i)) badges += 1;
                }
            }
        }
        // What found no room: a dot close in, nothing further out. The user's own
        // places and the matches of a search always stay.
        if (!limit.dots) for (&out.kind, 0..) |*kind, i| {
            if (kind.* == .dot and !keep.isSet(i)) kind.* = .hidden;
        };
        if (view.hovered) |h| if (h < places.len and out.kind[h] == .dot) {
            out.kind[h] = .badge;
        };
        return out;
    }

    fn claim(out: *Layout, i: PlaceIndex) void {
        out.large[out.large_len] = i;
        out.large_len += 1;
    }

    fn roomFor(out: *const Layout, i: usize) bool {
        const p = out.at[i];
        for (out.large[0..out.large_len]) |j| {
            const q = out.at[j];
            const clear: f32 = if (out.kind[j] == .balloon) badge_radius + 6 else badge_radius * 2 + 3;
            if (@abs(p.x - q.x) < clear and @abs(p.y - q.y) < clear and std.math.hypot(p.x - q.x, p.y - q.y) < clear) return false;
        }
        return true;
    }

    /// The place under a pointer position, preferring whatever is drawn on top.
    pub fn hit(out: *const Layout, pointer: Point) ?PlaceIndex {
        var best: ?PlaceIndex = null;
        var best_score: f32 = std.math.floatMax(f32);
        for (out.kind, 0..) |kind, i| {
            if (kind == .hidden) continue;
            const p = out.at[i];
            if (@abs(pointer.x - p.x) > 40 or @abs(pointer.y - p.y) > 60) continue;
            const d = std.math.hypot(pointer.x - p.x, pointer.y - p.y);
            const score: f32 = switch (kind) {
                .hidden => continue,
                .dot => if (d <= dot_radius + 5) d + 20 else continue,
                .badge => if (d <= badge_radius + 3) d else continue,
                .balloon => blk: {
                    const up = std.math.hypot(pointer.x - p.x, pointer.y - (p.y - balloon_lift));
                    if (up <= balloon_radius + 2 or d <= 8) break :blk -1;
                    continue;
                },
            };
            if (score < best_score) {
                best_score = score;
                best = @intCast(i);
            }
        }
        return best;
    }
};

test "far out only the best-known places are badges, and a filter lifts that" {
    var map = try mapdata.Map.load(std.testing.allocator, mapdata.Map.embedded);
    defer map.deinit();
    const size: geo.Size = .{ .w = 960, .h = 760 };
    var view: View = .{ .map = &map, .cam = .{ .x = 0, .y = 0, .zoom = 0.6 }, .size = size, .shown = .full };
    const far: Layout = .compute(view);
    var minor_badges: usize = 0;
    var shown: usize = 0;
    for (map.places, 0..) |place, i| {
        if (far.kind[i] != .hidden) shown += 1;
        if (far.kind[i] == .badge and place.rank > 0) minor_badges += 1;
    }
    try std.testing.expectEqual(0, minor_badges);
    try std.testing.expect(shown > 20 and shown < map.places.len);

    // Only shops, as a category filter would leave them: now every one may show.
    view.focused = true;
    view.shown = .empty;
    var wanted: usize = 0;
    for (map.places, 0..) |place, i| if (place.category == .shops) {
        view.shown.set(i);
        if ((geo.Rect{ .x0 = 0, .y0 = 0, .x1 = size.w, .y1 = size.h }).contains(view.cam.toScreen(size, place.at))) wanted += 1;
    };
    const filtered: Layout = .compute(view);
    var drawn: usize = 0;
    for (map.places, 0..) |_, i| if (filtered.kind[i] != .hidden) {
        drawn += 1;
    };
    try std.testing.expect(drawn >= wanted and wanted > 100);
}

test "in the transit look every stop in view is on the map from the neighbourhood view in, and not from further out" {
    var map = try mapdata.Map.load(std.testing.allocator, mapdata.Map.embedded);
    defer map.deinit();
    const size: geo.Size = .{ .w = 960, .h = 760 };
    const on_screen: geo.Rect = .{ .x0 = 0, .y0 = 0, .x1 = size.w, .y1 = size.h };
    const Count = struct {
        fn stops(view: View) [2]usize {
            const layout: Layout = .compute(view);
            var there: usize = 0;
            var drawn: usize = 0;
            for (view.map.places, 0..) |place, i| {
                if (place.category != .transit or !on_screen.contains(view.cam.toScreen(view.size, place.at))) continue;
                there += 1;
                if (layout.kind[i] != .hidden) drawn += 1;
            }
            return .{ there, drawn };
        }
    };
    var view: View = .{ .map = &map, .cam = .{ .x = 0, .y = 0, .zoom = map.world.zoomOf(16) }, .size = size, .shown = .full };
    const plain = Count.stops(view);
    view.riding = true;
    const riding = Count.stops(view);
    // Downtown has stops in view, the plain map leaves most of them out, the transit look none.
    try std.testing.expect(riding[0] >= 5);
    try std.testing.expectEqual(riding[0], riding[1]);
    try std.testing.expect(plain[1] < riding[1]);
    // Further out than the neighbourhood view the look asks for nothing more than the plain map.
    view.cam.zoom = map.world.zoomOf(14);
    const far_riding = Count.stops(view);
    view.riding = false;
    try std.testing.expectEqual(Count.stops(view)[1], far_riding[1]);
}
