//! Its own file so what the hand does to the map can change beside how it is drawn and how it moves.
//!
//! The pointer, wheel, trackpad, pinch and keys of one map view. Handlers
//! write the view's signals or the app's inputs, move the map through
//! `motion.zig`, and learn what is under a point from `pick.zig`.
const std = @import("std");
const c = @import("c");
const geo = @import("../geo.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const canvas = @import("canvas.zig");
const marks_mod = @import("marks.zig");
const tools_mod = @import("../points/tools.zig");
const world_mod = @import("../places/world.zig");
const Layer = @import("../ground/layer.zig").Layer;
const Motion = @import("motion.zig").Motion;
const Pick = @import("pick.zig").Pick;
const Camera = geo.Camera;
const Point = geo.Point;

/// Must stay at its address from `connect` to `disconnect`: every handler keeps it.
pub const Gestures = struct {
    app: *state.App,
    view: *state.Pane,
    area: *c.GtkWidget,
    motion: *Motion,
    pick: *const Pick,
    /// Told where a pin being dragged is.
    marks: *marks_mod.Marks,
    /// Asked only which name is under a point.
    ground: *Layer,
    signals: ui.Connections = .{},

    drag_from: Camera = .{},
    drag_last: Point = .{},
    drag_velocity: Point = .{},
    drag_time: i64 = 0,
    /// The camera and the fingers' midpoint when a pinch began.
    pinch_from: Camera = .{},
    pinch_at: Point = .{},
    /// When the last two-finger slide moved the map, to tell a flick from a stop.
    slide_time: i64 = 0,
    /// What a press on the map took hold of: the map itself, a measured point, or the open pin.
    held: Held = .map,
    /// From the pointer to the foot of what is held, so it does not jump to the pointer when taken.
    grip: Point = .{ .x = 0, .y = 0 },

    const Held = union(enum) { map, point: u8, pin: u32 };
    /// How far down the view that card can reach when it is at its tallest.
    const card_reach = 560;

    pub fn connect(self: *Gestures) void {
        const area = self.area;
        const drag = c.gtk_gesture_drag_new();
        c.gtk_gesture_single_set_button(@ptrCast(drag), 1);
        self.signals.connect(drag, "drag-begin", onDragBegin, self);
        self.signals.connect(drag, "drag-update", onDragUpdate, self);
        self.signals.connect(drag, "drag-end", onDragEnd, self);
        c.gtk_widget_add_controller(area, @ptrCast(drag));

        const press = c.gtk_gesture_click_new();
        c.gtk_gesture_single_set_button(@ptrCast(press), 1);
        self.signals.connect(press, "pressed", onPressed, self);
        c.gtk_widget_add_controller(area, @ptrCast(press));

        // The other button opens the menu for the point under it.
        const other = c.gtk_gesture_click_new();
        c.gtk_gesture_single_set_button(@ptrCast(other), 3);
        self.signals.connect(other, "pressed", onOtherPressed, self);
        c.gtk_widget_add_controller(area, @ptrCast(other));

        // A wheel sends clicks; a trackpad sends the fingers' travel in pixels, and
        // says how fast they were going when they lifted.
        const scroll = c.gtk_event_controller_scroll_new(c.GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES | c.GTK_EVENT_CONTROLLER_SCROLL_KINETIC);
        self.signals.connect(scroll, "scroll-begin", onScrollBegin, self);
        self.signals.connect(scroll, "scroll", onScroll, self);
        self.signals.connect(scroll, "decelerate", onDecelerate, self);
        c.gtk_widget_add_controller(area, scroll);

        const pinch = c.gtk_gesture_zoom_new();
        self.signals.connect(pinch, "begin", onPinchBegin, self);
        self.signals.connect(pinch, "scale-changed", onPinch, self);
        c.gtk_widget_add_controller(area, @ptrCast(pinch));

        const pointer = c.gtk_event_controller_motion_new();
        self.signals.connect(pointer, "motion", onMotion, self);
        self.signals.connect(pointer, "leave", onLeave, self);
        c.gtk_widget_add_controller(area, pointer);

        const keys = c.gtk_event_controller_key_new();
        self.signals.connect(keys, "key-pressed", onKey, self);
        c.gtk_widget_add_controller(area, keys);
    }

    pub fn disconnect(self: *Gestures) void {
        self.signals.disconnectAll();
    }

    fn of(data: ?*anyopaque) *Gestures {
        return @ptrCast(@alignCast(data.?));
    }

    fn onDragBegin(_: ?*c.GtkGestureDrag, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.holdMap(c.g_get_monotonic_time()) catch return;
        _ = c.gtk_widget_grab_focus(self.area);
        ui.report(self.app.activate(self.view.index));
        // A press on a measured point, or on the pin whose card is open, takes hold of that and not the map.
        self.held = .map;
        self.grip = .{ .x = 0, .y = 0 };
        if (self.toolsView()) |view| if (self.marks.hit(view, .{ .x = @floatCast(x), .y = @floatCast(y) })) |hit| {
            switch (hit) {
                .point => |index| self.held = .{ .point = index },
                .dropped => |id| if (self.app.tools.card.getUntracked() catch null) |card| {
                    if (card.id == id) self.held = .{ .pin = id };
                },
            }
            if (self.held != .map) if (self.marks.standing(view, hit)) |foot| {
                self.grip = .{ .x = foot.x - @as(f32, @floatCast(x)), .y = foot.y - @as(f32, @floatCast(y)) };
            };
        };
        ui.report(self.view.dragging.set(true));
    }

    /// A hand is on the map: whatever was moving it stops, and the drag is measured from here.
    fn holdMap(self: *Gestures, now: i64) !void {
        self.motion.halt();
        self.drag_from = try self.view.camera.getUntracked();
        // How far the hand has come since the press, which is what `drag-update` reports: nowhere yet.
        self.drag_last = .{};
        self.drag_velocity = .{};
        self.drag_time = now;
    }

    /// The map goes with the hand, `off` from where it was pressed, and the hand's speed is kept for a flick.
    fn slideMap(self: *Gestures, off: Point, now: i64) void {
        const dt = @as(f32, @floatFromInt(now - self.drag_time)) / 1e6;
        if (dt > 0.004) {
            const blend: f32 = 0.6;
            self.drag_velocity = .{
                .x = self.drag_velocity.x * (1 - blend) + (off.x - self.drag_last.x) / dt * blend,
                .y = self.drag_velocity.y * (1 - blend) + (off.y - self.drag_last.y) / dt * blend,
            };
            self.drag_last = off;
            self.drag_time = now;
        }
        ui.report(self.view.moveTo(self.drag_from.panned(off.x, off.y)));
    }

    /// The hand let go of the map: still moving fast, the map coasts on.
    fn letGo(self: *Gestures, now: i64) void {
        const idle = @as(f32, @floatFromInt(now - self.drag_time)) / 1e6;
        const v = self.drag_velocity;
        if (idle < 0.08 and std.math.hypot(v.x, v.y) > 200) self.motion.fling(v);
    }

    fn toolsView(self: *Gestures) ?marks_mod.View {
        return .{ .cam = self.view.camera.getUntracked() catch return null, .size = self.view.size.getUntracked() catch return null };
    }

    /// Opens the menu for a point of this view, on whatever is there.
    fn openMenuAt(self: *Gestures, at: Point) void {
        const view = self.pick.scene() catch return;
        const where = self.marks.latLon(.{ .cam = view.cam, .size = view.size }, at);
        const target: tools_mod.Target = switch (self.pick.at(view, at)) {
            .ground => .ground,
            .point => |index| .{ .point = index },
            .dropped => |id| .{ .dropped = id },
            .world => |pin| if (self.app.world.pinPlace(pin)) |place| .{ .place = place } else .ground,
            .portland => |place| .{ .portland = place },
        };
        _ = c.gtk_widget_grab_focus(self.area);
        ui.report(self.app.tools.openMenu(self.view.index, where, at.x, at.y, target));
    }

    /// The Menu key and Shift+F10: at the pointer when it is over this map, else at the middle.
    pub fn openMenuByKey(self: *Gestures) void {
        const size = self.view.size.getUntracked() catch return;
        const pointer = self.view.pointer.getUntracked() catch null;
        self.openMenuAt(pointer orelse .{ .x = size.w / 2, .y = size.h / 2 });
    }

    fn onOtherPressed(_: ?*c.GtkGestureClick, _: c_int, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.motion.halt();
        self.openMenuAt(.{ .x = @floatCast(x), .y = @floatCast(y) });
    }

    fn onDragUpdate(gesture: ?*c.GtkGestureDrag, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.held != .map) {
            var x: f64 = 0;
            var y: f64 = 0;
            _ = c.gtk_gesture_drag_get_start_point(gesture, &x, &y);
            const view = self.toolsView() orelse return;
            const to = self.marks.latLon(view, .{ .x = @as(f32, @floatCast(x + dx)) + self.grip.x, .y = @as(f32, @floatCast(y + dy)) + self.grip.y });
            switch (self.held) {
                .point => |index| ui.report(self.app.tools.movePoint(index, to)),
                // The pin follows the hand; it is put down, and its address asked for, when let go.
                .pin => |id| if (std.math.hypot(dx, dy) >= 4) {
                    self.marks.carried = .{ .id = id, .at = to };
                    c.gtk_widget_queue_draw(self.area);
                },
                .map => {},
            }
            return;
        }
        self.slideMap(.{ .x = @floatCast(dx), .y = @floatCast(dy) }, c.g_get_monotonic_time());
    }

    fn onDragEnd(gesture: ?*c.GtkGestureDrag, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        ui.report(self.view.dragging.set(false));
        self.motion.rested();
        const held = self.held;
        self.held = .map;
        if (self.marks.carried) |carried| {
            // The pin was dragged: it is put down where the hand let go.
            self.marks.carried = null;
            return ui.report(self.app.tools.move(carried.id, carried.at));
        }
        if (held == .point and std.math.hypot(dx, dy) >= 4) return;
        if (std.math.hypot(dx, dy) < 4) {
            // A press and release in place is a click: pick the place under it, or clear the selection.
            var x: f64 = 0;
            var y: f64 = 0;
            _ = c.gtk_gesture_drag_get_start_point(gesture, &x, &y);
            return self.click(.{ .x = @floatCast(x + dx), .y = @floatCast(y + dy) });
        }
        self.letGo(c.g_get_monotonic_time());
    }

    /// A press and release in place.
    fn click(self: *Gestures, spot: Point) void {
        const view = self.pick.scene() catch return;
        const tools = &self.app.tools;
        const mine: marks_mod.View = .{ .cam = view.cam, .size = view.size };
        const found = self.pick.at(view, spot);
        // Measuring has the clicks: each one is a point, and no card opens.
        if ((tools.measure.getUntracked() catch tools_mod.Measure{}).on) {
            if (found != .point) ui.report(tools.addPoint(self.marks.latLon(mine, spot)));
            return;
        }
        // "Move" was chosen on a pin's card: this click is where it goes.
        if (tools.card.getUntracked() catch null) |card| if (card.moving) {
            return ui.report(tools.move(card.id, self.marks.latLon(mine, spot)));
        };
        switch (found) {
            .dropped => |id| return ui.report(tools.openPin(id)),
            .world => |pin| return ui.report(self.app.world.openPin(pin)),
            .portland => |place| {
                // A pin whose card would open on top of it is brought out from under the card.
                const at = view.cam.toScreen(view.size, self.app.map.places[place].at);
                const covered = self.motion.covered_left;
                const hidden = covered > 0 and at.x < covered + 40 and at.y < card_reach;
                return ui.report(if (hidden) self.app.showOnMap(place) else self.app.select(place));
            },
            // Points are there only while measuring, which was answered above.
            .ground, .point => {},
        }
        // A click on the line of the other route switches to it.
        if (self.pick.otherRoute(view, spot)) |alternate| return ui.report(self.app.trips.chooseAlternate(alternate));
        // A name of the world's on the map is the place it names.
        if (self.ground.nameAt(view.cam, view.size, canvas.scale(self.area), spot)) |named| {
            const world = self.app.map.world;
            const where = world.latLon(world.fromUnit(.{ .x = named.u, .y = named.v }));
            var place: world_mod.Place = .{ .lat = where.lat, .lon = where.lon, .level = @floatCast(world.level(view.cam.zoom)) };
            place.name.set(named.text());
            place.kind.set(named.word());
            // Brought out from under the card it is about to open, when it would be there.
            const hidden = spot.x < self.motion.card_cover + 40 and spot.y < card_reach;
            return ui.report(self.app.world.openNamed(place, hidden));
        }
        ui.report(self.app.world.close());
        ui.report(tools.closeCard());
        ui.report(self.app.select(null));
    }

    fn onPressed(_: ?*c.GtkGestureClick, n_press: c_int, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        if (n_press == 2) of(data).motion.zoomBy(2, .{ .x = @floatCast(x), .y = @floatCast(y) });
    }

    fn onScrollBegin(_: ?*c.GtkEventControllerScroll, data: ?*anyopaque) callconv(.c) void {
        // Fingers on the trackpad stop a coasting or flying map, like a hand on it.
        of(data).motion.halt();
    }

    fn onScroll(controller: ?*c.GtkEventControllerScroll, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
        const mods = c.gtk_event_controller_get_current_event_state(@ptrCast(controller));
        of(data).scrolled(dx, dy, .{
            .trackpad = c.gtk_event_controller_scroll_get_unit(controller) == c.GDK_SCROLL_UNIT_SURFACE,
            .ctrl = mods & c.GDK_CONTROL_MASK != 0,
            .shift = mods & c.GDK_SHIFT_MASK != 0,
        }, c.g_get_monotonic_time());
        return 1;
    }

    /// What sent a scroll and which keys were down with it.
    const Scroll = struct { trackpad: bool = false, ctrl: bool = false, shift: bool = false };

    fn scrolled(self: *Gestures, dx: f64, dy: f64, how: Scroll, now: i64) void {
        ui.report(self.app.activate(self.view.index));
        const anchor = (self.view.pointer.getUntracked() catch null) orelse self.motion.centre();
        const cam = self.view.camera.getUntracked() catch return;
        if (how.trackpad) {
            // Two fingers on a trackpad: the map goes with them, pixel for pixel.
            self.motion.halt();
            if (how.ctrl) {
                self.motion.zoomNow(cam.zoom * @exp(@as(f32, @floatCast(-dy)) * 0.01), anchor);
            } else {
                self.slide_time = now;
                ui.report(self.view.moveTo(cam.panned(-dx, -dy)));
            }
            return;
        }
        // A mouse wheel, in clicks. It zooms at the pointer unless the user prefers it to move the map.
        const pans = (self.app.prefs.wheel.getUntracked() catch .zoom) == .pan;
        if (pans != how.ctrl) {
            self.motion.haltUnlessZooming();
            const notch = 90.0;
            const to = self.motion.heading().panned(if (how.shift) -dy * notch else -dx * notch, if (how.shift) 0 else -dy * notch);
            if (self.motion.calm()) ui.report(self.view.moveTo(to)) else self.motion.flyTo(to);
            return;
        }
        self.motion.zoomBy(@exp(@as(f32, @floatCast(-dy)) * 0.36), anchor);
    }

    /// The fingers left the trackpad still moving: the map coasts on.
    fn onDecelerate(_: ?*c.GtkEventControllerScroll, vx: f64, vy: f64, data: ?*anyopaque) callconv(.c) void {
        of(data).coast(vx, vy, c.g_get_monotonic_time());
    }

    fn coast(self: *Gestures, vx: f64, vy: f64, now: i64) void {
        const idle = @as(f32, @floatFromInt(now - self.slide_time)) / 1e6;
        if (idle > 0.08 or std.math.hypot(vx, vy) < 200) return;
        self.motion.fling(.{ .x = @floatCast(-vx), .y = @floatCast(-vy) });
    }

    fn pinchCentre(self: *Gestures, gesture: ?*c.GtkGesture) Point {
        var x: f64 = 0;
        var y: f64 = 0;
        if (c.gtk_gesture_get_bounding_box_center(gesture, &x, &y) == 0) return self.motion.centre();
        return .{ .x = @floatCast(x), .y = @floatCast(y) };
    }

    fn onPinchBegin(gesture: ?*c.GtkGesture, _: ?*c.GdkEventSequence, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.pinchBegan(self.pinchCentre(gesture));
    }

    fn pinchBegan(self: *Gestures, at: Point) void {
        self.motion.halt();
        self.pinch_from = self.view.camera.getUntracked() catch return;
        self.pinch_at = at;
        ui.report(self.app.activate(self.view.index));
    }

    /// Pinch: the ground between the fingers stays between the fingers, and
    /// follows them if they move while pinching.
    fn onPinch(gesture: ?*c.GtkGestureZoom, scale: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.pinched(self.pinchCentre(@ptrCast(gesture)), scale);
    }

    /// The fingers are `scale` times as far apart as when the pinch began, with `at` between them.
    fn pinched(self: *Gestures, at: Point, scale: f64) void {
        const size = self.view.size.getUntracked() catch return;
        const world = self.app.map.world;
        const zoom = std.math.clamp(self.pinch_from.zoom * @as(f32, @floatCast(scale)), world.zoomOf(geo.World.min_level), world.zoomOf(geo.World.max_level));
        const cam = self.pinch_from.zoomedAbout(size, self.pinch_at, zoom).panned(at.x - self.pinch_at.x, at.y - self.pinch_at.y);
        ui.report(self.view.moveTo(cam));
    }

    fn onMotion(_: ?*c.GtkEventControllerMotion, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).view.pointer.set(.{ .x = @floatCast(x), .y = @floatCast(y) }));
    }

    fn onLeave(_: ?*c.GtkEventControllerMotion, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).view.pointer.set(null));
    }

    fn onKey(_: ?*c.GtkEventControllerKey, keyval: c.guint, _: c.guint, mods: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        if (mods & (c.GDK_CONTROL_MASK | c.GDK_ALT_MASK) != 0) return 0;
        const target = self.motion.heading();
        const nudge = 140 / target.zoom;
        switch (keyval) {
            c.GDK_KEY_plus, c.GDK_KEY_equal, c.GDK_KEY_KP_Add => self.motion.zoomBy(1.6, self.motion.centre()),
            c.GDK_KEY_minus, c.GDK_KEY_underscore, c.GDK_KEY_KP_Subtract => self.motion.zoomBy(1.0 / 1.6, self.motion.centre()),
            c.GDK_KEY_Left => self.motion.flyTo(.{ .x = target.x - nudge, .y = target.y, .zoom = target.zoom }),
            c.GDK_KEY_Right => self.motion.flyTo(.{ .x = target.x + nudge, .y = target.y, .zoom = target.zoom }),
            c.GDK_KEY_Up => self.motion.flyTo(.{ .x = target.x, .y = target.y - nudge, .zoom = target.zoom }),
            c.GDK_KEY_Down => self.motion.flyTo(.{ .x = target.x, .y = target.y + nudge, .zoom = target.zoom }),
            c.GDK_KEY_0, c.GDK_KEY_Home => self.motion.flyTo(state.App.home),
            c.GDK_KEY_Menu => self.openMenuByKey(),
            c.GDK_KEY_F10 => if (mods & c.GDK_SHIFT_MASK != 0) self.openMenuByKey() else return 0,
            else => return 0,
        }
        ui.report(self.app.activate(self.view.index));
        return 1;
    }
};

