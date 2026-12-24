//! Decides how each café pin is drawn at a camera, without touching Cairo, so
//! drawing and pointer hit-testing always agree.
const std = @import("std");
const geo = @import("geo.zig");
const mapdata = @import("mapdata.zig");
const Point = geo.Point;
const PlaceSet = mapdata.PlaceSet;

pub const Kind = enum { hidden, dot, badge, balloon };

pub const badge_radius: f32 = 11;
pub const dot_radius: f32 = 4.5;
pub const balloon_radius: f32 = 16;
/// The balloon floats this far above the café so its tail points at it.
pub const balloon_lift: f32 = 30;

pub const View = struct {
    map: *const mapdata.Map,
    cam: geo.Camera,
    size: geo.Size,
    shown: PlaceSet,
    selected: ?u8 = null,
    hovered: ?u8 = null,
    saved: PlaceSet = .empty,
};

pub const Layout = struct {
    kind: [mapdata.max_places]Kind = @splat(.hidden),
    at: [mapdata.max_places]Point = undefined,

    pub fn compute(view: View) Layout {
        var out: Layout = .{};
        const places = view.map.places;
        const screen: geo.Rect = .{ .x0 = -40, .y0 = -40, .x1 = view.size.w + 40, .y1 = view.size.h + 60 };
        for (places, 0..) |place, i| {
            out.at[i] = view.cam.toScreen(view.size, place.at);
            if (view.shown.isSet(i) and screen.contains(out.at[i])) out.kind[i] = .dot;
        }
        if (view.selected) |s| if (out.kind[s] != .hidden) {
            out.kind[s] = .balloon;
        };
        // Saved cafés claim room first, then the rest in a fixed order, so panning never reshuffles pins.
        for ([_]bool{ true, false }) |saved_pass| {
            for (places, 0..) |_, i| {
                if (out.kind[i] != .dot or view.saved.isSet(i) != saved_pass) continue;
                if (out.roomFor(i)) out.kind[i] = .badge;
            }
        }
        if (view.hovered) |h| if (out.kind[h] == .dot) {
            out.kind[h] = .badge;
        };
        return out;
    }

    fn roomFor(out: *const Layout, i: usize) bool {
        const p = out.at[i];
        for (out.kind, 0..) |kind, j| {
            if (j == i) continue;
            const q = out.at[j];
            const clear: f32 = switch (kind) {
                .hidden, .dot => continue,
                .badge => badge_radius * 2 + 3,
                .balloon => badge_radius + 6,
            };
            if (std.math.hypot(p.x - q.x, p.y - q.y) < clear) return false;
        }
        return true;
    }

    /// The café under a pointer position, preferring whatever is drawn on top.
    pub fn hit(out: *const Layout, pointer: Point) ?u8 {
        var best: ?u8 = null;
        var best_score: f32 = std.math.floatMax(f32);
        for (out.kind, 0..) |kind, i| {
            const p = out.at[i];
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
