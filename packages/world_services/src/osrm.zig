const std = @import("std");
const types = @import("types.zig");
const net = @import("client.zig");
const Allocator = std.mem.Allocator;
const Arena = std.heap.ArenaAllocator;
const LatLon = types.LatLon;

pub const Mode = enum {
    driving,
    cycling,
    walking,

    fn endpoint(self: Mode, options: net.Client.Options) []const u8 {
        return switch (self) {
            .driving => options.osrm_driving_url,
            .cycling => options.osrm_cycling_url,
            .walking => options.osrm_walking_url,
        };
    }
};

pub const Stop = struct {
    position: LatLon,
    name: []const u8 = "",
};

pub const ManeuverKind = enum {
    depart,
    arrive,
    turn,
    merge,
    fork,
    on_ramp,
    off_ramp,
    end_of_road,
    new_name,
    @"continue",
    notification,
    roundabout,
    rotary,
    roundabout_turn,
    exit_roundabout,
    exit_rotary,
    unknown,
};

pub const ManeuverModifier = enum {
    uturn,
    sharp_right,
    right,
    slight_right,
    straight,
    slight_left,
    left,
    sharp_left,
};

pub const Maneuver = struct {
    kind: ManeuverKind = .unknown,
    modifier: ?ManeuverModifier = null,
    exit: ?u32 = null,
    bearing_after: u16 = 0,
};

/// OSRM may omit toll classes even when a route uses a toll road.
pub const TollEvidence = enum { unknown, reported };

pub const Step = struct {
    position: LatLon,
    road_name: []const u8,
    travel_mode: []const u8,
    instruction: []const u8,
    distance_m: f64,
    duration_s: f64,
    maneuver: Maneuver = .{},
    toll: TollEvidence = .unknown,
};

pub const Waypoint = struct {
    /// The snapped road position, when reported by OSRM.
    position: ?LatLon,
    /// Distance from the requested stop to the snapped position.
    distance_m: f64,
};

pub const Leg = struct {
    distance_m: f64,
    duration_s: f64,
    steps: []const Step,
};

pub const Route = struct {
    distance_m: f64,
    duration_s: f64,
    geometry: []const LatLon,
    legs: []const Leg,
};

