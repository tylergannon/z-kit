//! Directions for a trip that leaves the bundled map, from the routing service.
//!
//! `load` is the worker side of the trip's service `Action`: it gets a `Request`
//! of plain data and returns a `Plan` that owns its memory. A newer request
//! calls this one back through `control`. Nothing here touches the reactive graph.
const std = @import("std");
const g = @import("reactive_graph");
const ws = @import("world_services");
const routing = @import("maps_routing");
const geo = @import("geo.zig");
const trip = @import("trip.zig");
const Sequence = trip.Sequence;
const Leg = trip.Leg;
const Spot = geo.World.Spot;

pub const Action = g.Action(Request, Plan);
pub const LatLon = ws.LatLon;
pub const ServiceRoute = ws.osrm.Route;
pub const ServiceLeg = ws.osrm.Leg;
pub const ServiceStep = ws.osrm.Step;

/// Who answers. In the app it is `world_services`; a test puts its own function here.
pub const Backend = struct {
    client: ?*ws.Client = null,
    /// Added before every call, to watch overlapping ones. `ZKIT_MAPS_SERVICE_DELAY_MS`.
    delay_ms: u32 = 0,
    route: *const fn (g.Control, *const Request) anyerror!Plan = byService,
};

pub const Request = struct {
    backend: Backend,
    world: geo.World,
    /// Counts requests, so a plan can be told from the one before it.
    serial: u32,
    /// Every visit has its `at`.
    seq: Sequence,
    mode: routing.Mode,
    names: trip.Trips.Names,
};

/// Why there are no directions, in the service's own terms made plain.
pub const Failure = enum {
    none,
    offline,
    /// The service knows no way between these visits by this means.
    no_route,
    /// It answers too many people right now.
    busy,
    slow,
    unavailable,
    /// Its answer was more than this app takes in one piece.
    too_long,
    /// A visit is a bundled place this map no longer has.
    unknown_place,

    pub fn of(err: anyerror) Failure {
        return switch (err) {
            error.Offline => .offline,
            error.NoRoute => .no_route,
            error.RateLimited => .busy,
            error.Timeout => .slow,
            error.ResponseTooLarge => .too_long,
            else => .unavailable,
        };
    }
};

/// The picture beside a turn.
pub const Icon = enum {
    head,
    straight,
    slight_left,
    slight_right,
    left,
    right,
    sharp_left,
    sharp_right,
    u_turn,
    roundabout,
    merge,
    ramp,
    ferry,
    arrive,

    pub fn of(maneuver: routing.Maneuver) Icon {
        return switch (maneuver) {
            inline else => |tag| @field(Icon, @tagName(tag)),
        };
    }

    /// The picture for a turn as the service describes it. One it does not
    /// describe gets the plain "carry on" arrow, never a wrong turn.
    pub fn from(turn: ws.osrm.Maneuver, travel_mode: []const u8) Icon {
        if (std.mem.eql(u8, travel_mode, "ferry") and turn.kind != .arrive) return .ferry;
        const side: ?bool = if (turn.modifier) |m| switch (m) {
            .sharp_left, .left, .slight_left => true,
            .sharp_right, .right, .slight_right => false,
            .straight, .uturn => null,
        } else null;
        const leaning: Icon = if (side) |left| (if (left) .slight_left else .slight_right) else .straight;
        return switch (turn.kind) {
            .depart => .head,
            .arrive => .arrive,
            .roundabout, .rotary, .roundabout_turn, .exit_roundabout, .exit_rotary => .roundabout,
            .merge => .merge,
            .on_ramp, .off_ramp => if (side == null) .ramp else leaning,
            // A fork, or a road that changes its name on a bend, is kept to one side of, not turned into.
            .fork, .new_name => leaning,
            .turn, .end_of_road, .@"continue", .notification, .unknown => if (turn.modifier) |m| switch (m) {
                .uturn => .u_turn,
                .sharp_left => .sharp_left,
                .left => .left,
                .slight_left => .slight_left,
                .straight => .straight,
                .slight_right => .slight_right,
                .right => .right,
                .sharp_right => .sharp_right,
            } else .straight,
        };
    }
};

pub const Step = struct {
    /// Which leg of the trip this step belongs to.
    leg: u8,
    icon: Icon,
    /// Where the step starts, in the map's own units.
    at: Spot,
    /// How far this step goes before the next one.
    metres: f32,
    text_bytes: [160]u8 = undefined,
    text_len: u8 = 0,

    pub fn text(step: *const Step) []const u8 {
        return step.text_bytes[0..step.text_len];
    }

    fn setText(step: *Step, raw: []const u8) void {
        var len = @min(raw.len, step.text_bytes.len);
        // Never cut a UTF-8 sequence in half.
        while (len > 0 and len < raw.len and (raw[len] & 0xC0) == 0x80) len -= 1;
        @memcpy(step.text_bytes[0..len], raw[0..len]);
        step.text_len = @intCast(len);
    }
};

