//! A simulated GPS trail along the trip's route.
//!
//! There is no GPS here, so a timer plays the part of one: it walks the route's
//! time-stamped track and sends each position into a `Stream`. One effect drains
//! the stream into the recorded trail, which the maps draw and which can be
//! exported as GPX. Stopping, or closing the app, disposes the recording's own
//! Owner; that removes the timer and drops anything still unread in the stream.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const routing = @import("maps_routing");
const geo = @import("../geo.zig");
const mapdata = @import("../portland/mapdata.zig");
const trip = @import("trip.zig");
const far_mod = @import("far.zig");

pub const Fix = struct {
    at: routing.LatLon,
    elapsed_s: f64,
};

pub const Status = enum { idle, recording, finished };

/// How much faster than life the simulated walk plays.
pub const speed = 30;
/// A route that would take longer than this to play at that speed plays faster, to end in this long.
pub const longest_play_s = 90;

/// How much faster than life a route of this many seconds plays.
pub fn speedFor(route_s: f64) f64 {
    return @max(speed, @ceil(route_s / longest_play_s));
}
/// Milliseconds between simulated fixes.
const tick_ms = 100;

pub const Trail = struct {
    gpa: std.mem.Allocator,
    map: *const mapdata.Map,
    trips: *trip.Trips,
    owner: g.Owner,

    /// The input: whether a recording should be running.
    wanted: g.RwSignal(bool),
    status: g.RwSignal(Status),
    /// How many fixes have been recorded. The trail itself is `points`; read it after this.
    count: g.RwSignal(u32),
    /// The recorded trail in map metres, for drawing.
    points: std.ArrayList(geo.Point) = .empty,
    /// The trail of a route beyond the bundled map, in the map's own units at
    /// full precision. `x` runs on unbroken across the date line, as the route's line does.
    spots: std.ArrayList(geo.World.Spot) = .empty,
    /// The same trail as time-stamped coordinates, for export.
    track: std.ArrayList(routing.TrackPoint) = .empty,
    session: ?Session = null,
    /// When the recording on hand began, as Unix seconds, for the GPX time stamps.
    started_unix: u64 = 0,

    const Session = struct {
        owner: g.Owner,
        stream: g.Stream(Fix),
        /// The route's track as it was when recording began. A later edit to the trip does not bend it.
        source: []routing.TrackPoint,
        /// The route leaves the bundled map: its trail is kept as `spots`.
        far: bool,
        /// How much faster than life this one plays.
        speed: f64,
        clock: f64 = 0,
        timer: c.guint = 0,
    };

    /// `trail` must stay at this address.
    pub fn init(trail: *Trail, gpa: std.mem.Allocator, owner: g.Owner, map: *const mapdata.Map, trips: *trip.Trips) !void {
        trail.* = .{
            .gpa = gpa,
            .map = map,
            .trips = trips,
            .owner = owner,
            .wanted = try .new(owner, false),
            .status = try .new(owner, .idle),
            .count = try .new(owner, 0),
        };
        // Immediate, so a request made before the first turn of the loop is not missed.
        _ = try g.watch(owner, trail, wantedOf, follow, true);
        _ = try g.watch(owner, trail, routeOf, routeChanged, false);
    }

    /// Call after the parent owner is disposed.
    pub fn deinit(trail: *Trail) void {
        trail.points.deinit(trail.gpa);
        trail.spots.deinit(trail.gpa);
        trail.track.deinit(trail.gpa);
    }

    // ---- inputs: what event handlers may call ----

    pub fn record(trail: *Trail, on: bool) !void {
        if (try trail.wanted.getUntracked() != on) try trail.wanted.set(on);
    }

    // ---- the recording ----

    fn wantedOf(trail: *Trail) anyerror!bool {
        return trail.wanted.get();
    }

    /// Which directions are on show: another route, the other way of two, or none.
    fn routeOf(trail: *Trail) anyerror!u32 {
        const legs = try trail.trips.legs.get();
        return if (legs.none) 0 else legs.generation +% 1;
    }

    /// The route on show is no longer the one the trail followed. A trail along
    /// a road that is not on the map any more would be a lie, and one carried on
    /// along the new road would be two walks spliced: it is put away, whole.
    fn routeChanged(trail: *Trail, now: u32, was: ?u32) anyerror!void {
        // Told again of the very route it follows: nothing changed under the trail.
        if (was == now) return;
        if (try trail.wanted.getUntracked()) try trail.wanted.set(false);
        trail.stop();
        trail.points.clearRetainingCapacity();
        trail.spots.clearRetainingCapacity();
        trail.track.clearRetainingCapacity();
        if (try trail.count.getUntracked() != 0) try trail.count.set(0);
        if (try trail.status.getUntracked() != .idle) try trail.status.set(.idle);
    }

    fn follow(trail: *Trail, wanted: bool, _: ?bool) anyerror!void {
        if (wanted) return trail.start();
        trail.stop();
        if (try trail.status.getUntracked() == .recording) {
            try trail.status.set(if (trail.track.items.len != 0) .finished else .idle);
        }
    }

    fn start(trail: *Trail) !void {
        trail.stop();
        var far = false;
        const source = try trail.routeTrack(&far);
        if (source.len < 2) {
            // No route to walk: the request is turned down.
            trail.gpa.free(source);
            return trail.wanted.set(false);
        }
        trail.points.clearRetainingCapacity();
        trail.spots.clearRetainingCapacity();
        trail.track.clearRetainingCapacity();
        trail.started_unix = @intCast(@divTrunc(c.g_get_real_time(), std.time.us_per_s));
        const owner = trail.owner.child() catch |err| {
            trail.gpa.free(source);
            return err;
        };
        trail.session = .{ .owner = owner, .stream = undefined, .source = source, .far = far, .speed = if (far) speedFor(source[source.len - 1].elapsed_s) else speed };
        const session = &trail.session.?;
        // From here the session's Owner is what cleans up, however it ends.
        owner.onCleanup(trail, ended) catch |err| {
            trail.gpa.free(source);
            trail.session = null;
            owner.deinit();
            return err;
        };
        errdefer trail.stop();
        session.stream = try .new(owner);
        _ = try g.RenderEffect.new(owner, trail, drain);
        session.timer = c.g_timeout_add(tick_ms, onTick, trail);
        try trail.count.set(0);
        try trail.status.set(.recording);
    }

    fn stop(trail: *Trail) void {
        if (trail.session) |session| session.owner.deinit();
    }

    /// The session Owner's cleanup: the one place a recording's resources go.
    fn ended(trail: *Trail) void {
        const session = trail.session orelse return;
        if (session.timer != 0) _ = c.g_source_remove(session.timer);
        trail.gpa.free(session.source);
        trail.session = null;
    }

    /// A copy of the track of the route on show: the way chosen, through every visit.
    fn routeTrack(trail: *Trail, far: *bool) ![]routing.TrackPoint {
        const legs = try trail.trips.legs.getUntracked();
        if (legs.none or legs.stale) return &.{};
        if (legs.source == .service) {
            far.* = true;
            if (legs.failure != .none) return &.{};
            var guard = try (try trail.trips.service.value()).readUntracked();
            defer guard.deinit();
            const outcome = guard.value.* orelse return &.{};
            return switch (outcome) {
                .ok => |*plan| trackOf(trail.gpa, trail.map.world, plan.choice(legs.alternate)),
                .err => &.{},
            };
        }
        var guard = try trail.trips.plan.read();
        defer guard.deinit();
        const outcome = guard.value.* orelse return &.{};
        return switch (outcome) {
            .ok => |*plan| trail.gpa.dupe(routing.TrackPoint, plan.choice(legs.alternate).track),
            .err => &.{},
        };
    }

    /// A route of the routing service as a track: its own line, with the time
    /// it says the whole takes shared out along it by distance. The caller frees it.
    pub fn trackOf(gpa: std.mem.Allocator, world: geo.World, choice: *const far_mod.Choice) ![]routing.TrackPoint {
        const line = choice.line;
        if (line.len < 2) return &.{};
        const out = try gpa.alloc(routing.TrackPoint, line.len);
        errdefer gpa.free(out);
        var along: f64 = 0;
        for (out, line, 0..) |*point, spot, i| {
            const at = world.latLon(spot);
            point.* = .{ .at = .{ .lat = at.lat, .lon = at.lon }, .elapsed_s = 0 };
            if (i != 0) along += ground(out[i - 1].at, point.at);
            point.elapsed_s = along;
        }
        // From metres along to seconds along. A route with no length or no time still plays, a second a point.
        const seconds: f64 = choice.seconds;
        for (out, 0..) |*point, i| {
            point.elapsed_s = if (along > 0 and seconds > 0) point.elapsed_s / along * seconds else @floatFromInt(i);
        }
        return out;
    }

    /// Metres between two points on the ground.
    fn ground(a: routing.LatLon, b: routing.LatLon) f64 {
        const rad = std.math.degreesToRadians;
        const dlat = rad(b.lat - a.lat);
        const dlon = rad(@mod(b.lon - a.lon + 540.0, 360.0) - 180.0);
        const h = @sin(dlat / 2) * @sin(dlat / 2) + @cos(rad(a.lat)) * @cos(rad(b.lat)) * @sin(dlon / 2) * @sin(dlon / 2);
        return 2 * geo.World.radius * std.math.asin(@min(1, @sqrt(h)));
    }

    /// The simulated receiver: one fix per tick, then the end of the stream.
    fn onTick(data: ?*anyopaque) callconv(.c) c.gboolean {
        const trail: *Trail = @ptrCast(@alignCast(data.?));
        const session = &(trail.session orelse return 0);
        const end = session.source[session.source.len - 1].elapsed_s;
        const now = @min(session.clock, end);
        const done = session.clock >= end;
        session.clock += session.speed * @as(f64, tick_ms) / 1000;
        if (routing.playbackPoint(session.source, now)) |at| {
            session.stream.send(.{ .at = at, .elapsed_s = now }) catch |err| std.log.err("maps: trail: {t}", .{err});
        }
        if (!done) return 1;
        session.timer = 0;
        session.stream.close() catch |err| std.log.err("maps: trail: {t}", .{err});
        return 0;
    }

    /// Takes every fix out of the stream, in order, however many arrived since last time.
    fn drain(trail: *Trail) anyerror!void {
        const session = &(trail.session orelse return);
        var added = false;
        while (try session.stream.next()) |fix| {
            if (session.far) {
                const world = trail.map.world;
                var spot = world.fromLatLon(.{ .lat = fix.at.lat, .lon = fix.at.lon });
                // Carried on from the point before, so a walk over the date line is one line.
                if (trail.spots.items.len != 0) spot.x = world.nearest(trail.spots.items[trail.spots.items.len - 1].x, spot.x);
                try trail.spots.append(trail.gpa, spot);
            } else try trail.points.append(trail.gpa, trail.map.fromLatLon(.{ .lat = fix.at.lat, .lon = fix.at.lon }));
            errdefer if (session.far) {
                _ = trail.spots.pop();
            } else {
                _ = trail.points.pop();
            };
            try trail.track.append(trail.gpa, .{ .at = fix.at, .elapsed_s = fix.elapsed_s });
            added = true;
        }
        if (added) try trail.count.set(@intCast(trail.track.items.len));
        // The receiver hung up: the recording is complete. Turning the switch
        // off is what ends the session, on a later turn.
        if (try session.stream.closed()) {
            try trail.status.set(.finished);
            try trail.wanted.set(false);
        }
    }

    /// The recorded trail as a GPX 1.1 file. The caller frees it.
    pub fn gpx(trail: *const Trail, gpa: std.mem.Allocator, name: []const u8) ![]u8 {
        // No trail, no file: a route change puts the trail away, and an empty
        // track must never be written over a file someone chose.
        if (trail.track.items.len < 2) return error.NothingRecorded;
        var out: std.Io.Writer.Allocating = .init(gpa);
        errdefer out.deinit();
        // Times are the simulated walk's own clock, counted from when recording began.
        try routing.writeGpx(&out.writer, name, trail.track.items, trail.started_unix);
        return out.toOwnedSlice();
    }
};

