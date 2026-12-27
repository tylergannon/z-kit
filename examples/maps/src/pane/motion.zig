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
        if (!self.advance(dt)) return 1;
        self.tick = 0;
        return 0;
    }

    /// One frame of the running animation. True when it has ended, which leaves the map at rest.
    fn advance(self: *Motion, dt: f32) bool {
        const done = self.step(dt) catch |err| blk: {
            std.log.err("maps: {t}", .{err});
            break :blk true;
        };
        if (!done) return false;
        self.anim = null;
        self.rested();
        return true;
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
        // Held to what the map allows before the anchor is worked out. Past the
        // limit the zoom is cut back afterwards, and the ground would slide under the anchor.
        const allowed = (self.view.limit(.{ .x = cam.x, .y = cam.y, .zoom = zoom }) catch return).zoom;
        ui.report(self.view.moveTo(cam.zoomedAbout(size, anchor, allowed)));
    }

    pub fn centre(self: *Motion) Point {
        const size = self.view.size.getUntracked() catch geo.Size{};
        return .{ .x = size.w / 2, .y = size.h / 2 };
    }
};

const testing = @import("../testing.zig");
const route = @import("../trips/route.zig");

/// One map view with no window. `tick` is set as if the frame callback were
/// already on, so nothing here reaches GTK, and the tests are the frame clock.
const Rig = struct {
    map: mapdata.Map,
    box: route.Box,
    host: testing.Host,
    app: state.App,
    view: state.Pane,
    motion: Motion,

    const size: geo.Size = .{ .w = 900, .h = 700 };
    const frame: f32 = 1.0 / 60.0;

    /// `rig` must stay at this address.
    fn init(rig: *Rig) !void {
        rig.map = try .load(std.testing.allocator, mapdata.Map.embedded);
        errdefer rig.map.deinit();
        rig.box = .{};
        errdefer rig.box.deinit();
        rig.host.init();
        errdefer rig.host.deinit();
        try rig.app.init(&rig.host.rt, &rig.map, &rig.host.worker, &rig.box, .{});
        errdefer rig.app.deinit();
        try rig.view.init(&rig.app, 0, state.App.home);
        errdefer rig.view.deinit();
        try rig.view.resize(size);
        rig.motion = .{ .app = &rig.app, .view = &rig.view, .area = undefined, .ground = undefined, .tick = 1 };
        try rig.motion.watch(rig.view.owner);
        try rig.host.settle();
    }

    fn deinit(rig: *Rig) void {
        rig.view.deinit();
        rig.app.deinit();
        rig.host.deinit();
        rig.box.deinit();
        rig.map.deinit();
    }

    fn cam(rig: *Rig) !Camera {
        return rig.view.camera.getUntracked();
    }

    /// Frames until the map is at rest.
    fn run(rig: *Rig) !usize {
        for (1..2000) |n| if (rig.motion.advance(frame)) return n;
        return error.StillMoving;
    }

    fn world(rig: *Rig) geo.World {
        return rig.app.map.world;
    }
};

fn expectCamera(want: Camera, got: Camera) !void {
    try std.testing.expectApproxEqAbs(want.x, got.x, 1e-6);
    try std.testing.expectApproxEqAbs(want.y, got.y, 1e-6);
    try std.testing.expectApproxEqRel(want.zoom, got.zoom, 1e-6);
}

/// The ground under `at` is the ground that was there: `spot`, to a hundredth of a pixel.
fn expectUnder(spot: geo.World.Spot, at: Point, cam: Camera) !void {
    const now = cam.spotToScreen(Rig.size, spot);
    try std.testing.expectApproxEqAbs(at.x, now.x, 0.01);
    try std.testing.expectApproxEqAbs(at.y, now.y, 0.01);
}

test "a map at rest is not moving and is going nowhere" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const cam = try rig.cam();
    try std.testing.expect(!rig.motion.moving());
    try std.testing.expectEqual(null, rig.motion.destination(cam, Rig.size));
    try expectCamera(cam, rig.motion.heading());
    try std.testing.expectEqual(Point{ .x = 450, .y = 350 }, rig.motion.centre());
    // With nothing running a frame ends at once and moves nothing.
    try std.testing.expect(rig.motion.advance(Rig.frame));
    try expectCamera(cam, try rig.cam());
}

test "a hand on the map counts as moving with no animation running" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.view.dragging.set(true);
    try std.testing.expect(rig.motion.moving());
    try std.testing.expectEqual(null, rig.motion.destination(try rig.cam(), Rig.size));
    try rig.view.dragging.set(false);
    try std.testing.expect(!rig.motion.moving());
}

