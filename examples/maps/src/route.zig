//! Directions, worked out on a worker thread.
//!
//! `load` is the worker side of the trip's `AsyncDerived`: it gets a `Request`
//! (plain data plus two things that outlive every job: the map and the graph box)
//! and returns a `Plan` that owns all of its memory. Nothing here touches the
//! reactive graph.
const std = @import("std");
const g = @import("reactive_graph");
const routing = @import("maps_routing");
const geo = @import("geo.zig");
const mapdata = @import("mapdata.zig");
const trip = @import("trip.zig");
const Map = mapdata.Map;
const Sequence = trip.Sequence;
const Leg = trip.Leg;

/// The street network, loaded by the first request that needs it. It must
/// outlive the worker, so `main` owns it. Only route loads touch it, and the
/// trip's `AsyncDerived` runs one load at a time, so it needs no lock.
pub const Box = struct {
    graph: ?routing.Graph = null,
    tried: bool = false,
    gpa: std.mem.Allocator = undefined,

    fn get(box: *Box, gpa: std.mem.Allocator) !?*const routing.Graph {
        if (!box.tried) {
            box.tried = true;
            box.gpa = gpa;
            box.graph = routing.Graph.portland(gpa) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => null,
            };
        }
        return if (box.graph) |*graph| graph else null;
    }

    /// Call after `Worker.deinit`.
    pub fn deinit(box: *Box) void {
        if (box.graph) |*graph| graph.deinit();
        box.* = .{};
    }
};

/// An alternate this many times slower than the first route, or worse, is not offered.
const max_slower = 1.5;

pub const Request = struct {
    box: *Box,
    map: *const Map,
    /// Counts requests, so a plan can be told from the one before it.
    serial: u32,
    seq: Sequence,
    /// What the visits that are plain points are called.
    names: trip.Trips.Names = @splat(trip.text(trip.Label, "")),
    options: routing.Options,
    delay_ms: u32 = 0,
};