/// One way to make the trip.
pub const Choice = struct {
    /// The whole line in the map's own units. `x` runs on unbroken across the
    /// date line, so two neighbours are never a planet apart.
    line: []Spot = &.{},
    legs: [trip.max_stops - 1]Leg = @splat(.{}),
    steps: []Step = &.{},
    metres: f32 = 0,
    seconds: f32 = 0,
    /// The same road has the same number, whichever place the service lists it in. Never 0.
    id: u64 = 1,
    /// The box round the line.
    x0: f64 = 0,
    y0: f64 = 0,
    x1: f64 = 0,
    y1: f64 = 0,

    fn deinit(choice: *Choice, gpa: std.mem.Allocator) void {
        gpa.free(choice.line);
        gpa.free(choice.steps);
        choice.* = .{};
    }
};

pub const Plan = struct {
    gpa: std.mem.Allocator,
    serial: u32,
    seq: Sequence,
    mode: routing.Mode,
    primary: Choice = .{},
    alternate: ?Choice = null,
    /// Where the road is nearest each visit, when the service said, and how far
    /// off that is. The visit stays where it was put; this is not road.
    gaps: [trip.max_stops]?Gap = @splat(null),

    pub const Gap = struct { road: Spot, metres: f32 };

    pub fn deinit(plan: *Plan) void {
        plan.primary.deinit(plan.gpa);
        if (plan.alternate) |*other| other.deinit(plan.gpa);
    }

    pub fn choice(plan: *const Plan, alternate: bool) *const Choice {
        if (alternate) if (plan.alternate) |*other| return other;
        return &plan.primary;
    }
};

/// The worker side.
pub fn load(control: g.Control, req: *const Request) anyerror!Plan {
    var waited: u32 = 0;
    while (waited < req.backend.delay_ms) : (waited += 10) {
        try control.check();
        try control.io.sleep(.fromMilliseconds(@min(10, req.backend.delay_ms - waited)), .awake);
    }
    try control.check();
    return req.backend.route(control, req);
}

fn byService(control: g.Control, req: *const Request) anyerror!Plan {
    const client = req.backend.client orelse return error.Unavailable;
    var stops: [trip.max_stops]ws.osrm.Stop = undefined;
    const n = req.seq.len;
    for (stops[0..n], req.seq.at[0..n], req.names[0..n]) |*stop, at, *name| {
        const here = at orelse return error.InvalidInput;
        stop.* = .{ .position = .{ .lat = here.lat, .lon = here.lon }, .name = name.slice() };
    }
    var results = try ws.osrm.route(client, switch (req.mode) {
        .walking => .walking,
        .cycling => .cycling,
        .driving => .driving,
    }, stops[0..n], control.flag);
    defer results.deinit();
    return planOf(control.gpa, req, results.routes, results.waypoints);
}

/// The plan for what the service sent: its first route, and its second when it sent one.
pub fn planOf(gpa: std.mem.Allocator, req: *const Request, routes: []const ws.osrm.Route, waypoints: []const ws.osrm.Waypoint) !Plan {
    if (routes.len == 0) return error.NoRoute;
    var out: Plan = .{ .gpa = gpa, .serial = req.serial, .seq = req.seq, .mode = req.mode };
    errdefer out.deinit();
    // The service may leave these out, whole or one by one.
    if (waypoints.len == req.seq.len) for (waypoints, out.gaps[0..waypoints.len]) |snap, *gap| {
        const road = snap.position orelse continue;
        if (!(snap.distance_m >= 0)) continue;
        gap.* = .{ .road = req.world.fromLatLon(.{ .lat = road.lat, .lon = road.lon }), .metres = @floatCast(snap.distance_m) };
    };
    out.primary = try choiceOf(gpa, req.world, &routes[0]);
    if (routes.len > 1) out.alternate = try choiceOf(gpa, req.world, &routes[1]);
    return out;
}