test "a zoom keeps the ground under its anchor and ends on its target" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const anchor: Point = .{ .x = 200, .y = 150 };
    const spot = from.toSpot(Rig.size, anchor);

    rig.motion.zoomBy(2, anchor);
    try std.testing.expect(rig.motion.moving());
    try std.testing.expectEqual(from.zoom * 2, rig.motion.anim.?.zoom.zoom);
    // Pictures are ordered for where it will end, not for where it is.
    const ahead = rig.motion.destination(from, Rig.size).?;
    try expectCamera(try rig.view.limit(from.zoomedAbout(Rig.size, anchor, from.zoom * 2)), ahead);
    // A zoom has no camera to head for: the wheel and the keys start from where the map is.
    try expectCamera(from, rig.motion.heading());

    var last = from.zoom;
    var frames: usize = 0;
    while (!rig.motion.advance(Rig.frame)) : (frames += 1) {
        const now = try rig.cam();
        try std.testing.expect(now.zoom > last and now.zoom < from.zoom * 2);
        try expectUnder(spot, anchor, now);
        last = now.zoom;
        try std.testing.expect(frames < 200);
    }
    try std.testing.expect(frames > 5);
    try std.testing.expect(!rig.motion.moving());
    try std.testing.expectEqual(from.zoom * 2, (try rig.cam()).zoom);
    try expectUnder(spot, anchor, try rig.cam());
    try expectCamera(ahead, try rig.cam());
}

test "zooming again while zooming goes on from the target, and stops at the map's limits" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const centre = rig.motion.centre();
    const closest = rig.world().zoomOf(geo.World.max_level);
    const farthest = rig.world().zoomOf(geo.World.min_level);

    rig.motion.zoomBy(2, centre);
    rig.motion.zoomBy(2, centre);
    try std.testing.expectEqual(from.zoom * 4, rig.motion.anim.?.zoom.zoom);
    // The camera has not moved yet: the second step counted from the first one's target.
    try expectCamera(from, try rig.cam());

    rig.motion.zoomBy(1e9, centre);
    try std.testing.expectEqual(closest, rig.motion.anim.?.zoom.zoom);
    _ = try rig.run();
    try std.testing.expectEqual(closest, (try rig.cam()).zoom);

    rig.motion.zoomBy(1e-9, centre);
    try std.testing.expectEqual(farthest, rig.motion.anim.?.zoom.zoom);
    _ = try rig.run();
    try std.testing.expectEqual(farthest, (try rig.cam()).zoom);
    try std.testing.expect(!rig.motion.moving());
}

test "a zoom the map's limits stop short of its target still comes to rest" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const closest = rig.world().zoomOf(geo.World.max_level);
    rig.motion.anim = .{ .zoom = .{ .anchor = rig.motion.centre(), .zoom = closest * 10 } };
    const frames = try rig.run();
    try std.testing.expect(frames < 200);
    try std.testing.expectEqual(closest, (try rig.cam()).zoom);
    try std.testing.expect(!rig.motion.moving());
}

test "a flight rises, lands exactly on its destination and then rests" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const wanted: Camera = .{ .x = from.x + 5000, .y = from.y + 3000, .zoom = 0.5 };

    rig.motion.flyTo(wanted);
    try std.testing.expect(rig.motion.moving());
    const to = rig.motion.destination(from, Rig.size).?;
    try expectCamera(wanted, to);
    try expectCamera(to, rig.motion.heading());
    const seconds = rig.motion.anim.?.fly.flight.seconds();

    var lowest = from.zoom;
    var progress: f32 = 0;
    var frames: usize = 1;
    while (!rig.motion.advance(Rig.frame)) : (frames += 1) {
        const now = rig.motion.anim.?.fly.t;
        try std.testing.expect(now > progress and now < 1);
        progress = now;
        lowest = @min(lowest, (try rig.cam()).zoom);
        // Where it is going does not change on the way.
        try expectCamera(to, rig.motion.destination(try rig.cam(), Rig.size).?);
        try std.testing.expect(frames < 400);
    }
    // It takes the time the flight plan says, to the frame.
    try std.testing.expectApproxEqAbs(seconds / Rig.frame, @as(f32, @floatFromInt(frames)), 1.5);
    // It rose above both ends on the way.
    try std.testing.expect(lowest < 0.5);
    try expectCamera(to, try rig.cam());
    try std.testing.expect(!rig.motion.moving());
    try std.testing.expectEqual(null, rig.motion.destination(try rig.cam(), Rig.size));
    try expectCamera(to, rig.motion.heading());
}