pub const Step = struct {
    /// Which leg of the trip this step belongs to.
    leg: u8,
    maneuver: routing.Maneuver,
    /// Where the step starts, in map metres.
    at: geo.Point,
    text_bytes: [96]u8 = undefined,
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

/// One way to make the trip: its line, its legs, its turn list and a
/// time-stamped track along it.
pub const Choice = struct {
    /// Polylines in map metres, indexed by `Leg.first` and `Leg.count`.
    line: []geo.Point = &.{},
    legs: [trip.max_stops - 1]Leg = @splat(.{}),
    steps: []Step = &.{},
    track: []routing.TrackPoint = &.{},
    /// The same way has the same number each time it is worked out. Never 0.
    id: u64 = 1,

    fn deinit(choice: *Choice, gpa: std.mem.Allocator) void {
        gpa.free(choice.line);
        gpa.free(choice.steps);
        gpa.free(choice.track);
        choice.* = .{};
    }
};

pub const Plan = struct {
    gpa: std.mem.Allocator,
    serial: u32,
    seq: Sequence,
    options: routing.Options,
    primary: Choice = .{},
    /// A second way, when the network offers one for at least one leg.
    alternate: ?Choice = null,

    pub fn deinit(plan: *Plan) void {
        plan.primary.deinit(plan.gpa);
        if (plan.alternate) |*other| other.deinit(plan.gpa);
    }

    pub fn choice(plan: *const Plan, alternate: bool) *const Choice {
        if (alternate) if (plan.alternate) |*other| return other;
        return &plan.primary;
    }
};

/// Walking pace between a door and the street, in metres a second (4.8 km/h, the router's own).
const door_walk_speed = 4.8 / 3.6;
/// Seconds between points of the track.
const track_interval = 2.0;

pub fn distance(a: geo.Point, b: geo.Point) f32 {
    return std.math.hypot(a.x - b.x, a.y - b.y);
}

/// How far `p` is from a polyline, in the line's own units.
pub fn distanceToLine(line: []const geo.Point, p: geo.Point) f32 {
    var best = std.math.floatMax(f32);
    if (line.len == 1) return distance(line[0], p);
    for (line[0..line.len -| 1], line[@min(1, line.len)..]) |a, b| {
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        const len2 = dx * dx + dy * dy;
        const t = if (len2 == 0) 0 else std.math.clamp(((p.x - a.x) * dx + (p.y - a.y) * dy) / len2, 0, 1);
        best = @min(best, distance(.{ .x = a.x + dx * t, .y = a.y + dy * t }, p));
    }
    return best;
}

const Builder = struct {
    gpa: std.mem.Allocator,
    map: *const Map,
    line: std.ArrayList(geo.Point) = .empty,
    steps: std.ArrayList(Step) = .empty,
    track: std.ArrayList(routing.TrackPoint) = .empty,
    legs: [trip.max_stops - 1]Leg = @splat(.{}),
    elapsed: f64 = 0,

    fn deinit(b: *Builder) void {
        b.line.deinit(b.gpa);
        b.steps.deinit(b.gpa);
        b.track.deinit(b.gpa);
    }

    /// Adds one routed leg from door `from` to door `to`.
    fn add(b: *Builder, index: usize, from: geo.Point, to: geo.Point, to_name: []const u8, found: *const routing.Route) !void {
        const map = b.map;
        var leg: Leg = .{ .state = .routed, .first = @intCast(b.line.items.len) };
        // The line starts and ends at the two doors, joined to the street network between.
        try b.line.ensureUnusedCapacity(b.gpa, found.points.len + 2);
        b.line.appendAssumeCapacity(from);
        for (found.points) |p| b.line.appendAssumeCapacity(toMap(map, found, p));
        b.line.appendAssumeCapacity(to);
        leg.count = @intCast(b.line.items.len - leg.first);
        // Count the walk between each door and the street as well, so a leg is never
        // shorter than the straight line between its two places.
        const line = b.line.items[leg.first..];
        const doors = if (found.points.len == 0) distance(from, to) else distance(from, line[1]) + distance(line[line.len - 2], to);
        leg.metres = @as(f32, @floatCast(found.distance_m)) + doors;
        leg.seconds = @as(f32, @floatCast(found.eta_s)) + doors / door_walk_speed;
        b.legs[index] = leg;

        try b.steps.ensureUnusedCapacity(b.gpa, found.steps.len);
        for (found.steps) |step| {
            var out: Step = .{ .leg = @intCast(index), .maneuver = step.maneuver, .at = toMap(map, found, found.points[step.first_point]) };
            var buf: [96]u8 = undefined;
            if (step.maneuver == .arrive) {
                out.at = to;
                out.setText(std.fmt.bufPrint(&buf, "Arrive at {s}", .{to_name}) catch "Arrive");
            } else out.setText(step.instruction);
            b.steps.appendAssumeCapacity(out);
        }

        const samples = try found.sampleTrail(b.gpa, track_interval);
        defer b.gpa.free(samples);
        try b.track.ensureUnusedCapacity(b.gpa, samples.len);
        for (samples) |sample| b.track.appendAssumeCapacity(.{ .at = sample.at, .elapsed_s = b.elapsed + sample.elapsed_s });
        b.elapsed += found.eta_s;
    }

    fn finish(b: *Builder) !Choice {
        var out: Choice = .{ .legs = b.legs };
        errdefer out.deinit(b.gpa);
        out.line = try b.line.toOwnedSlice(b.gpa);
        var hash = std.hash.Wyhash.init(0);
        const samples = @min(out.line.len, 24);
        for (0..samples) |n| {
            const at = out.line[n * (out.line.len - 1) / @max(1, samples - 1)];
            hash.update(std.mem.asBytes(&[2]i32{ @intFromFloat(@round(at.x)), @intFromFloat(@round(at.y)) }));
        }
        hash.update(std.mem.asBytes(&@as(u64, out.line.len)));
        out.id = hash.final() | 1;
        out.steps = try b.steps.toOwnedSlice(b.gpa);
        out.track = try b.track.toOwnedSlice(b.gpa);
        return out;
    }
};

fn toMap(map: *const Map, found: *const routing.Route, p: routing.Point) geo.Point {
    const at = found.projection.latLon(p);
    return map.fromLatLon(.{ .lat = at.lat, .lon = at.lon });
}

/// The worker side.
pub fn load(control: g.Control, req: *const Request) anyerror!Plan {
    // The test delay, slept in short pieces so a closed trip lets go of its thread.
    // A trip with nothing to route is not delayed: there is nothing to watch.
    const delay = if (req.seq.len < 2) 0 else req.delay_ms;
    var waited: u32 = 0;
    while (waited < delay) : (waited += 10) {
        try control.check();
        try control.io.sleep(.fromMilliseconds(@min(10, delay - waited)), .awake);
    }
    return work(control, control.gpa, req);
}

fn work(control: ?g.Control, gpa: std.mem.Allocator, req: *const Request) !Plan {
    const map = req.map;
    const seq = &req.seq;
    var out: Plan = .{ .gpa = gpa, .serial = req.serial, .seq = req.seq, .options = req.options };
    errdefer out.deinit();
    if (seq.len < 2) return out;
    const graph = try req.box.get(gpa);

    var first: Builder = .{ .gpa = gpa, .map = map };
    defer first.deinit();
    var second: Builder = .{ .gpa = gpa, .map = map };
    defer second.deinit();
    var any_alternate = false;
    for (0..seq.len - 1) |i| {
        if (control) |c| try c.check();
        const state: Leg.State = state: {
            const start = seq.at[i] orelse break :state .unknown_place;
            const end = seq.at[i + 1] orelse break :state .unknown_place;
            // A bundled place stands at its door; a plain point stands where it was put.
            const a = if (seq.place[i]) |from| map.places[from].at else map.fromLatLon(.{ .lat = start.lat, .lon = start.lon });
            const b = if (seq.place[i + 1]) |to| map.places[to].at else map.fromLatLon(.{ .lat = end.lat, .lon = end.lon });
            // Two visits to one place in a row: nothing to travel.
            if (std.meta.eql(seq.place[i], seq.place[i + 1]) and std.meta.eql(start, end)) break :state .routed;
            const network = graph orelse break :state .no_route;
            var found = network.routeLatLon(gpa, .{ .lat = start.lat, .lon = start.lon }, .{ .lat = end.lat, .lon = end.lon }, req.options) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => break :state .no_route,
            };
            defer found.deinit();
            const name = if (seq.place[i + 1]) |to| map.places[to].name else req.names[i + 1].slice();
            try first.add(i, a, b, name, &found);
            var other = network.alternate(gpa, &found, req.options) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => null,
            };
            if (other) |*route| {
                defer route.deinit();
                // A second way is worth offering only if it is not much slower.
                if (route.eta_s <= found.eta_s * max_slower) {
                    any_alternate = true;
                    try second.add(i, a, b, name, route);
                } else try second.add(i, a, b, name, &found);
            } else try second.add(i, a, b, name, &found);
            continue;
        };
        for ([_]*Builder{ &first, &second }) |b| b.legs[i] = .{ .state = state, .first = @intCast(b.line.items.len) };
    }
    out.primary = try first.finish();
    if (any_alternate) out.alternate = try second.finish();
    return out;
}

