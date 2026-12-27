//! Its own file so there is one answer to "what is under this point", whoever asks.
//!
//! The order is the order things lie on the map, topmost first: the user's own
//! marks, places of the world, Portland's pins. A click, a press that takes
//! hold of something, and the menu all ask here.
const geo = @import("../geo.zig");
const mapdata = @import("../portland/mapdata.zig");
const pins = @import("../portland/pins.zig");
const route = @import("../trips/route.zig");
const state = @import("../state.zig");
const world_mod = @import("../places/world.zig");
const marks_mod = @import("marks.zig");
const Point = geo.Point;

pub const Found = union(enum) {
    /// Nothing that stands on the map. A route's line or a name may still be there.
    ground,
    /// A point of the measured line. Only while measuring.
    point: u8,
    dropped: u32,
    world: world_mod.Pin,
    portland: mapdata.PlaceIndex,
};

pub const Pick = struct {
    app: *state.App,
    view: *state.Pane,
    marks: *const marks_mod.Marks,

    /// The map as it is drawn now: what stands where follows from this.
    pub fn scene(self: *const Pick) !pins.View {
        return .{
            .map = self.app.map,
            .cam = try self.view.camera.getUntracked(),
            .size = try self.view.size.getUntracked(),
            .shown = try self.app.browse.matching.getUntracked(),
            .focused = try self.app.browse.focused.getUntracked(),
            .riding = (try self.app.looks.shown.getUntracked()).style == .transit,
            .selected = try self.app.browse.selected.getUntracked(),
            .hovered = try self.app.browse.hovered.getUntracked(),
            .saved = try self.app.browse.saved.getUntracked(),
            .in_trip = (try self.app.trips.sequence.getUntracked()).places(),
        };
    }

    pub fn at(self: *const Pick, view: pins.View, spot: Point) Found {
        const mine: marks_mod.View = .{ .cam = view.cam, .size = view.size };
        if (self.marks.hit(mine, spot)) |hit| return switch (hit) {
            .point => |index| .{ .point = index },
            .dropped => |id| .{ .dropped = id },
        };
        if (self.marks.worldPinAt(mine, spot)) |pin| return .{ .world = pin };
        if (state.Pane.pinsVisible(self.app.map.world, view.cam)) {
            if (pins.Layout.compute(view).hit(spot)) |place| return .{ .portland = place };
        }
        return .ground;
    }

    /// Whether the line of the route not on show passes under `spot`, and
    /// which it is (false the first, true the alternate).
    pub fn otherRoute(self: *const Pick, view: pins.View, spot: Point) ?bool {
        if (self.marks.otherWayAt(.{ .cam = view.cam, .size = view.size }, spot)) |alternate| return alternate;
        return self.otherRouteAt(view.cam.toWorld(view.size, spot), 9 / view.cam.zoom);
    }

    /// Which route (false the first, true the alternate) is the one not on show and
    /// passes within `reach` map metres of `spot`. Null when there is none.
    fn otherRouteAt(self: *const Pick, spot: Point, reach: f32) ?bool {
        const trips = &self.app.trips;
        const legs = trips.legs.getUntracked() catch return null;
        if (!legs.has_alternate or legs.stale) return null;
        var guard = trips.plan.read() catch return null;
        defer guard.deinit();
        const outcome = guard.value.* orelse return null;
        const plan = switch (outcome) {
            .ok => |*found| found,
            .err => return null,
        };
        // Where the two share a street the click is on both: that is not a choice.
        if (route.distanceToLine(plan.choice(legs.alternate).line, spot) <= reach) return null;
        if (route.distanceToLine(plan.choice(!legs.alternate).line, spot) > reach) return null;
        return !legs.alternate;
    }
};
