//! Its own file so how the map moves can change beside what is drawn on it and what the hand does to it.
//!
//! Everything that moves one map view by itself: zooms, flights, the coast
//! after a flick, and the answers to what the app asks to be shown
//! (`requests.zig`). It writes the view's camera signal and nothing else.
//! It owns the one frame callback of the map.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const geo = @import("../geo.zig");
const mapdata = @import("../portland/mapdata.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const canvas = @import("canvas.zig");
const requests = @import("requests.zig");
const Layer = @import("../ground/layer.zig").Layer;
const Camera = geo.Camera;
const Point = geo.Point;

const Anim = union(enum) {
    /// Zoom toward `zoom`, keeping the world point under `anchor` still.
    zoom: struct { anchor: Point, zoom: f32 },
    /// Rise, travel and come down. `t` runs 0 to 1.
    fly: struct { flight: geo.Flight, t: f32 = 0 },
    /// Coasting after a flick, in screen pixels per second.
    fling: Point,
    /// With animations off: stay put while the pictures for `to` are fetched,
    /// then cut to it, so the cut never lands on empty ground. `left` is the
    /// longest it waits, in seconds.
    wait: struct { to: Camera, left: f32 },
};

/// Must stay at its address while the map lives: the frame callback keeps it.
pub const Motion = struct {
    app: *state.App,
    view: *state.Pane,
    area: *c.GtkWidget,
    /// Asked only whether it can show a place whole yet.
    ground: *Layer,
    anim: ?Anim = null,
    tick: c.guint = 0,
    tick_time: i64 = 0,
    /// Whether the last frame was one of a moving map.
    was_moving: bool = false,
    /// Screen width on the left that a floating card covers; fly-to aims clear of it.
    covered_left: f32 = 0,
    /// How much of this map's left a place-of-the-world card covers when it is open here.
    card_cover: f32 = 0,

    pub fn watch(self: *Motion, owner: g.Owner) !void {
        _ = try g.watch(owner, self, wantedPlace, flyToPlace, false);
        _ = try g.watch(owner, self, wantedSpot, flyToSpot, false);
        _ = try g.watch(owner, self, wantedArea, flyToArea, false);
        _ = try g.watch(owner, self, wantedJump, flyToJump, false);
        _ = try g.watch(owner, self, steeredCount, onSteered, false);
    }

    /// Takes the frame callback off the map. First thing when the map goes.
    pub fn deinit(self: *Motion) void {
        if (self.tick != 0) c.gtk_widget_remove_tick_callback(self.area, self.tick);
    }

    /// An animation runs or a hand has hold of the map.
    pub fn moving(self: *const Motion) bool {
        return self.anim != null or (self.view.dragging.getUntracked() catch false);
    }

    /// Where the map will be when the running animation ends, for ordering
    /// pictures there; null while it goes nowhere in particular.
    pub fn destination(self: *Motion, cam: Camera, size: geo.Size) ?Camera {
        return switch (self.anim orelse return null) {
            .zoom => |z| self.view.limit(cam.zoomedAbout(size, z.anchor, z.zoom)) catch null,
            .fly => |f| f.flight.to,
            .wait => |w| w.to,
            .fling => null,
        };
    }

    fn wantedPlace(self: *Motion) anyerror!?mapdata.PlaceIndex {
        return self.app.camera.goto.get();
    }

    /// Runs on each "show on map" request, never on the first subscribe.
    /// Only the pane the user last touched moves.
    fn flyToPlace(self: *Motion, wanted: ?mapdata.PlaceIndex, _: ??mapdata.PlaceIndex) anyerror!void {
        const place = wanted orelse return;
        if (try self.app.active_pane.getUntracked() != self.view.index) return;
        const cam = try self.view.camera.getUntracked();
        const size = try self.view.size.getUntracked();
        const target = self.app.map.places[place].at;
        // Keep the zoom the user chose; only come closer from far out, where pins are dots.
        const zoom: f32 = if (cam.zoom >= 1.0) cam.zoom else 1.9;
        // Aim for the part of the map no floating card covers: beside the card when
        // there is room, otherwise low in the view, under it.
        var dx: f32 = 0;
        var dy: f32 = 0;
        if (self.covered_left > 0) {
            if (size.w > self.covered_left + 360) {
                dx = self.covered_left / 2;
            } else if (size.h > 420) dy = size.h / 2 - 120;
        }
        self.flyTo(.{ .x = target.x - dx / zoom, .y = target.y - dy / zoom, .zoom = zoom });
    }

    fn wantedSpot(self: *Motion) anyerror!?Point {
        return self.app.camera.look_at.get();
    }

    /// A street or a turn: centre it in the part of the map no card covers, close enough to read.
    fn flyToSpot(self: *Motion, wanted: ?Point, _: ??Point) anyerror!void {
        const at = wanted orelse return;
        if (try self.app.active_pane.getUntracked() != self.view.index) return;
        const cam = try self.view.camera.getUntracked();
        const size = try self.view.size.getUntracked();
        const zoom = @max(cam.zoom, 1.9);
        const card_open = try self.app.browse.selected.getUntracked() != null;
        const dx: f32 = if (card_open and self.covered_left > 0 and size.w > self.covered_left + 360) self.covered_left / 2 else 0;
        self.flyTo(.{ .x = at.x - dx / zoom, .y = at.y, .zoom = zoom });
    }

    fn wantedJump(self: *Motion) anyerror!?requests.Jump {
        return self.app.camera.jump.get();
    }

    /// A city or typed coordinates, anywhere on the planet.
    fn flyToJump(self: *Motion, wanted: ?requests.Jump, _: ??requests.Jump) anyerror!void {
        const to = wanted orelse return;
        if (try self.app.active_pane.getUntracked() != self.view.index) return;
        const world = self.app.map.world;
        const at = world.fromLatLon(.{ .lat = to.lat, .lon = to.lon });
        const zoom = world.zoomOf(to.level);
        // With a card open, arrive beside it when there is room, otherwise below it.
        const size = try self.view.size.getUntracked();
        var dx: f32 = 0;
        var dy: f32 = 0;
        const cover = try self.cardCover();
        if (cover > 0) {
            if (size.w > cover + 360) {
                dx = cover / 2;
            } else if (size.h > 420) dy = size.h / 2 - 120;
        }
        self.flyTo(.{ .x = at.x - dx / zoom, .y = at.y - dy / zoom, .zoom = zoom });
    }

    /// How much of the left of this map a card covers now: Portland's, which is
    /// always over the main map, or the world's, which is over the map it was opened from.
    fn cardCover(self: *Motion) !f32 {
        if (self.view.index == 0 and try self.app.browse.selected.getUntracked() != null) return self.covered_left;
        if (try self.app.world.card.getUntracked()) |card| if (card.pane == self.view.index) return self.card_cover;
        if (try self.app.tools.card.getUntracked()) |card| if (card.pane == self.view.index) return self.card_cover;
        return 0;
    }

    fn wantedArea(self: *Motion) anyerror!?requests.Area {
        return self.app.camera.show_area.get();
    }

    /// The whole trip: fit it into the part of the map no card covers, with room round the pins.
    fn flyToArea(self: *Motion, wanted: ?requests.Area, _: ??requests.Area) anyerror!void {
        const area = wanted orelse return;
        if (try self.app.active_pane.getUntracked() != self.view.index) return;
        const size = try self.view.size.getUntracked();
        const cover = try self.cardCover();
        // Beside the card whenever a usable strip is left there, even a narrow one:
        // a smaller trip in the clear beats a bigger one with a stop under the card.
        const covered: f32 = if (size.w > cover + 200) cover else 0;
        const room_w = @max(100, size.w - covered - 140);
        const room_h = @max(120, size.h - 200);
        const rect = area.rect;
        const zoom = std.math.clamp(@min(room_w / @max(1, rect.width()), room_h / @max(1, rect.height())), self.app.map.world.zoomOf(geo.World.min_level), 3.2);
        self.flyTo(.{ .x = (rect.x0 + rect.x1) / 2 - covered / 2 / zoom, .y = (rect.y0 + rect.y1) / 2, .zoom = zoom });
    }

    // ---- animation ----

    fn start(self: *Motion, anim: Anim) void {
        self.anim = anim;
        if (self.tick == 0) {
            self.tick_time = 0;
            self.tick = c.gtk_widget_add_tick_callback(self.area, onTick, self, null);
        }
    }

    fn steeredCount(self: *Motion) anyerror!u32 {
        return self.view.steered.get();
    }

    fn onSteered(self: *Motion, _: u32, _: ?u32) anyerror!void {
        self.halt();
    }

    /// Stops whatever is moving the map. A hand on the map always wins.
    pub fn halt(self: *Motion) void {
        self.anim = null;
        self.rested();
    }

    /// Before a move by the wheel: a zoom under way is taken along, anything else gives up its hold.
    pub fn haltUnlessZooming(self: *Motion) void {
        if (self.anim) |anim| if (anim != .zoom) self.halt();
    }

    /// A movement has ended. The wait until the next one is rest, and is not
    /// counted as a gap between two frames of a moving map.
    pub fn rested(self: *Motion) void {
        self.was_moving = false;
    }

    /// Animations are switched off, here or on the desktop.
    pub fn calm(self: *Motion) bool {
        return self.app.prefs.calm.getUntracked() catch false;
    }

    /// Goes to `wanted` by rising, travelling and coming down, the short way
    /// round the planet. With animations off it simply goes.
    pub fn flyTo(self: *Motion, wanted: Camera) void {
        const from = self.view.camera.getUntracked() catch return;
        const size = self.view.size.getUntracked() catch return;
        var to = self.view.limit(wanted) catch return;
        to.x = self.app.map.world.nearest(from.x, to.x);
        if (self.calm()) {
            // A short hop over ground already on show can cut at once.
            if (self.ground.whole(to, size, canvas.scale(self.area))) {
                self.halt();
                return ui.report(self.view.moveTo(to));
            }
            return self.start(.{ .wait = .{ .to = to, .left = calm_wait } });
        }
        self.start(.{ .fly = .{ .flight = .plan(from, to, size) } });
    }

    /// Where the map will be once the running animation ends.
    pub fn heading(self: *Motion) Camera {
        const cam = self.view.camera.getUntracked() catch Camera{};
        return switch (self.anim orelse return cam) {
            .fly => |f| f.flight.to,
            .wait => |w| w.to,
            else => cam,
        };
    }

    fn onTick(_: [*c]c.GtkWidget, clock: ?*c.GdkFrameClock, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Motion = @ptrCast(@alignCast(data.?));
        const now = c.gdk_frame_clock_get_frame_time(clock);
        const dt: f32 = if (self.tick_time == 0) 1.0 / 60.0 else std.math.clamp(@as(f32, @floatFromInt(now - self.tick_time)) / 1e6, 0.001, 0.05);
        self.tick_time = now;
        const done = self.step(dt) catch |err| blk: {
            std.log.err("maps: {t}", .{err});
            break :blk true;
        };
        if (!done) return 1;
        self.anim = null;
        self.rested();
        self.tick = 0;
        return 0;
    }

    /// Advances the running animation by writing the camera signal. True when it has settled.
    fn step(self: *Motion, dt: f32) !bool {
        const anim = self.anim orelse return true;
        const cam = try self.view.camera.getUntracked();
        const size = try self.view.size.getUntracked();
        switch (anim) {
            .zoom => |z| {
                const gap = @log(z.zoom) - @log(cam.zoom);
                const settled = @abs(gap) < 0.003;
                const next = if (settled) z.zoom else @exp(@log(cam.zoom) + gap * (1 - @exp(-dt * 16)));
                try self.view.moveTo(cam.zoomedAbout(size, z.anchor, next));
                // Also settled when the map's limits stopped the zoom short of its target.
                return settled or (try self.view.camera.getUntracked()).zoom == cam.zoom;
            },
            .fly => |f| {
                const t = @min(1, f.t + dt / f.flight.seconds());
                try self.view.moveTo(f.flight.at(t));
                self.anim = .{ .fly = .{ .flight = f.flight, .t = t } };
                return t >= 1;
            },
            .wait => |w| {
                const left = w.left - dt;
                if (left <= 0 or self.ground.whole(w.to, size, canvas.scale(self.area))) {
                    try self.view.moveTo(w.to);
                    return true;
                }
                self.anim = .{ .wait = .{ .to = w.to, .left = left } };
                // Each frame orders what is still missing over there.
                c.gtk_widget_queue_draw(self.area);
                return false;
            },
            .fling => |v| {
                // Coasts on, losing speed evenly, the way a thrown thing slides to rest.
                const decay = @exp(-dt * fling_drag);
                const next: Point = .{ .x = v.x * decay, .y = v.y * decay };
                try self.view.moveTo(cam.panned(v.x * dt, v.y * dt));
                self.anim = .{ .fling = next };
                return std.math.hypot(next.x, next.y) < 12 or std.meta.eql(cam, try self.view.camera.getUntracked());
            },
        }
    }

    /// How fast a coasting map loses speed, per second. A flick travels its
    /// speed divided by this: 1500 px/s carries about 430 px.
    const fling_drag = 3.5;
    /// The longest a cut waits for its destination's pictures, in seconds.
    const calm_wait = 1.5;

    pub fn fling(self: *Motion, v: Point) void {
        if (self.calm()) return;
        self.start(.{ .fling = v });
    }

    pub fn zoomBy(self: *Motion, factor: f32, anchor: Point) void {
        const world = self.app.map.world;
        const from = switch (self.anim orelse Anim{ .fling = .{} }) {
            .zoom => |z| z.zoom,
            else => (self.view.camera.getUntracked() catch return).zoom,
        };
        const to = std.math.clamp(from * factor, world.zoomOf(geo.World.min_level), world.zoomOf(geo.World.max_level));
        if (self.calm()) {
            self.halt();
            return self.zoomNow(to, anchor);
        }
        self.start(.{ .zoom = .{ .anchor = anchor, .zoom = to } });
    }

    /// Zooms at once, with the ground under `anchor` staying put.
    pub fn zoomNow(self: *Motion, zoom: f32, anchor: Point) void {
        const cam = self.view.camera.getUntracked() catch return;
        const size = self.view.size.getUntracked() catch return;
        ui.report(self.view.moveTo(cam.zoomedAbout(size, anchor, zoom)));
    }

    pub fn centre(self: *Motion) Point {
        const size = self.view.size.getUntracked() catch geo.Size{};
        return .{ .x = size.w / 2, .y = size.h / 2 };
    }
};