test "a trail is fed through a stream in order, ends when the receiver hangs up, and exports as GPX" {
    const t = std.testing;
    const testing = @import("../testing.zig");
    const route = @import("route.zig");
    var map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded);
    defer map.deinit();
    var box: route.Box = .{};
    defer box.deinit();
    var host: testing.Host = undefined;
    host.init();
    defer host.deinit();
    const owner = try g.Owner.new(&host.rt);
    var trips: trip.Trips = undefined;
    try trips.init(t.allocator, owner, &map, .{ .worker = &host.worker, .box = &box });
    var trail: Trail = undefined;
    try trail.init(t.allocator, owner, &map, &trips);
    defer {
        trips.deinit();
        owner.deinit();
        trail.deinit();
    }

    // With no route there is nothing to follow: the request is turned down.
    try trail.record(true);
    try host.settle();
    try t.expectEqual(.idle, try trail.status.get());
    try t.expect(!try trail.wanted.get());

    for ([_][]const u8{ "Powell's City of Books", "Shake Shack" }) |name| {
        for (map.places, 0..) |place, i| {
            if (std.mem.eql(u8, place.name, name)) _ = try trips.addStop(@intCast(i));
        }
    }
    try host.settle();
    try trail.record(true);
    try host.settle();
    try t.expectEqual(.recording, try trail.status.get());

    // Several fixes arrive between two turns of the loop: none is lost or reordered.
    for (0..5) |_| _ = Trail.onTick(&trail);
    try host.settle();
    try t.expectEqual(5, try trail.count.get());
    for (trail.track.items[0..4], trail.track.items[1..5]) |a, b| try t.expect(b.elapsed_s > a.elapsed_s);

    // Play to the end. The stream closes, the recording finishes and its Owner goes.
    while (trail.session != null and trail.session.?.timer != 0) _ = Trail.onTick(&trail);
    try host.settle();
    try t.expectEqual(.finished, try trail.status.get());
    try t.expect(trail.session == null);
    const recorded = try trail.count.get();
    try t.expect(recorded > 5 and recorded == trail.points.items.len);
    // The walk ends at the far end of the route.
    const last = trail.points.items[recorded - 1];
    try t.expect(map.bounds.contains(last));

    const file = try trail.gpx(t.allocator, "Friday <night>");
    defer t.allocator.free(file);
    try t.expect(std.mem.indexOf(u8, file, "<name>Friday &lt;night&gt;</name>") != null);
    try t.expectEqual(recorded, std.mem.count(u8, file, "<trkpt "));

    // Stopping part-way keeps what was recorded and leaves nothing running.
    try trail.record(true);
    try host.settle();
    for (0..3) |_| _ = Trail.onTick(&trail);
    try host.settle();
    try trail.record(false);
    try host.settle();
    try t.expectEqual(.finished, try trail.status.get());
    try t.expectEqual(3, try trail.count.get());
    try t.expect(trail.session == null);
}