pub const Results = struct {
    /// The OSRM duration estimate is without live traffic.
    pub const traffic_included = false;

    arena: Arena,
    mode: Mode,
    routes: []const Route,
    /// OSRM snaps in input order, including repeat stops. Empty if omitted.
    waypoints: []const Waypoint = &.{},

    pub fn deinit(self: *Results) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

pub const max_stops = 25;

pub fn route(client: *net.Client, mode: Mode, stops: []const Stop, cancel: ?*const net.CancelFlag) net.Error!Results {
    try client.checkCancellation(cancel);
    const url = try routeUrl(client.allocator, mode.endpoint(client.options), stops);
    defer client.allocator.free(url);
    const reply = try client.get(client.allocator, .osrm, url, cancel);
    defer client.allocator.free(reply.body);
    var result = parseResponse(client.allocator, mode, stops, reply.body) catch |err| {
        client.reportParseFailure(.osrm, err);
        return err;
    };
    errdefer result.deinit();
    try client.checkCancellation(cancel);
    client.cacheSuccess(.osrm, url, reply);
    return result;
}

fn routeUrl(allocator: Allocator, endpoint: []const u8, stops: []const Stop) net.Error![]u8 {
    try validateStops(stops);
    try types.validateEndpoint(endpoint);
    var url: std.Io.Writer.Allocating = .init(allocator);
    errdefer url.deinit();
    url.writer.print("{s}/", .{std.mem.trimEnd(u8, endpoint, "/")}) catch return error.OutOfMemory;
    for (stops, 0..) |stop, index| {
        if (index != 0) url.writer.writeByte(';') catch return error.OutOfMemory;
        url.writer.print("{d:.6},{d:.6}", .{ stop.position.lon, stop.position.lat }) catch return error.OutOfMemory;
    }
    url.writer.writeAll("?alternatives=true&steps=true&overview=full&geometries=polyline6&generate_hints=false") catch
        return error.OutOfMemory;
    return url.toOwnedSlice();
}

fn validateStops(stops: []const Stop) net.Error!void {
    if (stops.len < 2 or stops.len > max_stops) return error.InvalidInput;
    for (stops) |stop| if (!stop.position.valid()) return error.InvalidInput;
}

const WireManeuver = struct {
    type: []const u8,
    modifier: ?[]const u8 = null,
    bearing_after: u16,
    location: [2]f64,
    exit: ?u32 = null,
};

const WireIntersection = struct { classes: ?[]const []const u8 = null };

const WireStep = struct {
    name: []const u8,
    ref: []const u8 = "",
    mode: []const u8,
    distance: f64,
    duration: f64,
    maneuver: WireManeuver,
    intersections: ?[]const WireIntersection = null,
};

const WireLeg = struct { distance: f64, duration: f64, steps: []const WireStep };
const WireRoute = struct { distance: f64, duration: f64, geometry: []const u8, legs: []const WireLeg };
const WireWaypoint = struct { distance: f64, location: ?[2]f64 = null };
const Wire = struct { code: []const u8, routes: ?[]const WireRoute = null, waypoints: ?[]const WireWaypoint = null };

/// Parse OSRM JSON using the original stop names and order.
pub fn parseResponse(allocator: Allocator, mode: Mode, stops: []const Stop, json: []const u8) net.Error!Results {
    try validateStops(stops);
    var arena = Arena.init(allocator);
    errdefer arena.deinit();
    const a = arena.allocator();
    const wire = std.json.parseFromSliceLeaky(Wire, a, json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidResponse;

    if (eq(wire.code, "NoRoute") or eq(wire.code, "NoSegment")) return error.NoRoute;
    if (!eq(wire.code, "Ok")) return error.Unavailable;
    const waypoints = if (wire.waypoints) |points| try parseWaypoints(a, points, stops.len) else &.{};
    const routes = wire.routes orelse return error.InvalidResponse;
    if (routes.len == 0) return error.NoRoute;
    const parsed = try a.alloc(Route, routes.len);
    for (routes, parsed) |r, *result| {
        if (r.legs.len != stops.len - 1 or !quantity(r.distance) or !quantity(r.duration))
            return error.InvalidResponse;
        const legs = try a.alloc(Leg, r.legs.len);
        for (r.legs, legs, stops[1..]) |leg, *output, destination| {
            if (!quantity(leg.distance) or !quantity(leg.duration)) return error.InvalidResponse;
            output.* = .{
                .distance_m = leg.distance,
                .duration_s = leg.duration,
                .steps = try parseSteps(a, mode, leg.steps, destination.name),
            };
        }
        result.* = .{
            .distance_m = r.distance,
            .duration_s = r.duration,
            .geometry = try decodePolyline6(a, r.geometry),
            .legs = legs,
        };
    }
    return .{ .arena = arena, .mode = mode, .routes = parsed, .waypoints = waypoints };
}

fn parseWaypoints(a: Allocator, points: []const WireWaypoint, stop_count: usize) net.Error![]const Waypoint {
    if (points.len != stop_count) return error.InvalidResponse;
    const parsed = try a.alloc(Waypoint, points.len);
    errdefer a.free(parsed);
    for (points, parsed) |point, *output| {
        if (!quantity(point.distance)) return error.InvalidResponse;
        // Avoid silently routing from a distant snap, such as a point offshore.
        if (point.distance > 1_000) return error.NoRoute;
        output.* = .{
            .position = if (point.location) |location|
                LatLon.fromLonLat(&location) orelse return error.InvalidResponse
            else
                null,
            .distance_m = point.distance,
        };
    }
    return parsed;
}

fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn quantity(value: f64) bool {
    return std.math.isFinite(value) and value >= 0;
}

fn parseSteps(a: Allocator, mode: Mode, steps: []const WireStep, destination: []const u8) net.Error![]const Step {
    if (steps.len == 0) return error.InvalidResponse;
    const parsed = try a.alloc(Step, steps.len);
    var count: usize = 0;
    for (steps) |step| {
        if (!quantity(step.distance) or !quantity(step.duration)) return error.InvalidResponse;
        if (!modeMatches(mode, step.mode)) return error.Unavailable;
        const position = LatLon.fromLonLat(&step.maneuver.location) orelse return error.InvalidResponse;
        const road = if (step.name.len != 0) step.name else step.ref;
        const turn: Maneuver = .{
            .kind = maneuverEnum(ManeuverKind, step.maneuver.type) orelse .unknown,
            .modifier = if (step.maneuver.modifier) |modifier| maneuverEnum(ManeuverModifier, modifier) else null,
            .exit = step.maneuver.exit,
            .bearing_after = step.maneuver.bearing_after,
        };
        const toll = tollEvidence(step.intersections orelse &.{}, turn.kind);
        const previous_mode = if (count != 0) parsed[count - 1].travel_mode else "";
        if (count != 0 and eq(previous_mode, step.mode) and parsed[count - 1].toll == toll and isMicroSegment(step.distance, road, turn)) {
            parsed[count - 1].distance_m += step.distance;
            parsed[count - 1].duration_s += step.duration;
            continue;
        }
        const text = try instruction(a, turn, road, destination, step.mode, previous_mode);
        parsed[count] = .{
            .position = position,
            .road_name = road,
            .travel_mode = step.mode,
            .instruction = if (toll == .reported) try std.fmt.allocPrint(a, "{s}. Toll reported.", .{text}) else text,
            .distance_m = step.distance,
            .duration_s = step.duration,
            .maneuver = turn,
            .toll = toll,
        };
        count += 1;
    }
    return parsed[0..count];
}

fn maneuverEnum(comptime T: type, raw: []const u8) ?T {
    var buffer: [32]u8 = undefined;
    if (raw.len > buffer.len) return null;
    const name = buffer[0..raw.len];
    for (raw, name) |ch, *out| out.* = if (ch == ' ') '_' else ch;
    return std.meta.stringToEnum(T, name);
}

fn tollEvidence(intersections: []const WireIntersection, kind: ManeuverKind) TollEvidence {
    if (kind == .arrive) return .unknown;
    for (intersections) |intersection| {
        for (intersection.classes orelse &.{}) |class| {
            if (eq(class, "toll")) return .reported;
        }
    }
    return .unknown;
}

fn modeMatches(mode: Mode, travel_mode: []const u8) bool {
    // Transfers can legitimately use a different kind of infrastructure.
    if (eq(travel_mode, "ferry") or eq(travel_mode, "train")) return true;
    if (mode == .cycling and (eq(travel_mode, "pushing bike") or eq(travel_mode, "walking"))) return true;
    return eq(@tagName(mode), travel_mode);
}

fn isMicroSegment(distance: f64, road: []const u8, turn: Maneuver) bool {
    if (road.len != 0 or distance > 25) return false;
    if (turn.kind != .@"continue" and turn.kind != .new_name and turn.kind != .turn) return false;
    return turn.modifier == .straight or turn.modifier == .slight_left or turn.modifier == .slight_right;
}

fn instruction(a: Allocator, turn: Maneuver, road: []const u8, destination: []const u8, mode: []const u8, previous_mode: []const u8) Allocator.Error![]const u8 {
    if (turn.kind == .arrive) {
        if (destination.len != 0) return std.fmt.allocPrint(a, "Arrive at {s}", .{destination});
        return "Arrive at your destination";
    }
    if (eq(mode, "ferry")) {
        const action = if (eq(previous_mode, "ferry")) "Continue on the ferry" else "Take the ferry";
        return if (road.len == 0) action else std.fmt.allocPrint(a, "{s} ({s})", .{ action, road });
    }
    if (turn.kind == .notification and eq(previous_mode, "ferry")) {
        return if (road.len == 0) "Leave the ferry" else std.fmt.allocPrint(a, "Leave the ferry and continue on {s}", .{road});
    }
    const side: []const u8 = switch (turn.modifier orelse .straight) {
        .left, .slight_left, .sharp_left => "left",
        .right, .slight_right, .sharp_right => "right",
        .straight, .uturn => "",
    };
    const heading: []const u8, const onto: []const u8 = switch (turn.kind) {
        .depart => .{ try std.fmt.allocPrint(a, "Head {s}", .{cardinal(turn.bearing_after)}), " on " },
        .arrive => unreachable,
        .roundabout, .rotary, .roundabout_turn => .{
            if (turn.exit) |exit|
                try std.fmt.allocPrint(a, "At the roundabout, take exit {d}", .{exit})
            else if (turn.kind == .roundabout_turn and side.len != 0)
                try std.fmt.allocPrint(a, "At the roundabout, turn {s}", .{side})
            else
                "Enter the roundabout",
            " onto ",
        },
        .exit_roundabout, .exit_rotary => .{ "Exit the roundabout", " onto " },
        .on_ramp => .{ if (side.len != 0) try std.fmt.allocPrint(a, "Take the ramp on the {s}", .{side}) else "Take the ramp", " onto " },
        .off_ramp => .{ if (side.len != 0) try std.fmt.allocPrint(a, "Take the exit on the {s}", .{side}) else "Take the exit", " onto " },
        .merge => .{ "Merge", " onto " },
        .fork => .{ if (side.len != 0) try std.fmt.allocPrint(a, "Keep {s}", .{side}) else "Continue at the fork", " onto " },
        .turn, .end_of_road, .@"continue", .new_name, .notification, .unknown => .{
            try turnAction(a, turn, side),
            if (turn.kind == .@"continue" or turn.kind == .notification) " on " else " onto ",
        },
    };
    return if (road.len == 0) heading else std.fmt.allocPrint(a, "{s}{s}{s}", .{ heading, onto, road });
}

fn turnAction(a: Allocator, turn: Maneuver, side: []const u8) Allocator.Error![]const u8 {
    if (turn.modifier == .uturn) return "Make a U-turn";
    if (side.len == 0) return "Continue";
    const verb: []const u8 = if (turn.modifier == .sharp_left or turn.modifier == .sharp_right)
        "Turn sharply"
    else if (turn.modifier == .slight_left or turn.modifier == .slight_right or turn.kind == .new_name)
        "Bear"
    else
        "Turn";
    return std.fmt.allocPrint(a, "{s} {s}", .{ verb, side });
}

fn cardinal(bearing: u16) []const u8 {
    const directions = [_][]const u8{ "north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest" };
    return directions[(@as(usize, bearing) + 22) / 45 % directions.len];
}

/// Caller owns the decoded route points.
pub fn decodePolyline6(allocator: Allocator, encoded: []const u8) net.Error![]LatLon {
    if (encoded.len == 0) return error.InvalidResponse;
    var points: std.ArrayList(LatLon) = .empty;
    errdefer points.deinit(allocator);
    var cursor: usize = 0;
    var lat: i64 = 0;
    var lon: i64 = 0;
    while (cursor < encoded.len) {
        lat += try decodeDelta(encoded, &cursor);
        lon += try decodeDelta(encoded, &cursor);
        if (@abs(lat) > 90_000_000 or @abs(lon) > 180_000_000) return error.InvalidResponse;
        try points.append(allocator, .{
            .lat = @as(f64, @floatFromInt(lat)) / 1_000_000,
            .lon = @as(f64, @floatFromInt(lon)) / 1_000_000,
        });
    }
    return points.toOwnedSlice(allocator);
}

fn decodeDelta(encoded: []const u8, cursor: *usize) net.Error!i64 {
    var value: u32 = 0;
    for (0..6) |chunk| {
        if (cursor.* == encoded.len) return error.InvalidResponse;
        const ch = encoded[cursor.*];
        cursor.* += 1;
        if (ch < 63 or ch > 126) return error.InvalidResponse;
        const bits = ch - 63;
        value |= @as(u32, bits & 31) << @intCast(chunk * 5);
        if (bits & 32 == 0) {
            const magnitude: i64 = value >> 1;
            return if (value & 1 == 0) magnitude else -magnitude - 1;
        }
    }
    return error.InvalidResponse;
}

test "routing URL selects separate profile graphs and preserves ordered duplicate stops" {
    const a = std.testing.allocator;
    const stops = [_]Stop{
        .{ .position = .{ .lat = 48.85, .lon = 2.29 } },
        .{ .position = .{ .lat = 48.86, .lon = 2.33 } },
        .{ .position = .{ .lat = 48.85, .lon = 2.29 } },
    };
    const defaults = [_][]const u8{
        "https://router.project-osrm.org/route/v1/driving/",
        "https://routing.openstreetmap.de/routed-bike/route/v1/driving/",
        "https://routing.openstreetmap.de/routed-foot/route/v1/driving/",
    };
    const overrides: net.Client.Options = .{
        .osrm_driving_url = "http://127.0.0.1:8000/route/v1/car/",
        .osrm_cycling_url = "http://127.0.0.1:8000/route/v1/bike",
        .osrm_walking_url = "http://127.0.0.1:8000/route/v1/foot/",
    };
    const overridden_prefixes = [_][]const u8{
        "http://127.0.0.1:8000/route/v1/car/",
        "http://127.0.0.1:8000/route/v1/bike/",
        "http://127.0.0.1:8000/route/v1/foot/",
    };
    const suffix = "2.290000,48.850000;2.330000,48.860000;2.290000,48.850000?alternatives=true&steps=true&overview=full&geometries=polyline6&generate_hints=false";
    for ([_]Mode{ .driving, .cycling, .walking }, defaults, overridden_prefixes) |mode, default, overridden| {
        const url = try routeUrl(a, mode.endpoint(.{}), &stops);
        defer a.free(url);
        try std.testing.expectEqualStrings(default, url[0 .. url.len - suffix.len]);
        try std.testing.expectEqualStrings(suffix, url[default.len..]);

        const local_url = try routeUrl(a, mode.endpoint(overrides), &stops);
        defer a.free(local_url);
        try std.testing.expectEqualStrings(overridden, local_url[0 .. local_url.len - suffix.len]);
        try std.testing.expectEqualStrings(suffix, local_url[overridden.len..]);
    }
}

test "unnamed micro-segments fold into the preceding instruction without hiding a turn" {
    const testing = std.testing;
    var arena = Arena.init(testing.allocator);
    defer arena.deinit();
    const steps = [_]WireStep{
        .{ .name = "Avenue Anatole France", .mode = "driving", .distance = 100, .duration = 10, .maneuver = .{
            .type = "depart",
            .bearing_after = 0,
            .location = .{ 2.29, 48.85 },
        } },
        .{ .name = "", .mode = "driving", .distance = 7, .duration = 2, .maneuver = .{
            .type = "turn",
            .modifier = "slight right",
            .bearing_after = 10,
            .location = .{ 2.29, 48.851 },
        } },
        .{ .name = "", .mode = "driving", .distance = 20, .duration = 2, .maneuver = .{
            .type = "turn",
            .modifier = "right",
            .bearing_after = 90,
            .location = .{ 2.29, 48.852 },
        } },
        .{ .name = "Rue de Rivoli", .mode = "driving", .distance = 0, .duration = 0, .maneuver = .{
            .type = "arrive",
            .bearing_after = 0,
            .location = .{ 2.30, 48.852 },
        } },
    };
    const parsed = try parseSteps(arena.allocator(), .driving, &steps, "Louvre Museum");
    try testing.expectEqual(@as(usize, 3), parsed.len);
    try testing.expectEqualStrings("Head north on Avenue Anatole France", parsed[0].instruction);
    try testing.expectEqual(@as(f64, 107), parsed[0].distance_m);
    try testing.expectEqual(@as(f64, 12), parsed[0].duration_s);
    try testing.expectEqualStrings("Turn right", parsed[1].instruction);
    try testing.expectEqualStrings("Arrive at Louvre Museum", parsed[2].instruction);

    var toll_steps = steps;
    toll_steps[1].intersections = &.{.{ .classes = &.{"toll"} }};
    const separated = try parseSteps(arena.allocator(), .driving, &toll_steps, "Louvre Museum");
    try testing.expectEqual(@as(usize, 4), separated.len);
    try testing.expectEqual(TollEvidence.unknown, separated[0].toll);
    try testing.expectEqual(TollEvidence.reported, separated[1].toll);
    try testing.expectEqualStrings("Bear right. Toll reported.", separated[1].instruction);
}

test "distant or malformed waypoint snaps fail before a route is returned" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.NoRoute, parseWaypoints(a, &.{.{ .distance = 1_001, .location = .{ 2, 48 } }}, 1));
    try std.testing.expectError(error.InvalidResponse, parseWaypoints(a, &.{.{ .distance = 12, .location = .{ 185, 48 } }}, 1));
    const points = try parseWaypoints(a, &.{.{ .distance = 12 }}, 1);
    defer a.free(points);
    try std.testing.expectEqual(Waypoint{ .position = null, .distance_m = 12 }, points[0]);
}
