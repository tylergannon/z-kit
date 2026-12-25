//! Defines the trip fixtures used to observe store projections.
const s = @import("../root.zig");

const Stop = struct { id: u32, note: i32 = 0, coord: i32 = 12 };
pub const Stops = s.Vec(Stop, 8);
pub const Mode = union(enum) { walking, driving: struct { avoid_tolls: bool = false, height: u16 = 140 } };
pub const Trip = struct {
    stops: Stops = .{},
    mode: Mode = .walking,
    address: ?Stop = null,
    pub const store_options = .{ .stops = .{ .key = .id } };
};

pub fn visits(ids: []const u32) Stops {
    var list: Stops = .{};
    for (ids) |id| list.append(.{ .id = id, .note = @intCast(id) }) catch unreachable;
    return list;
}

pub const Watch = struct {
    field: s.Field(i32),
    runs: usize = 0,
    value: ?i32 = null,
    membership: ?s.Subfield(s.Store(Trip), .stops) = null,

    pub fn run(self: *Watch) anyerror!void {
        if (self.membership) |list| try list.trackMembership();
        self.value = try self.field.tryGet();
        self.runs += 1;
    }
};

pub const Journey = struct {
    id: u32,
    stops: Stops,
    local: u32 = 0,
    pub const store_options = .{ .stops = .{ .key = .id }, .local = .{ .skip = true } };
};
pub const Journeys = struct {
    trips: s.Vec(Journey, 4) = .{},
    pub const store_options = .{ .trips = .{ .key = .id } };
};