const testing = @import("../testing.zig");
const mapdata = @import("../portland/mapdata.zig");
const route = @import("../trips/route.zig");

/// One map view with no window and nothing on it. Only what a handler does
/// after GTK has told it the numbers is run here: `motion.tick` is set as if
/// the frame callback were on, and the marks, the picker and the ground are never asked.
const Rig = struct {
    map: mapdata.Map,
    box: route.Box,
    host: testing.Host,
    app: state.App,
    view: state.Pane,
    motion: Motion,
    gestures: Gestures,

    const size: geo.Size = .{ .w = 900, .h = 700 };
    const centre: Point = .{ .x = 450, .y = 350 };
    /// A clock in microseconds, as GLib's.
    const t0: i64 = 5_000_000;
    const ms: i64 = 1000;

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
        rig.gestures = .{ .app = &rig.app, .view = &rig.view, .area = undefined, .motion = &rig.motion, .pick = undefined, .marks = undefined, .ground = undefined };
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

    fn closest(rig: *Rig) f32 {
        return rig.app.map.world.zoomOf(geo.World.max_level);
    }

    fn farthest(rig: *Rig) f32 {
        return rig.app.map.world.zoomOf(geo.World.min_level);
    }
};

fn expectCamera(want: Camera, got: Camera) !void {
    try std.testing.expectApproxEqAbs(want.x, got.x, 1e-6);
    try std.testing.expectApproxEqAbs(want.y, got.y, 1e-6);
    try std.testing.expectApproxEqRel(want.zoom, got.zoom, 1e-6);
}