fn choiceOf(gpa: std.mem.Allocator, world: geo.World, found: *const ws.osrm.Route) !Choice {
    var out: Choice = .{ .metres = @floatCast(found.distance_m), .seconds = @floatCast(found.duration_s) };
    errdefer out.deinit(gpa);
    out.line = try gpa.alloc(Spot, found.geometry.len);
    for (out.line, found.geometry, 0..) |*spot, at, i| {
        spot.* = world.fromLatLon(.{ .lat = at.lat, .lon = at.lon });
        if (i != 0) spot.x = world.nearest(out.line[i - 1].x, spot.x);
        if (i == 0) {
            out.x0 = spot.x;
            out.x1 = spot.x;
            out.y0 = spot.y;
            out.y1 = spot.y;
        } else {
            out.x0 = @min(out.x0, spot.x);
            out.x1 = @max(out.x1, spot.x);
            out.y0 = @min(out.y0, spot.y);
            out.y1 = @max(out.y1, spot.y);
        }
    }
    // The road's own number: its length and where it runs, at points spread along it.
    var hash = std.hash.Wyhash.init(0);
    const samples = @min(out.line.len, 24);
    for (0..samples) |n| {
        const at = found.geometry[n * (found.geometry.len - 1) / @max(1, samples - 1)];
        hash.update(std.mem.asBytes(&[2]i32{ @intFromFloat(@round(at.lat * 1e4)), @intFromFloat(@round(at.lon * 1e4)) }));
    }
    hash.update(std.mem.asBytes(&@as(i64, @intFromFloat(@round(found.distance_m / 10)))));
    out.id = hash.final() | 1;
    var count: usize = 0;
    for (found.legs) |leg| count += leg.steps.len;
    out.steps = try gpa.alloc(Step, count);
    var next: usize = 0;
    for (found.legs, 0..) |leg, i| {
        if (i < out.legs.len) out.legs[i] = .{ .state = .routed, .metres = @floatCast(leg.distance_m), .seconds = @floatCast(leg.duration_s) };
        for (leg.steps) |step| {
            const slot = &out.steps[next];
            next += 1;
            slot.* = .{
                .leg = @intCast(@min(i, out.legs.len - 1)),
                .icon = .from(step.maneuver, step.travel_mode),
                .at = world.fromLatLon(.{ .lat = step.position.lat, .lon = step.position.lon }),
                .metres = @floatCast(step.distance_m),
            };
            slot.setText(step.instruction);
        }
    }
    return out;
}

/// How far `p` is from the line, in the line's own units. The line is taken
/// round the planet to the side `p` is on.
pub fn distanceToLine(world: geo.World, line: []const Spot, p: Spot) f64 {
    if (line.len == 0) return std.math.inf(f64);
    const shift = world.nearest(p.x, line[0].x) - line[0].x;
    const px = p.x - shift;
    var best = std.math.inf(f64);
    if (line.len == 1) return std.math.hypot(line[0].x - px, line[0].y - p.y);
    for (line[0 .. line.len - 1], line[1..]) |a, b| {
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        const len2 = dx * dx + dy * dy;
        const along = if (len2 == 0) 0 else std.math.clamp(((px - a.x) * dx + (p.y - a.y) * dy) / len2, 0, 1);
        best = @min(best, std.math.hypot(a.x + dx * along - px, a.y + dy * along - p.y));
    }
    return best;
}

// ---- tests ----

const t = std.testing;

/// A reply as the service sends it, cut down to two turns. The road has a name in another script.
const small_reply =
    \\{"code":"Ok","waypoints":[{"distance":3.0,"location":[-120.2,38.50003]},{"distance":4.0,"location":[-120.95,40.70004]}],"routes":[
    \\{"distance":1200.5,"duration":300.0,"geometry":"_p~iF~ps|U_ulLnnqC","legs":[{"distance":1200.5,"duration":300.0,"steps":[
    \\{"name":"渋谷通り","mode":"driving","distance":800.0,"duration":200.0,"maneuver":{"type":"depart","bearing_after":0,"location":[-120.2,38.5]}},
    \\{"name":"Rue de Rivoli","mode":"driving","distance":400.5,"duration":100.0,"maneuver":{"type":"turn","modifier":"sharp left","bearing_after":90,"location":[-120.95,40.7]}},
    \\{"name":"","mode":"driving","distance":0,"duration":0,"maneuver":{"type":"arrive","bearing_after":0,"location":[-120.95,40.7]}}
    \\]}]}]}
;

