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
const geo = @import("geo.zig");
const mapdata = @import("mapdata.zig");
const trip = @import("trip.zig");

pub const Fix = struct {
    at: routing.LatLon,
    elapsed_s: f64,
};

pub const Status = enum { idle, recording, finished };

/// How much faster than life the simulated walk plays.
pub const speed = 30;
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
    }

    /// Call after the parent owner is disposed.
    pub fn deinit(trail: *Trail) void {
        trail.points.deinit(trail.gpa);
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

    fn follow(trail: *Trail, wanted: bool, _: ?bool) anyerror!void {
        if (wanted) return trail.start();
        trail.stop();
        if (try trail.status.getUntracked() == .recording) {
            try trail.status.set(if (trail.points.items.len != 0) .finished else .idle);
        }
    }

    fn start(trail: *Trail) !void {
        trail.stop();
        const source = try trail.routeTrack();
        if (source.len < 2) {
            // No route to walk: the request is turned down.
            trail.gpa.free(source);
            return trail.wanted.set(false);
        }
        trail.points.clearRetainingCapacity();
        trail.track.clearRetainingCapacity();
        trail.started_unix = @intCast(@divTrunc(c.g_get_real_time(), std.time.us_per_s));
        const owner = trail.owner.child() catch |err| {
            trail.gpa.free(source);
            return err;
        };
        trail.session = .{ .owner = owner, .stream = undefined, .source = source };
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

    /// A copy of the track of the route on show.
    fn routeTrack(trail: *Trail) ![]routing.TrackPoint {
        const legs = try trail.trips.legs.getUntracked();
        var guard = try trail.trips.plan.read();
        defer guard.deinit();
        if (legs.none or legs.stale) return &.{};
        const outcome = guard.value.* orelse return &.{};
        return switch (outcome) {
            .ok => |*plan| trail.gpa.dupe(routing.TrackPoint, plan.choice(legs.alternate).track),
            .err => &.{},
        };
    }

    /// The simulated receiver: one fix per tick, then the end of the stream.
    fn onTick(data: ?*anyopaque) callconv(.c) c.gboolean {
        const trail: *Trail = @ptrCast(@alignCast(data.?));
        const session = &(trail.session orelse return 0);
        const end = session.source[session.source.len - 1].elapsed_s;
        const now = @min(session.clock, end);
        const done = session.clock >= end;
        session.clock += speed * @as(f64, tick_ms) / 1000;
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
            try trail.points.append(trail.gpa, trail.map.fromLatLon(.{ .lat = fix.at.lat, .lon = fix.at.lon }));
            errdefer _ = trail.points.pop();
            try trail.track.append(trail.gpa, .{ .at = fix.at, .elapsed_s = fix.elapsed_s });
            added = true;
        }
        if (added) try trail.count.set(@intCast(trail.points.items.len));
        // The receiver hung up: the recording is complete. Turning the switch
        // off is what ends the session, on a later turn.
        if (try session.stream.closed()) {
            try trail.status.set(.finished);
            try trail.wanted.set(false);
        }
    }

    /// The recorded trail as a GPX 1.1 file. The caller frees it.
    pub fn gpx(trail: *const Trail, gpa: std.mem.Allocator, name: []const u8) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(gpa);
        errdefer out.deinit();
        // Times are the simulated walk's own clock, counted from when recording began.
        try routing.writeGpx(&out.writer, name, trail.track.items, trail.started_unix);
        return out.toOwnedSlice();
    }
};

test "a trail is fed through a stream in order, ends when the receiver hangs up, and exports as GPX" {
    const t = std.testing;
    const testing = @import("testing.zig");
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