/// The ground `spot` is under `at`, to a hundredth of a pixel.
fn expectUnder(spot: geo.World.Spot, at: Point, cam: Camera) !void {
    const now = cam.spotToScreen(Rig.size, spot);
    try std.testing.expectApproxEqAbs(at.x, now.x, 0.01);
    try std.testing.expectApproxEqAbs(at.y, now.y, 0.01);
}

test "a pinch keeps the ground between the fingers and follows them" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const fingers: Point = .{ .x = 300, .y = 200 };
    const spot = from.toSpot(Rig.size, fingers);

    try rig.app.activate(1);
    rig.motion.fling(.{ .x = 900, .y = 0 });
    rig.gestures.pinchBegan(fingers);
    // Fingers on the map stop it, and make this map the one in front.
    try std.testing.expect(!rig.motion.moving());
    try std.testing.expectEqual(0, try rig.app.active_pane.getUntracked());

    // Fingers twice as far apart, where they were: twice the zoom, same ground between them.
    rig.gestures.pinched(fingers, 2);
    try std.testing.expectEqual(from.zoom * 2, (try rig.cam()).zoom);
    try expectUnder(spot, fingers, try rig.cam());

    // The fingers moved while pinching: the ground went with them.
    const moved: Point = .{ .x = 340, .y = 250 };
    rig.gestures.pinched(moved, 3);
    try std.testing.expectEqual(from.zoom * 3, (try rig.cam()).zoom);
    try expectUnder(spot, moved, try rig.cam());

    // Each report is measured from where the pinch began, not from the last one.
    rig.gestures.pinched(fingers, 0.5);
    try std.testing.expectEqual(from.zoom * 0.5, (try rig.cam()).zoom);
    try expectUnder(spot, fingers, try rig.cam());
    rig.gestures.pinched(fingers, 1);
    try expectCamera(from, try rig.cam());
    // A pinch moves the map itself; no animation is started.
    try std.testing.expect(!rig.motion.moving());
}

