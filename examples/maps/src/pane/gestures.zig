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
        self.motion.halt();
        self.drag_from = self.view.camera.getUntracked() catch return;
        self.drag_last = .{ .x = @floatCast(x), .y = @floatCast(y) };
        self.drag_velocity = .{};
        self.drag_time = c.g_get_monotonic_time();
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
        const from = self.drag_from;
        const off: Point = .{ .x = @floatCast(dx), .y = @floatCast(dy) };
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
        const now = c.g_get_monotonic_time();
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
        ui.report(self.view.moveTo(from.panned(off.x, off.y)));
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
        const idle = @as(f32, @floatFromInt(c.g_get_monotonic_time() - self.drag_time)) / 1e6;
        const v = self.drag_velocity;
        if (idle < 0.08 and std.math.hypot(v.x, v.y) > 200) self.motion.fling(v);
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
        const self = of(data);
        ui.report(self.app.activate(self.view.index));
        const anchor = (self.view.pointer.getUntracked() catch null) orelse self.motion.centre();
        const mods = c.gtk_event_controller_get_current_event_state(@ptrCast(controller));
        const ctrl = mods & c.GDK_CONTROL_MASK != 0;
        const cam = self.view.camera.getUntracked() catch return 1;
        if (c.gtk_event_controller_scroll_get_unit(controller) == c.GDK_SCROLL_UNIT_SURFACE) {
            // Two fingers on a trackpad: the map goes with them, pixel for pixel.
            self.motion.halt();
            if (ctrl) {
                self.motion.zoomNow(cam.zoom * @exp(@as(f32, @floatCast(-dy)) * 0.01), anchor);
            } else {
                self.slide_time = c.g_get_monotonic_time();
                ui.report(self.view.moveTo(cam.panned(-dx, -dy)));
            }
            return 1;
        }
        // A mouse wheel, in clicks. It zooms at the pointer unless the user prefers it to move the map.
        const pans = (self.app.prefs.wheel.getUntracked() catch .zoom) == .pan;
        if (pans != ctrl) {
            self.motion.haltUnlessZooming();
            const shift = mods & c.GDK_SHIFT_MASK != 0;
            const notch = 90.0;
            const to = self.motion.heading().panned(if (shift) -dy * notch else -dx * notch, if (shift) 0 else -dy * notch);
            if (self.motion.calm()) ui.report(self.view.moveTo(to)) else self.motion.flyTo(to);
            return 1;
        }
        self.motion.zoomBy(@exp(@as(f32, @floatCast(-dy)) * 0.36), anchor);
        return 1;
    }

    /// The fingers left the trackpad still moving: the map coasts on.
    fn onDecelerate(_: ?*c.GtkEventControllerScroll, vx: f64, vy: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const idle = @as(f32, @floatFromInt(c.g_get_monotonic_time() - self.slide_time)) / 1e6;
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
        self.motion.halt();
        self.pinch_from = self.view.camera.getUntracked() catch return;
        self.pinch_at = self.pinchCentre(gesture);
        ui.report(self.app.activate(self.view.index));
    }

    /// Pinch: the ground between the fingers stays between the fingers, and
    /// follows them if they move while pinching.
    fn onPinch(gesture: ?*c.GtkGestureZoom, scale: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const size = self.view.size.getUntracked() catch return;
        const world = self.app.map.world;
        const at = self.pinchCentre(@ptrCast(gesture));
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