test "a flight goes the short way round the planet and only to where the map may be" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const span = rig.world().width();

    // Almost a whole turn east is a short hop west.
    rig.motion.flyTo(.{ .x = from.x + span - 1000, .y = from.y, .zoom = from.zoom });
    try std.testing.expectApproxEqAbs(from.x - 1000, rig.motion.destination(from, Rig.size).?.x, 1e-3);

    // Closer than the map goes: the flight is planned to the closest it may be.
    rig.motion.flyTo(.{ .x = from.x, .y = from.y, .zoom = 1e6 });
    try std.testing.expectEqual(rig.world().zoomOf(geo.World.max_level), rig.motion.destination(from, Rig.size).?.zoom);
    _ = try rig.run();
    try std.testing.expectEqual(rig.world().zoomOf(geo.World.max_level), (try rig.cam()).zoom);
}

test "halting a flight leaves the map where it was, at rest" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    rig.motion.flyTo(.{ .x = from.x + 5000, .y = from.y, .zoom = from.zoom });
    for (0..5) |_| try std.testing.expect(!rig.motion.advance(Rig.frame));
    const mid = try rig.cam();
    try std.testing.expect(mid.x != from.x);
    rig.motion.was_moving = true;

    rig.motion.halt();
    try std.testing.expect(!rig.motion.moving());
    try std.testing.expect(!rig.motion.was_moving);
    try std.testing.expectEqual(null, rig.motion.destination(mid, Rig.size));
    try expectCamera(mid, rig.motion.heading());
    // The frame callback finds nothing to do and moves nothing.
    try std.testing.expect(rig.motion.advance(Rig.frame));
    try expectCamera(mid, try rig.cam());

    // A new movement starts from where the halt left the map.
    rig.motion.zoomBy(2, rig.motion.centre());
    try std.testing.expect(rig.motion.moving());
    try std.testing.expectEqual(mid.zoom * 2, rig.motion.anim.?.zoom.zoom);
}

test "a movement that ends by itself is rest, not a gap between frames" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    rig.motion.zoomBy(1.1, rig.motion.centre());
    rig.motion.was_moving = true;
    _ = try rig.run();
    try std.testing.expect(!rig.motion.was_moving);
    try std.testing.expectEqual(null, rig.motion.anim);
}

test "steering the map from outside stops the flight and puts it there" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    rig.motion.flyTo(.{ .x = from.x + 5000, .y = from.y, .zoom = from.zoom });
    for (0..5) |_| try std.testing.expect(!rig.motion.advance(Rig.frame));

    const there: Camera = .{ .x = from.x - 250, .y = from.y + 80, .zoom = 2 };
    try rig.view.steer(there);
    try rig.host.settle();
    try std.testing.expect(!rig.motion.moving());
    try expectCamera(there, try rig.cam());
    try std.testing.expect(rig.motion.advance(Rig.frame));
    try expectCamera(there, try rig.cam());
}

test "the wheel takes a zoom along and stops anything else" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();

    rig.motion.haltUnlessZooming();
    try std.testing.expectEqual(null, rig.motion.anim);

    rig.motion.zoomBy(2, rig.motion.centre());
    rig.motion.haltUnlessZooming();
    try std.testing.expect(rig.motion.anim.? == .zoom);

    rig.motion.flyTo(.{ .x = from.x + 5000, .y = from.y, .zoom = from.zoom });
    rig.motion.haltUnlessZooming();
    try std.testing.expectEqual(null, rig.motion.anim);

    rig.motion.fling(.{ .x = 900, .y = 0 });
    rig.motion.haltUnlessZooming();
    try std.testing.expectEqual(null, rig.motion.anim);
}

test "a flick coasts on, slowing every frame, about its speed over the drag" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    rig.motion.fling(.{ .x = 1500, .y = 0 });
    try std.testing.expect(rig.motion.moving());
    // It goes nowhere in particular, so no pictures are ordered ahead, and the keys start from here.
    try std.testing.expectEqual(null, rig.motion.destination(from, Rig.size));
    try expectCamera(from, rig.motion.heading());

    var speed: f32 = 1500;
    var at = from.x;
    var frames: usize = 1;
    while (!rig.motion.advance(Rig.frame)) : (frames += 1) {
        const v = rig.motion.anim.?.fling;
        try std.testing.expectEqual(0, v.y);
        // Each frame keeps the same share of its speed.
        try std.testing.expectApproxEqRel(speed * @exp(-Rig.frame * Motion.fling_drag), v.x, 1e-5);
        speed = v.x;
        // The map goes with the flick: the camera the other way, and less each frame.
        const now = (try rig.cam()).x;
        try std.testing.expect(now < at);
        at = now;
        try std.testing.expect(frames < 400);
    }
    try std.testing.expect(!rig.motion.moving());
    const end = try rig.cam();
    try std.testing.expectEqual(from.y, end.y);
    try std.testing.expectEqual(from.zoom, end.zoom);
    // 1500 px/s over a drag of 3.5 is about 430 px, a little more in whole frames.
    const carried = (from.x - end.x) * from.zoom;
    try std.testing.expect(carried > 415 and carried < 450);
    // It stops when it is slower than 12 px/s: ln(1500 / 12) / 3.5 seconds.
    try std.testing.expectApproxEqAbs(@log(1500.0 / 12.0) / Motion.fling_drag / Rig.frame, @as(f32, @floatFromInt(frames)), 1.5);
}