test "a route anywhere in the world is walked the same way: every visit, the way chosen, over the date line; a new route puts the old trail away" {
    const t = std.testing;
    const testing = @import("../testing.zig");
    const route = @import("route.zig");
    // A stand-in for the routing service: a road straight through every visit,
    // ten minutes a leg, and when driving a second way that bends south first.
    const Road = struct {
        fn answer(control: g.Control, req: *const far_mod.Request) anyerror!far_mod.Plan {
            const n = req.seq.len;
            var straight: [trip.max_stops]far_mod.LatLon = undefined;
            var bent: [trip.max_stops + 1]far_mod.LatLon = undefined;
            var legs: [trip.max_stops - 1]far_mod.ServiceLeg = undefined;
            for (req.seq.at[0..n], 0..) |at, i| {
                straight[i] = .{ .lat = at.?.lat, .lon = at.?.lon };
                bent[i + 1] = straight[i];
            }
            bent[0] = straight[0];
            bent[1] = .{ .lat = straight[0].lat - 0.5, .lon = straight[0].lon };
            for (legs[0 .. n - 1]) |*leg| leg.* = .{ .distance_m = 5000, .duration_s = 600, .steps = &.{} };
            const hops: f64 = @floatFromInt(n - 1);
            const one: far_mod.ServiceRoute = .{ .distance_m = 5000 * hops, .duration_s = 600 * hops, .geometry = straight[0..n], .legs = legs[0 .. n - 1] };
            var two = one;
            two.geometry = bent[0 .. n + 1];
            two.duration_s += 300;
            const both = [_]far_mod.ServiceRoute{ one, two };
            return far_mod.planOf(control.gpa, req, if (req.mode == .driving) &both else both[0..1], &.{});
        }
    };
    var map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded);
    defer map.deinit();
    var box: route.Box = .{};
    defer box.deinit();
    var host: testing.Host = undefined;
    host.init();
    defer host.deinit();
    const owner = try g.Owner.new(&host.rt);
    var trips: trip.Trips = undefined;
    try trips.init(t.allocator, owner, &map, .{ .worker = &host.worker, .box = &box });
    try trips.attach(.{ .route = Road.answer });
    var trail: Trail = undefined;
    try trail.init(t.allocator, owner, &map, &trips);
    defer {
        trips.deinit();
        owner.deinit();
        trail.deinit();
    }

    // Three visits in Fiji, the last one east of the date line.
    const visits = [_]trip.Spot{ .{ .lat = -17.7, .lon = 178.0 }, .{ .lat = -16.9, .lon = 179.9 }, .{ .lat = -17.0, .lon = -179.0 } };
    for (visits, [_][]const u8{ "Nadi", "Taveuni", "Lau" }) |at, name| _ = try trips.addSpot(at, name, .end);
    try trips.setMode(.driving);
    try host.settle();
    const legs = try trips.legs.get();
    try t.expectEqual(trip.Source.service, legs.source);
    try t.expect(!legs.none and legs.has_alternate and !legs.alternate);

    try trail.record(true);
    try host.settle();
    try t.expectEqual(.recording, try trail.status.get());
    try t.expect(trail.session.?.far);
    try t.expectEqual(speed, trail.session.?.speed);
    while (trail.session != null and trail.session.?.timer != 0) _ = Trail.onTick(&trail);
    try host.settle();
    try t.expectEqual(.finished, try trail.status.get());
    const recorded = try trail.count.get();
    try t.expect(recorded > 10);
    try t.expectEqual(recorded, trail.spots.items.len);
    try t.expectEqual(recorded, trail.track.items.len);
    // Nothing of it is drawn as if it were on the bundled map.
    try t.expectEqual(0, trail.points.items.len);
    // From the first visit to the last, through the second, and never on the bend of the other way.
    const first = trail.track.items[0].at;
    const last = trail.track.items[recorded - 1].at;
    try t.expectApproxEqAbs(visits[0].lat, first.lat, 1e-6);
    try t.expectApproxEqAbs(visits[0].lon, first.lon, 1e-6);
    try t.expectApproxEqAbs(visits[2].lat, last.lat, 1e-6);
    try t.expectApproxEqAbs(visits[2].lon, last.lon, 1e-6);
    var south: f64 = 90;
    var by_second = false;
    for (trail.track.items) |fix| {
        south = @min(south, fix.at.lat);
        by_second = by_second or (@abs(fix.at.lat - visits[1].lat) < 0.05 and @abs(fix.at.lon - visits[1].lon) < 0.1);
    }
    try t.expect(by_second and south > -17.75);
    // Over the date line it is one line: three degrees of ground, not the long way round.
    const reach = trail.spots.items[recorded - 1].x - trail.spots.items[0].x;
    try t.expect(reach > 0 and reach < map.world.width() / 50);
    for (trail.spots.items[0 .. recorded - 1], trail.spots.items[1..]) |a, b| try t.expect(b.x >= a.x - 1);
    // Twenty minutes of road, by the service's own clock.
    try t.expectApproxEqAbs(1200, trail.track.items[recorded - 1].elapsed_s, 1e-6);

    const file = try trail.gpx(t.allocator, "Fiji");
    defer t.allocator.free(file);
    try t.expectEqual(recorded, std.mem.count(u8, file, "<trkpt "));
    try t.expect(std.mem.indexOf(u8, file, "lat=\"-17.7") != null);
    try t.expect(std.mem.indexOf(u8, file, "lon=\"-179") != null);

    // The other way is chosen: the trail of the first is put away, not left on a road no longer shown.
    try trips.chooseAlternate(true);
    try host.settle();
    try t.expectEqual(.idle, try trail.status.get());
    try t.expectEqual(0, try trail.count.get());
    try t.expectEqual(0, trail.spots.items.len + trail.track.items.len);
    try t.expectError(error.NothingRecorded, trail.gpx(t.allocator, "Fiji"));
    // Walked, it is that way and no other: down round the bend.
    try trail.record(true);
    try host.settle();
    while (trail.session != null and trail.session.?.timer != 0) _ = Trail.onTick(&trail);
    try host.settle();
    south = 90;
    for (trail.track.items) |fix| south = @min(south, fix.at.lat);
    try t.expectApproxEqAbs(visits[0].lat - 0.5, south, 0.05);
    try t.expectApproxEqAbs(1500, trail.track.items[trail.track.items.len - 1].elapsed_s, 1e-6);

    // The route changes while one is being recorded: the recording ends and nothing of it is spliced onto the next.
    try trail.record(true);
    try host.settle();
    for (0..3) |_| _ = Trail.onTick(&trail);
    try host.settle();
    try t.expectEqual(3, try trail.count.get());
    try trips.setMode(.walking);
    try host.settle();
    try t.expectEqual(.idle, try trail.status.get());
    try t.expectEqual(0, try trail.count.get());
    try t.expect(trail.session == null and !try trail.wanted.get());
    try trail.record(true);
    try host.settle();
    _ = Trail.onTick(&trail);
    try host.settle();
    try t.expectEqual(1, trail.track.items.len);
    try t.expectApproxEqAbs(visits[0].lon, trail.track.items[0].at.lon, 1e-6);
    try trail.record(false);
    try host.settle();

    // A day's drive does not take eight minutes to watch.
    try t.expectEqual(30, speedFor(1200));
    try t.expectEqual(320, speedFor(8 * 3600));
}