test "a plan has a line, turn-by-turn steps, a track and, downtown, an alternate" {
    const t = std.testing;
    var map = try Map.load(t.allocator, Map.embedded);
    defer map.deinit();
    var box: Box = .{};
    defer box.deinit();
    var seq: Sequence = .{ .len = 3 };
    const names = [_][]const u8{ "Powell's City of Books", "Shake Shack", "Multnomah Whiskey Library" };
    for (names, 0..) |name, i| {
        seq.id[i] = @intCast(i + 1);
        for (map.places, 0..) |place, n| {
            if (std.mem.eql(u8, place.name, name)) seq.place[i] = @intCast(n);
        }
        try t.expect(seq.place[i] != null);
        const here = map.latLon(map.places[seq.place[i].?].at);
        seq.at[i] = .{ .lat = here.lat, .lon = here.lon };
    }
    var out = try work(null, t.allocator, &.{ .box = &box, .map = &map, .serial = 7, .seq = seq, .options = .{} });
    defer out.deinit();
    try t.expectEqual(7, out.serial);
    const main = &out.primary;
    for (main.legs[0..2], seq.place[0..2], seq.place[1..3]) |leg, from, to| {
        try t.expectEqual(.routed, leg.state);
        try t.expect(leg.count >= 2 and leg.first + leg.count <= main.line.len);
        // A leg counts the walk from door to street, so it is never shorter than the straight line.
        try t.expect(leg.metres >= distance(map.places[from.?].at, map.places[to.?].at) - 0.5);
    }
    try t.expect(main.steps.len >= 4);
    try t.expectEqual(.head, main.steps[0].maneuver);
    try t.expect(std.mem.startsWith(u8, main.steps[main.steps.len - 1].text(), "Arrive at Multnomah"));
    for (main.steps) |step| try t.expect(step.text_len != 0 and map.bounds.contains(step.at));
    // The track runs forward in time for the whole trip.
    try t.expect(main.track.len > 10);
    for (main.track[0 .. main.track.len - 1], main.track[1..]) |a, b| try t.expect(b.elapsed_s >= a.elapsed_s);
    // A second way exists here, and it is a different line.
    const other = out.alternate.?;
    try t.expect(other.line.len != main.line.len or !std.mem.eql(u8, std.mem.sliceAsBytes(other.line), std.mem.sliceAsBytes(main.line)));
}