test "a pinch stops at the closest and the farthest the map goes, still anchored" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const fingers: Point = .{ .x = 620, .y = 410 };
    const spot = from.toSpot(Rig.size, fingers);
    rig.gestures.pinchBegan(fingers);

    rig.gestures.pinched(fingers, 1e6);
    try std.testing.expectEqual(rig.closest(), (try rig.cam()).zoom);
    try expectUnder(spot, fingers, try rig.cam());
    // Pinching further in at the limit moves nothing.
    const held = try rig.cam();
    rig.gestures.pinched(fingers, 2e6);
    try expectCamera(held, try rig.cam());

    rig.gestures.pinched(fingers, 1e-9);
    try std.testing.expectEqual(rig.farthest(), (try rig.cam()).zoom);
}

test "two fingers on a trackpad move the map pixel for pixel and stop what was moving it" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const spot = from.toSpot(Rig.size, Rig.centre);
    rig.motion.flyTo(.{ .x = from.x + 5000, .y = from.y, .zoom = from.zoom });
    try rig.app.activate(1);

    rig.gestures.scrolled(30, -20, .{ .trackpad = true }, Rig.t0);
    try std.testing.expect(!rig.motion.moving());
    try std.testing.expectEqual(0, try rig.app.active_pane.getUntracked());
    try std.testing.expectEqual(Rig.t0, rig.gestures.slide_time);
    const now = try rig.cam();
    try std.testing.expectEqual(from.zoom, now.zoom);
    // What was in the middle is 30 px left and 20 px down of it.
    try expectUnder(spot, .{ .x = Rig.centre.x - 30, .y = Rig.centre.y + 20 }, now);
}