test "a reply becomes a line, legs and turns in plain words with a picture each" {
    const stops = [_]ws.osrm.Stop{ .{ .position = .{ .lat = 38.5, .lon = -120.2 }, .name = "Start" }, .{ .position = .{ .lat = 40.7, .lon = -120.95 }, .name = "Café Zürich" } };
    var results = try ws.osrm.parseResponse(t.allocator, .driving, &stops, small_reply);
    defer results.deinit();
    var seq: Sequence = .{ .len = 2, .far = true };
    seq.at[0] = .{ .lat = 38.5, .lon = -120.2 };
    seq.at[1] = .{ .lat = 40.7, .lon = -120.95 };
    const world: geo.World = .init(45.52, -122.67);
    const req: Request = .{ .backend = .{}, .world = world, .serial = 7, .seq = seq, .mode = .driving, .names = @splat(trip.text(trip.Label, "")) };
    var plan = try planOf(t.allocator, &req, results.routes, results.waypoints);
    defer plan.deinit();
    try t.expectEqual(null, plan.alternate);
    const way = plan.choice(true);
    try t.expectEqual(2, way.line.len);
    try t.expectApproxEqAbs(1200.5, way.metres, 0.01);
    try t.expectEqual(.routed, way.legs[0].state);
    try t.expectApproxEqAbs(300, way.legs[0].seconds, 0.01);
    try t.expectEqual(3, way.steps.len);
    try t.expectEqualStrings("Head north on 渋谷通り", way.steps[0].text());
    try t.expectEqual(.head, way.steps[0].icon);
    try t.expectEqualStrings("Turn sharply left onto Rue de Rivoli", way.steps[1].text());
    try t.expectEqual(.sharp_left, way.steps[1].icon);
    try t.expectEqualStrings("Arrive at Café Zürich", way.steps[2].text());
    try t.expectEqual(.arrive, way.steps[2].icon);
    // The turn stands where the service put it.
    const back = world.latLon(way.steps[1].at);
    try t.expectApproxEqAbs(40.7, back.lat, 1e-6);
    try t.expectApproxEqAbs(-120.95, back.lon, 1e-6);
    // The service put each visit on a road 3 and 4 metres off; that is kept, and the visits stay put.
    try t.expectApproxEqAbs(3, plan.gaps[0].?.metres, 0.01);
    try t.expectApproxEqAbs(4, plan.gaps[1].?.metres, 0.01);
    try t.expectEqual(null, plan.gaps[2]);
    try t.expectEqual(seq.at[1], plan.seq.at[1]);
    try t.expect(way.id != 0);
    // The box holds the line.
    try t.expect(way.x0 <= way.line[1].x and way.line[0].x <= way.x1);
}

test "every kind of turn the service describes has its picture, and an unknown one never turns" {
    const from = Icon.from;
    try t.expectEqual(.roundabout, from(.{ .kind = .roundabout, .modifier = .right, .exit = 2 }, "driving"));
    try t.expectEqual(.roundabout, from(.{ .kind = .exit_rotary }, "driving"));
    try t.expectEqual(.slight_right, from(.{ .kind = .fork, .modifier = .slight_right }, "driving"));
    try t.expectEqual(.slight_left, from(.{ .kind = .off_ramp, .modifier = .left }, "driving"));
    try t.expectEqual(.ramp, from(.{ .kind = .on_ramp }, "driving"));
    try t.expectEqual(.merge, from(.{ .kind = .merge, .modifier = .slight_left }, "driving"));
    try t.expectEqual(.u_turn, from(.{ .kind = .turn, .modifier = .uturn }, "driving"));
    try t.expectEqual(.slight_left, from(.{ .kind = .new_name, .modifier = .left }, "driving"));
    try t.expectEqual(.right, from(.{ .kind = .end_of_road, .modifier = .right }, "walking"));
    try t.expectEqual(.sharp_left, from(.{ .kind = .turn, .modifier = .sharp_left }, "cycling"));
    try t.expectEqual(.straight, from(.{ .kind = .@"continue" }, "driving"));
    try t.expectEqual(.straight, from(.{}, "driving"));
    try t.expectEqual(.ferry, from(.{ .kind = .turn, .modifier = .left }, "ferry"));
    try t.expectEqual(.arrive, from(.{ .kind = .arrive }, "ferry"));
    try t.expectEqual(.left, Icon.of(.left));
}

test "a line across the date line stays in one piece" {
    const world: geo.World = .init(45.52, -122.67);
    const geometry = [_]ws.LatLon{ .{ .lat = -16.8, .lon = 179.9 }, .{ .lat = -16.8, .lon = -179.9 } };
    const found: ws.osrm.Route = .{ .distance_m = 21_000, .duration_s = 900, .geometry = &geometry, .legs = &.{} };
    var way = try choiceOf(t.allocator, world, &found);
    defer way.deinit(t.allocator);
    try t.expect(@abs(way.line[1].x - way.line[0].x) < world.width() / 100);
    // A point beside it is near it from either side of the line.
    const beside = world.fromLatLon(.{ .lat = -16.8, .lon = -179.95 });
    try t.expect(distanceToLine(world, way.line, beside) < world.width() / 10_000);
}

test "failures are told apart" {
    try t.expectEqual(.offline, Failure.of(error.Offline));
    try t.expectEqual(.no_route, Failure.of(error.NoRoute));
    try t.expectEqual(.busy, Failure.of(error.RateLimited));
    try t.expectEqual(.slow, Failure.of(error.Timeout));
    try t.expectEqual(.too_long, Failure.of(error.ResponseTooLarge));
    try t.expectEqual(.unavailable, Failure.of(error.InvalidResponse));
}