test "a flick against the edge of the world stops there" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    try rig.view.moveTo(.{ .x = from.x, .y = -1e12, .zoom = from.zoom });
    const top = try rig.cam();
    try std.testing.expect(top.y < from.y);
    // The hand threw the map down, which is the camera going north, where there is no more map.
    rig.motion.fling(.{ .x = 0, .y = 1000 });
    try std.testing.expectEqual(1, try rig.run());
    try expectCamera(top, try rig.cam());
    try std.testing.expect(!rig.motion.moving());
}

test "with animations off a zoom cuts at once and a flick does not coast" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.app.prefs.system_calm.set(true);
    try std.testing.expect(rig.motion.calm());
    const from = try rig.cam();
    const anchor: Point = .{ .x = 700, .y = 500 };
    const spot = from.toSpot(Rig.size, anchor);

    rig.motion.zoomBy(2, anchor);
    try std.testing.expect(!rig.motion.moving());
    try std.testing.expectEqual(from.zoom * 2, (try rig.cam()).zoom);
    try expectUnder(spot, anchor, try rig.cam());

    rig.motion.fling(.{ .x = 1500, .y = 0 });
    try std.testing.expect(!rig.motion.moving());

    // A zoom that was running when animations went off gives way to the cut.
    rig.motion.anim = .{ .zoom = .{ .anchor = anchor, .zoom = 4 } };
    rig.motion.zoomBy(0.5, anchor);
    try std.testing.expectEqual(null, rig.motion.anim);
    try std.testing.expectEqual(@as(f32, 2), (try rig.cam()).zoom);
}

test "zooming at once keeps the ground under the anchor and respects the limits" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const anchor: Point = .{ .x = 120, .y = 600 };
    const spot = from.toSpot(Rig.size, anchor);
    rig.motion.zoomNow(3, anchor);
    try std.testing.expectEqual(@as(f32, 3), (try rig.cam()).zoom);
    try expectUnder(spot, anchor, try rig.cam());
    try std.testing.expect(!rig.motion.moving());
    rig.motion.zoomNow(1e6, anchor);
    try std.testing.expectEqual(rig.world().zoomOf(geo.World.max_level), (try rig.cam()).zoom);
    try expectUnder(spot, anchor, try rig.cam());
}

test "a cut that has waited long enough goes, pictures or no pictures" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const to = try rig.view.limit(.{ .x = from.x + 4000, .y = from.y - 900, .zoom = 0.8 });
    rig.motion.anim = .{ .wait = .{ .to = to, .left = Rig.frame / 2 } };
    try std.testing.expect(rig.motion.moving());
    try expectCamera(to, rig.motion.destination(from, Rig.size).?);
    try expectCamera(to, rig.motion.heading());
    // The map stays put until the cut.
    try expectCamera(from, try rig.cam());
    try std.testing.expect(rig.motion.advance(Rig.frame));
    try expectCamera(to, try rig.cam());
    try std.testing.expect(!rig.motion.moving());
}

test "a place asked for flies the map in front there, and only that map" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const world = rig.world();

    // Another map is in front: this one stays.
    try rig.app.activate(1);
    try rig.app.camera.jumpTo(35.68, 139.69, 12);
    try rig.host.settle();
    try std.testing.expect(!rig.motion.moving());

    try rig.app.activate(0);
    try rig.app.camera.jumpTo(48.85, 2.35, 11);
    try rig.host.settle();
    try std.testing.expect(rig.motion.moving());
    const to = rig.motion.destination(from, Rig.size).?;
    const paris = world.fromLatLon(.{ .lat = 48.85, .lon = 2.35 });
    try std.testing.expectApproxEqAbs(world.nearest(from.x, paris.x), to.x, 1e-3);
    try std.testing.expectApproxEqAbs(paris.y, to.y, 1e-3);
    try std.testing.expectEqual(world.zoomOf(11), to.zoom);
    _ = try rig.run();
    try expectCamera(try rig.view.limit(to), try rig.cam());

    // A street: centred, and brought close enough to read.
    try rig.app.camera.lookAt(.{ .x = 40, .y = -25 });
    try rig.host.settle();
    const street = rig.motion.destination(try rig.cam(), Rig.size).?;
    try std.testing.expectApproxEqAbs(@as(f64, 40), street.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f64, -25), street.y, 1e-3);
    try std.testing.expectEqual(@as(f32, 1.9), street.zoom);
}