test "a trackpad pinch zooms at once about the pointer, or the middle when it is away" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const pointer: Point = .{ .x = 700, .y = 120 };
    Gestures.onMotion(null, pointer.x, pointer.y, &rig.gestures);
    try std.testing.expectEqual(pointer, (try rig.view.pointer.getUntracked()).?);
    const spot = from.toSpot(Rig.size, pointer);

    rig.gestures.scrolled(0, -50, .{ .trackpad = true, .ctrl = true }, Rig.t0);
    const in = try rig.cam();
    try std.testing.expectApproxEqRel(from.zoom * @exp(@as(f32, 0.5)), in.zoom, 1e-6);
    try expectUnder(spot, pointer, in);
    try std.testing.expect(!rig.motion.moving());
    // It is not a slide: lifting the fingers must not coast.
    try std.testing.expectEqual(0, rig.gestures.slide_time);

    // The same travel back out undoes it.
    rig.gestures.scrolled(0, 50, .{ .trackpad = true, .ctrl = true }, Rig.t0);
    try std.testing.expectApproxEqRel(from.zoom, (try rig.cam()).zoom, 1e-6);
    try expectUnder(spot, pointer, try rig.cam());

    Gestures.onLeave(null, &rig.gestures);
    try std.testing.expectEqual(null, try rig.view.pointer.getUntracked());
    const middle = (try rig.cam()).toSpot(Rig.size, Rig.centre);
    rig.gestures.scrolled(0, -50, .{ .trackpad = true, .ctrl = true }, Rig.t0);
    try expectUnder(middle, Rig.centre, try rig.cam());
}

