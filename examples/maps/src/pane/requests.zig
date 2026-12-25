//! Its own file so whoever sends the map somewhere needs neither the pane nor GTK.
//!
//! What the rest of the app may ask of the map in front: a place, a spot, a
//! part of the map, anywhere on the planet. Each write is a new request; the
//! active pane's `motion.zig` answers it.
const g = @import("reactive_graph");
const geo = @import("../geo.zig");
const PlaceIndex = @import("../portland/mapdata.zig").PlaceIndex;

/// `serial` makes asking for the same spot twice a new request.
pub const Jump = struct { lat: f64, lon: f64, level: f32, serial: u32 };
pub const Area = struct { rect: geo.Rect, serial: u32 };

pub const Requests = struct {
    /// The place most recently asked to be brought into view.
    goto: g.RwSignal(?PlaceIndex),
    /// A spot on the map (a street, a turn) asked to be brought into view.
    look_at: g.RwSignal(?geo.Point),
    /// A part of the map asked to be fitted into view.
    show_area: g.RwSignal(?Area),
    /// Somewhere on the planet to fly the active map to: a typed city or coordinates.
    jump: g.RwSignal(?Jump),

    pub fn init(owner: g.Owner) !Requests {
        return .{ .goto = try .new(owner, null), .look_at = try .new(owner, null), .show_area = try .new(owner, null), .jump = try .new(owner, null) };
    }

    /// Flies the active map to a spot anywhere on the planet.
    pub fn jumpTo(ask: *const Requests, lat: f64, lon: f64, level: f32) !void {
        const serial = if (try ask.jump.getUntracked()) |last| last.serial +% 1 else 0;
        try ask.jump.set(.{ .lat = lat, .lon = lon, .level = level, .serial = serial });
    }

    /// Asks the active pane to bring a spot on the map into view.
    pub fn lookAt(ask: *const Requests, at: geo.Point) !void {
        try ask.look_at.set(at);
    }

    /// Asks the active pane to fit a box of the map into view.
    pub fn showArea(ask: *const Requests, whole: geo.Rect) !void {
        const serial = if (try ask.show_area.getUntracked()) |last| last.serial +% 1 else 0;
        try ask.show_area.set(.{ .rect = whole, .serial = serial });
    }
};