test "a trackpad pinch at the map's limit holds the ground under the pointer" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const pointer: Point = .{ .x = 800, .y = 600 };
    Gestures.onMotion(null, pointer.x, pointer.y, &rig.gestures);
    rig.motion.zoomNow(rig.closest(), pointer);
    const held = try rig.cam();
    try std.testing.expectEqual(rig.closest(), held.zoom);
    // Further in than the map goes: nothing moves, and nothing slides out from under the pointer.
    for (0..5) |_| rig.gestures.scrolled(0, -40, .{ .trackpad = true, .ctrl = true }, Rig.t0);
    try expectCamera(held, try rig.cam());
}

test "a wheel click zooms toward the pointer, and clicks add up" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const pointer: Point = .{ .x = 200, .y = 500 };
    Gestures.onMotion(null, pointer.x, pointer.y, &rig.gestures);
    const step = @exp(@as(f32, 0.36));

    rig.gestures.scrolled(0, -1, .{}, Rig.t0);
    try std.testing.expect(rig.motion.moving());
    try std.testing.expectEqual(pointer, rig.motion.anim.?.zoom.anchor);
    try std.testing.expectApproxEqRel(from.zoom * step, rig.motion.anim.?.zoom.zoom, 1e-6);
    // A second click before the first has finished goes on from its target.
    rig.gestures.scrolled(0, -1, .{}, Rig.t0);
    try std.testing.expectApproxEqRel(from.zoom * step * step, rig.motion.anim.?.zoom.zoom, 1e-6);
    // A click the other way takes one back.
    rig.gestures.scrolled(0, 1, .{}, Rig.t0);
    try std.testing.expectApproxEqRel(from.zoom * step, rig.motion.anim.?.zoom.zoom, 1e-5);
    // The wheel only aims the zoom; the frames move the map.
    try expectCamera(from, try rig.cam());

    // However many clicks, no closer or farther than the map goes.
    for (0..40) |_| rig.gestures.scrolled(0, -1, .{}, Rig.t0);
    try std.testing.expectEqual(rig.closest(), rig.motion.anim.?.zoom.zoom);
    for (0..80) |_| rig.gestures.scrolled(0, 1, .{}, Rig.t0);
    try std.testing.expectEqual(rig.farthest(), rig.motion.anim.?.zoom.zoom);
}

test "a wheel click stops a coasting map and zooms from where it is" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    rig.motion.fling(.{ .x = 900, .y = 0 });
    rig.gestures.scrolled(0, -1, .{}, Rig.t0);
    try std.testing.expect(rig.motion.anim.? == .zoom);
    try std.testing.expectApproxEqRel(from.zoom * @exp(@as(f32, 0.36)), rig.motion.anim.?.zoom.zoom, 1e-6);
}

test "with animations off a wheel click zooms at once" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.app.prefs.system_calm.set(true);
    const from = try rig.cam();
    const spot = from.toSpot(Rig.size, Rig.centre);
    rig.gestures.scrolled(0, -1, .{}, Rig.t0);
    try std.testing.expect(!rig.motion.moving());
    try std.testing.expectApproxEqRel(from.zoom * @exp(@as(f32, 0.36)), (try rig.cam()).zoom, 1e-6);
    try expectUnder(spot, Rig.centre, try rig.cam());
}

test "the wheel moves the map with Control, or without it when that is preferred" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const notch = 90 / @as(f64, from.zoom);

    // Control and a click down: a flight one notch down the map.
    rig.gestures.scrolled(0, 1, .{ .ctrl = true }, Rig.t0);
    try std.testing.expect(rig.motion.moving());
    try expectCamera(.{ .x = from.x, .y = from.y + notch, .zoom = from.zoom }, rig.motion.heading());
    // A click takes hold from a flight: the next one is a notch from where the map is,
    // which has not moved yet, and not from where the first was taking it.
    rig.gestures.scrolled(0, 1, .{ .ctrl = true }, Rig.t0);
    try expectCamera(.{ .x = from.x, .y = from.y + notch, .zoom = from.zoom }, rig.motion.heading());
    // Shift turns the wheel sideways.
    rig.motion.halt();
    rig.gestures.scrolled(0, 1, .{ .ctrl = true, .shift = true }, Rig.t0);
    try expectCamera(.{ .x = from.x + notch, .y = from.y, .zoom = from.zoom }, rig.motion.heading());
    rig.motion.halt();

    // Preferred: the plain wheel moves the map and Control zooms.
    try rig.app.prefs.wheel.set(.pan);
    rig.gestures.scrolled(0, -1, .{}, Rig.t0);
    try expectCamera(.{ .x = from.x, .y = from.y - notch, .zoom = from.zoom }, rig.motion.heading());
    rig.motion.halt();
    rig.gestures.scrolled(0, -1, .{ .ctrl = true }, Rig.t0);
    try std.testing.expect(rig.motion.anim.? == .zoom);
    rig.motion.halt();

    // With animations off the map is simply put there.
    try rig.app.prefs.system_calm.set(true);
    rig.gestures.scrolled(0, 1, .{}, Rig.t0);
    try std.testing.expect(!rig.motion.moving());
    try expectCamera(.{ .x = from.x, .y = from.y + notch, .zoom = from.zoom }, try rig.cam());
}

test "fingers lifted from the trackpad still moving let the map coast the way it was going" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    rig.gestures.scrolled(12, 0, .{ .trackpad = true }, Rig.t0);
    // The slide took the camera east, and a coast of the same sign goes on east (`motion.zig` proves the coast).
    try std.testing.expect((try rig.cam()).x > from.x);

    // Too slow to be a flick.
    rig.gestures.coast(150, 0, Rig.t0 + 10 * Rig.ms);
    try std.testing.expect(!rig.motion.moving());
    // Fast, but the fingers had stopped before they lifted.
    rig.gestures.coast(900, 0, Rig.t0 + 200 * Rig.ms);
    try std.testing.expect(!rig.motion.moving());

    rig.gestures.coast(900, -300, Rig.t0 + 10 * Rig.ms);
    try std.testing.expectEqual(Point{ .x = -900, .y = 300 }, rig.motion.anim.?.fling);

    // Fingers back on the trackpad stop it.
    Gestures.onScrollBegin(null, &rig.gestures);
    try std.testing.expect(!rig.motion.moving());
}

test "a drag moves the map with the hand and measures its speed from the press" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const spot = from.toSpot(Rig.size, .{ .x = 600, .y = 400 });
    rig.motion.flyTo(.{ .x = from.x + 5000, .y = from.y, .zoom = from.zoom });

    try rig.gestures.holdMap(Rig.t0);
    try std.testing.expect(!rig.motion.moving());
    try expectCamera(from, rig.gestures.drag_from);

    // 16 ms on, the hand is 8 px right of the press, wherever on the map the press was.
    rig.gestures.slideMap(.{ .x = 8, .y = 0 }, Rig.t0 + 16 * Rig.ms);
    try expectUnder(spot, .{ .x = 608, .y = 400 }, try rig.cam());
    try std.testing.expectApproxEqRel(@as(f32, 0.6 * 8.0 / 0.016), rig.gestures.drag_velocity.x, 1e-4);
    try std.testing.expectEqual(0, rig.gestures.drag_velocity.y);

    // A report inside 4 ms still moves the map but is too short to time.
    const before = rig.gestures.drag_velocity;
    rig.gestures.slideMap(.{ .x = 9, .y = 2 }, Rig.t0 + 18 * Rig.ms);
    try expectUnder(spot, .{ .x = 609, .y = 402 }, try rig.cam());
    try std.testing.expectEqual(before, rig.gestures.drag_velocity);

    // A steady 500 px/s to the right and 250 px/s up: the measure settles on it.
    try rig.gestures.holdMap(Rig.t0);
    for (1..21) |n| {
        const f: f32 = @floatFromInt(n);
        rig.gestures.slideMap(.{ .x = 8 * f, .y = -4 * f }, Rig.t0 + @as(i64, @intCast(n)) * 16 * Rig.ms);
    }
    try std.testing.expectApproxEqRel(@as(f32, 500), rig.gestures.drag_velocity.x, 1e-3);
    try std.testing.expectApproxEqRel(@as(f32, -250), rig.gestures.drag_velocity.y, 1e-3);
    // Measured from where the map was when it was taken hold of again.
    try expectUnder(spot, .{ .x = 609 + 160, .y = 402 - 80 }, try rig.cam());
}

test "letting go of a moving map flicks it; a still or slow hand does not" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();

    // A short quick flick right, pressed far from the corner of the view.
    try rig.gestures.holdMap(Rig.t0);
    rig.gestures.slideMap(.{ .x = 10, .y = 0 }, Rig.t0 + 8 * Rig.ms);
    rig.gestures.slideMap(.{ .x = 24, .y = 0 }, Rig.t0 + 16 * Rig.ms);
    rig.gestures.letGo(Rig.t0 + 20 * Rig.ms);
    const v = rig.motion.anim.?.fling;
    try std.testing.expect(v.x > 1000 and v.x < 2000);
    try std.testing.expectEqual(0, v.y);

    // The hand stopped before it let go.
    try rig.gestures.holdMap(Rig.t0);
    rig.gestures.slideMap(.{ .x = 10, .y = 0 }, Rig.t0 + 8 * Rig.ms);
    rig.gestures.letGo(Rig.t0 + 150 * Rig.ms);
    try std.testing.expect(!rig.motion.moving());

    // A slow drag.
    try rig.gestures.holdMap(Rig.t0);
    for (1..11) |n| rig.gestures.slideMap(.{ .x = @floatFromInt(n), .y = 0 }, Rig.t0 + @as(i64, @intCast(n)) * 16 * Rig.ms);
    rig.gestures.letGo(Rig.t0 + 161 * Rig.ms);
    try std.testing.expect(!rig.motion.moving());

    // With animations off nothing coasts.
    try rig.app.prefs.system_calm.set(true);
    try rig.gestures.holdMap(Rig.t0);
    rig.gestures.slideMap(.{ .x = 30, .y = 0 }, Rig.t0 + 8 * Rig.ms);
    rig.gestures.letGo(Rig.t0 + 10 * Rig.ms);
    try std.testing.expect(!rig.motion.moving());
}

test "a second press zooms in toward it; a first press does nothing" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    Gestures.onPressed(null, 1, 100, 150, &rig.gestures);
    try std.testing.expect(!rig.motion.moving());
    Gestures.onPressed(null, 2, 100, 150, &rig.gestures);
    try std.testing.expectEqual(Point{ .x = 100, .y = 150 }, rig.motion.anim.?.zoom.anchor);
    try std.testing.expectEqual(from.zoom * 2, rig.motion.anim.?.zoom.zoom);
}

test "the keys zoom about the middle and nudge the map, and leave shortcuts alone" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const from = try rig.cam();
    const nudge = 140 / @as(f64, from.zoom);
    const self: *Gestures = &rig.gestures;

    try rig.app.activate(1);
    try std.testing.expectEqual(1, Gestures.onKey(null, c.GDK_KEY_plus, 0, 0, self));
    try std.testing.expectEqual(0, try rig.app.active_pane.getUntracked());
    try std.testing.expectEqual(Rig.centre, rig.motion.anim.?.zoom.anchor);
    try std.testing.expectApproxEqRel(from.zoom * 1.6, rig.motion.anim.?.zoom.zoom, 1e-6);
    try std.testing.expectEqual(1, Gestures.onKey(null, c.GDK_KEY_minus, 0, 0, self));
    try std.testing.expectApproxEqRel(from.zoom, rig.motion.anim.?.zoom.zoom, 1e-6);
    rig.motion.halt();

    try std.testing.expectEqual(1, Gestures.onKey(null, c.GDK_KEY_Right, 0, 0, self));
    try expectCamera(.{ .x = from.x + nudge, .y = from.y, .zoom = from.zoom }, rig.motion.heading());
    // Held down, each press goes on from where the map is heading.
    try std.testing.expectEqual(1, Gestures.onKey(null, c.GDK_KEY_Right, 0, 0, self));
    try expectCamera(.{ .x = from.x + 2 * nudge, .y = from.y, .zoom = from.zoom }, rig.motion.heading());
    try std.testing.expectEqual(1, Gestures.onKey(null, c.GDK_KEY_Up, 0, 0, self));
    try expectCamera(.{ .x = from.x + 2 * nudge, .y = from.y - nudge, .zoom = from.zoom }, rig.motion.heading());
    try std.testing.expectEqual(1, Gestures.onKey(null, c.GDK_KEY_Left, 0, 0, self));
    try std.testing.expectEqual(1, Gestures.onKey(null, c.GDK_KEY_Left, 0, 0, self));
    try std.testing.expectEqual(1, Gestures.onKey(null, c.GDK_KEY_Down, 0, 0, self));
    try expectCamera(from, rig.motion.heading());

    rig.motion.zoomNow(3, Rig.centre);
    try std.testing.expectEqual(1, Gestures.onKey(null, c.GDK_KEY_Home, 0, 0, self));
    try expectCamera(state.App.home, rig.motion.heading());
    rig.motion.halt();

    // With Control or Alt the key is someone else's, and so is any key not the map's.
    try std.testing.expectEqual(0, Gestures.onKey(null, c.GDK_KEY_plus, 0, c.GDK_CONTROL_MASK, self));
    try std.testing.expectEqual(0, Gestures.onKey(null, c.GDK_KEY_Left, 0, c.GDK_ALT_MASK, self));
    try std.testing.expectEqual(0, Gestures.onKey(null, c.GDK_KEY_a, 0, 0, self));
    try std.testing.expectEqual(0, Gestures.onKey(null, c.GDK_KEY_F10, 0, 0, self));
    try std.testing.expect(!rig.motion.moving());
}
