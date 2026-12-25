//! The trip being planned: an ordered list of visits, how you travel, and the
//! directions between visits. No GTK here.
//!
//! The trip is a `reactive_stores` Store in its own Owner. Starting or reopening a
//! trip makes a fresh Owner and Store and disposes the old ones, which also frees
//! everything the old store remembered per visit. Merging a revision patches the
//! open store in place, so open editors and the Owner survive.
const std = @import("std");
const g = @import("reactive_graph");
const s = @import("reactive_stores");
const routing = @import("maps_routing");
const route = @import("route.zig");
const geo = @import("geo.zig");
const mapdata = @import("mapdata.zig");
const Map = mapdata.Map;
const PlaceKey = mapdata.PlaceKey;
const PlaceIndex = mapdata.PlaceIndex;

pub const max_stops = 24;
pub const Note = s.Vec(u8, 72);
pub const Name = s.Vec(u8, 40);
pub const VisitId = u32;

/// When you want to be there: minutes after midnight, Portland time.
pub const Arrival = struct {
    minute: u16,

    pub const step = 15;

    pub fn shifted(arrival: Arrival, by: i32) Arrival {
        return .{ .minute = @intCast(@mod(@as(i32, arrival.minute) + by, 24 * 60)) };
    }

    /// "7:30 PM"
    pub fn write(arrival: Arrival, buf: []u8) []const u8 {
        const hour = arrival.minute / 60;
        const shown: u16 = if (hour % 12 == 0) 12 else hour % 12;
        return std.mem.print(buf, "{d}:{d:0>2} {s}", .{ shown, arrival.minute % 60, if (hour < 12) "AM" else "PM" }) catch "";
    }
};

/// One visit. Two visits to the same place are two stops with different ids;
/// an id is given once and never reused or changed.
pub const Stop = struct {
    id: VisitId,
    place: PlaceKey,
    arrival: ?Arrival = null,
    note: Note = text(Note, ""),
};

pub const Mode = union(enum) {
    walking: struct { quiet_streets: bool = false },
    cycling: struct { prefer_greenways: bool = true },
    driving: struct { avoid_highways: bool = false },

    pub const Tag = std.meta.Tag(Mode);

    pub fn options(mode: Mode) routing.Options {
        return switch (mode) {
            .walking => |o| .{ .mode = .walking, .avoid_major = o.quiet_streets },
            .cycling => |o| .{ .mode = .cycling, .prefer_greenways = o.prefer_greenways },
            .driving => |o| .{ .mode = .driving, .avoid_major = o.avoid_highways },
        };
    }

    pub fn fresh(tag: Tag) Mode {
        return switch (tag) {
            .walking => .{ .walking = .{} },
            .cycling => .{ .cycling = .{} },
            .driving => .{ .driving = .{} },
        };
    }
};

pub const Trip = struct {
    name: Name = text(Name, ""),
    mode: Mode = .{ .walking = .{} },
    stops: s.Vec(Stop, max_stops) = .{},
    /// The id the next added visit gets.
    next_id: VisitId = 1,

    pub const store_options = .{
        .stops = .{ .key = .id },
        // A merged revision may come from an older copy. Never step the counter
        // back, or a later visit could reuse an id that an editor still follows.
        .next_id = .{ .patch = keepHighest },
    };

    fn keepHighest(mine: *VisitId, incoming: VisitId) void {
        mine.* = @max(mine.*, incoming);
    }
};

/// A fixed text field with every byte set, so two equal texts are equal bytes.
/// Cuts at a whole character and turns line breaks into spaces.
pub fn text(comptime V: type, raw: []const u8) V {
    var out: V = .{ .buffer = @splat(0), .len = 0 };
    var n = @min(raw.len, out.buffer.len);
    while (n > 0 and n < raw.len and (raw[n] & 0xC0) == 0x80) n -= 1;
    for (raw[0..n], out.buffer[0..n]) |ch, *slot| slot.* = if (ch < 0x20) ' ' else ch;
    out.len = n;
    return out;
}

/// One open trip: its Owner and its Store. Everything that follows this trip
/// (rows, editors) is created under `owner` and dies with it.
pub const Doc = struct {
    owner: g.Owner,
    store: s.Store(Trip),

    pub fn stops(doc: *const Doc) s.Subfield(s.Store(Trip), .stops) {
        return doc.store.field(.stops);
    }
};

/// Who is visited, in order. Notes and arrival times are not part of this, so
/// editing them never redraws the route.
pub const Sequence = struct {
    len: u8 = 0,
    id: [max_stops]VisitId = @splat(0),
    place: [max_stops]?PlaceIndex = @splat(null),

    /// The places visited, as a set, so the map can keep their pins in sight.
    pub fn places(seq: *const Sequence) mapdata.PlaceSet {
        var set: mapdata.PlaceSet = .empty;
        for (seq.place[0..seq.len]) |maybe| if (maybe) |place| set.set(place);
        return set;
    }

    pub fn indexOf(seq: *const Sequence, id: VisitId) ?usize {
        return std.mem.indexOfScalar(VisitId, seq.id[0..seq.len], id);
    }
};

pub const Leg = struct {
    state: State = .none,
    metres: f32 = 0,
    seconds: f32 = 0,
    /// This leg's polyline inside `Trips.line`.
    first: u32 = 0,
    count: u32 = 0,

    pub const State = enum { none, routed, no_route, unknown_place };
};

/// Directions between consecutive visits. `leg[i]` goes from visit i to visit i+1.
pub const Legs = struct {
    /// Changes whenever different directions are on show.
    generation: u32 = 0,
    /// The visits these directions were worked out for.
    seq: Sequence = .{},
    mode: routing.Mode = .walking,
    leg: [max_stops - 1]Leg = @splat(.{}),
    /// Nothing has been worked out yet.
    none: bool = true,
    /// The trip changed and the new directions are not back yet: these are the
    /// previous ones, to be shown as such, never as current.
    stale: bool = false,
    has_alternate: bool = false,
    /// These are the alternate's numbers, not the first route's.
    alternate: bool = false,

    pub const Total = struct { metres: f32 = 0, seconds: f32 = 0, routed: u8 = 0, missing: u8 = 0 };

    pub fn total(legs: *const Legs) Total {
        return totalOf(&legs.leg, legs.seq.len);
    }

    pub fn totalOf(all: *const [max_stops - 1]Leg, visits: usize) Total {
        var sum: Total = .{};
        if (visits < 2) return sum;
        for (all[0 .. visits - 1]) |leg| {
            if (leg.state == .routed) {
                sum.metres += leg.metres;
                sum.seconds += leg.seconds;
                sum.routed += 1;
            } else sum.missing += 1;
        }
        return sum;
    }
};

/// What the last file action did, for one line of feedback.
pub const Notice = union(enum) {
    none,
    saved,
    exported,
    reopened,
    merged: struct { kept: u8, added: u8, removed: u8 },
    /// "New" was pressed on a trip with this many visits; pressing it again discards them.
    confirm_new: u8,
    no_file,
    unreadable,
    not_a_trip,
    failed,
};

pub const Trips = struct {
    gpa: std.mem.Allocator,
    map: *const Map,
    parent: g.Owner,
    worker: *g.Worker,
    box: *route.Box,
    route_delay_ms: u32,
    requests: u32 = 0,

    current: g.RwSignal(?*Doc),
    /// Whether the trip panel is open.
    show: g.RwSignal(bool),
    /// The visit the inspector follows. It stays set while that visit is away.
    inspected: g.RwSignal(?VisitId),
    notice: g.RwSignal(Notice),

    /// Show the alternate route when the plan has one.
    use_alternate: g.RwSignal(bool),

    sequence: g.Memo(Sequence),
    options: g.Memo(routing.Options),
    /// Directions for `sequence` and `options`, worked out on a worker thread.
    /// One load runs at a time; edits made meanwhile fold into one reload, and
    /// the previous plan stays readable until the new one lands.
    plan: g.AsyncDerived(route.Plan),
    /// The numbers of the plan on show, small enough to copy into the views.
    legs: g.Memo(Legs),

    pub const Setup = struct {
        worker: *g.Worker,
        /// Outlives the worker.
        box: *route.Box,
        /// Test knob: makes every route take this much longer.
        route_delay_ms: u32 = 0,
    };

    /// `trips` must stay at this address: memos keep a pointer to it.
    pub fn init(trips: *Trips, gpa: std.mem.Allocator, owner: g.Owner, map: *const Map, setup: Setup) !void {
        trips.* = .{
            .gpa = gpa,
            .map = map,
            .parent = owner,
            .worker = setup.worker,
            .box = setup.box,
            .route_delay_ms = setup.route_delay_ms,
            .use_alternate = try .new(owner, false),
            .plan = undefined,
            .current = try .new(owner, null),
            .show = try .new(owner, false),
            .inspected = try .new(owner, null),
            .notice = try .new(owner, .none),
            .sequence = undefined,
            .options = undefined,
            .legs = undefined,
        };
        trips.sequence = try .new(owner, trips, computeSequence);
        trips.options = try .new(owner, trips, computeOptions);
        try trips.open(.{});
        trips.plan = try .new(owner, setup.worker, trips, request, route.load);
        trips.legs = try .new(owner, trips, computeLegs);
    }

    /// Call before the parent owner is disposed.
    pub fn deinit(trips: *Trips) void {
        if (trips.current.getUntracked() catch null) |doc| {
            doc.owner.deinit();
            trips.gpa.destroy(doc);
        }
    }

    pub fn active(trips: *Trips) !*Doc {
        return try trips.current.getUntracked() orelse error.NoTrip;
    }

    // ---- derived ----

    fn computeSequence(trips: *Trips) anyerror!Sequence {
        var seq: Sequence = .{};
        const open_doc = try trips.current.get() orelse return seq;
        const stops = open_doc.stops();
        // Membership wakes this on add, remove and reorder. Each visit's place is
        // tracked too: a merged revision may keep a visit's id and move it to
        // another place. Notes and times are not read, so they never wake this.
        try stops.trackMembership();
        {
            var guard = try stops.readUntracked();
            defer guard.deinit();
            for (guard.value.slice(), 0..) |stop, i| seq.id[i] = stop.id;
            seq.len = @intCast(guard.value.len);
        }
        for (seq.id[0..seq.len], seq.place[0..seq.len]) |id, *place| {
            const key = try stops.atKey(id).field(.place).tryGet() orelse continue;
            place.* = trips.map.find(key);
        }
        return seq;
    }

    fn computeOptions(trips: *Trips) anyerror!routing.Options {
        const open_doc = try trips.current.get() orelse return .{};
        return (try open_doc.store.field(.mode).get()).options();
    }

    /// The tracked source of `plan`: runs on the UI thread whenever the visits
    /// or the travel options change, and hands the worker plain data.
    fn request(trips: *Trips) anyerror!route.Request {
        const seq = try trips.sequence.get();
        const options = try trips.options.get();
        trips.requests +%= 1;
        return .{ .box = trips.box, .map = trips.map, .serial = trips.requests, .seq = seq, .options = options, .delay_ms = trips.route_delay_ms };
    }

    fn computeLegs(trips: *Trips) anyerror!Legs {
        const loading = try trips.plan.loading();
        const alternate = try trips.use_alternate.get();
        const seq = try trips.sequence.get();
        const options = try trips.options.get();
        var guard = try trips.plan.read();
        defer guard.deinit();
        const outcome = guard.value.* orelse return .{ .stale = loading };
        const plan = switch (outcome) {
            .ok => |*found| found,
            .err => return .{ .stale = loading },
        };
        const use = alternate and plan.alternate != null;
        // Stale also when the request for these very visits has not been sent yet.
        const current = std.meta.eql(plan.seq, seq) and std.meta.eql(plan.options, options);
        return .{
            .generation = plan.serial *% 2 +% @intFromBool(use),
            .seq = plan.seq,
            .mode = plan.options.mode,
            .leg = plan.choice(use).legs,
            .none = plan.seq.len < 2,
            .stale = loading or !current,
            .has_alternate = plan.alternate != null,
            .alternate = use,
        };
    }

    // ---- inputs: what event handlers may call ----

    /// Starts over with `trip` in a fresh Owner and Store. The old trip's Owner is
    /// disposed, which closes whatever was following it.
    pub fn open(trips: *Trips, trip: Trip) !void {
        const old = try trips.current.getUntracked();
        const fresh = try trips.gpa.create(Doc);
        const owner = trips.parent.child() catch |err| {
            trips.gpa.destroy(fresh);
            return err;
        };
        fresh.* = .{ .owner = owner, .store = s.Store(Trip).new(owner, trip) catch |err| {
            owner.deinit();
            trips.gpa.destroy(fresh);
            return err;
        } };
        // A set can publish and still return an error left by some earlier effect.
        // So what decides the rest is the fact: which trip the signal now holds.
        var failure: ?anyerror = null;
        trips.current.set(fresh) catch |err| {
            failure = err;
        };
        const published = trips.current.getUntracked() catch |err| std.debug.panic("the open trip is unreadable: {t}", .{err});
        if (published != fresh) {
            // Never published: nothing else can hold it, so it is safe to take back.
            owner.deinit();
            trips.gpa.destroy(fresh);
            return failure orelse error.TripNotOpened;
        }
        // Published. From here the fresh trip stays, and the old one is retired
        // exactly once, whatever else reports an error.
        trips.inspected.set(null) catch |err| {
            if (failure == null) failure = err;
        };
        if (old) |gone| {
            gone.owner.deinit();
            trips.gpa.destroy(gone);
        }
        if (failure) |err| return err;
    }

    /// Folds a revision into the open trip without replacing it: visits are matched
    /// by id, so an editor on a visit that is still there keeps working.
    pub fn merge(trips: *Trips, revision: Trip) !Notice {
        const open_doc = try trips.active();
        const before = try open_doc.store.getUntracked();
        var count: @FieldType(Notice, "merged") = .{ .kept = 0, .added = 0, .removed = 0 };
        for (revision.stops.slice()) |stop| {
            if (find(&before, stop.id) != null) count.kept += 1 else count.added += 1;
        }
        count.removed = @intCast(before.stops.len - count.kept);
        try open_doc.store.patch(revision);
        return .{ .merged = count };
    }

    pub fn addStop(trips: *Trips, place: PlaceIndex) !VisitId {
        const open_doc = try trips.active();
        var next = try open_doc.store.getUntracked();
        const id = next.next_id;
        // Ids are never reused, so a file that starts the counter at its ceiling
        // leaves none to give.
        next.next_id = std.math.add(VisitId, id, 1) catch return error.VisitIdsExhausted;
        try next.stops.append(.{ .id = id, .place = trips.map.places[place].key });
        try open_doc.store.patch(next);
        return id;
    }

    pub fn removeStop(trips: *Trips, id: VisitId) !void {
        const open_doc = try trips.active();
        var next = try open_doc.store.getUntracked();
        _ = try next.stops.orderedRemove(find(&next, id) orelse return);
        try open_doc.store.patch(next);
    }

    /// Moves a visit one place earlier (`by` = -1) or later (+1).
    pub fn moveStop(trips: *Trips, id: VisitId, by: i8) !void {
        const open_doc = try trips.active();
        var next = try open_doc.store.getUntracked();
        const at = find(&next, id) orelse return;
        const to = @as(isize, @intCast(at)) + by;
        if (to < 0 or to >= next.stops.len) return;
        std.mem.swap(Stop, &next.stops.items()[at], &next.stops.items()[@intCast(to)]);
        try open_doc.store.patch(next);
    }

    pub fn setMode(trips: *Trips, tag: Mode.Tag) !void {
        const mode = (try trips.active()).store.field(.mode);
        if (std.meta.activeTag(try mode.getUntracked()) != tag) try mode.set(.fresh(tag));
    }

    pub fn setName(trips: *Trips, name: []const u8) !void {
        const field = (try trips.active()).store.field(.name);
        const next = text(Name, name);
        if (!std.meta.eql(try field.getUntracked(), next)) try field.set(next);
    }

    pub fn inspect(trips: *Trips, id: ?VisitId) !void {
        if (try trips.inspected.getUntracked() != id) try trips.inspected.set(id);
    }

    pub fn chooseAlternate(trips: *Trips, alternate: bool) !void {
        if (try trips.use_alternate.getUntracked() != alternate) try trips.use_alternate.set(alternate);
    }

    pub fn setShown(trips: *Trips, on: bool) !void {
        if (try trips.show.getUntracked() != on) try trips.show.set(on);
    }
};

fn find(trip: *const Trip, id: VisitId) ?usize {
    for (trip.stops.slice(), 0..) |stop, i| if (stop.id == id) return i;
    return null;
}

// ---- the trip file ----
//
//   zkit-trip 1
//   name=Friday night
//   mode=walking 1
//   next=4
//   stop=1 w34198762 19:30 Meet at the Burnside door
//   stop=3 n4580216789 -

const file_magic = "zkit-trip 1";

/// Writes `trip` as text. `buf` of `file_capacity` bytes is always enough.
pub const file_capacity = 256 + max_stops * 160;

pub fn writeFile(buf: []u8, trip: *const Trip) ![]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    const option: u1 = switch (trip.mode) {
        .walking => |o| @intFromBool(o.quiet_streets),
        .cycling => |o| @intFromBool(o.prefer_greenways),
        .driving => |o| @intFromBool(o.avoid_highways),
    };
    try w.print("{s}\nname={s}\nmode={t} {d}\nnext={d}\n", .{ file_magic, trip.name.slice(), std.meta.activeTag(trip.mode), option, trip.next_id });
    for (trip.stops.slice()) |stop| {
        var key: [24]u8 = undefined;
        try w.print("stop={d} {s} ", .{ stop.id, try stop.place.write(&key) });
        if (stop.arrival) |arrival| try w.print("{d}:{d:0>2}", .{ arrival.minute / 60, arrival.minute % 60 }) else try w.writeAll("-");
        try w.print(" {s}\n", .{stop.note.slice()});
    }
    return w.buffered();
}

/// Reads a trip file. Anything malformed is `error.NotATrip`: a file is taken
/// whole or not at all.
pub fn parseFile(bytes: []const u8) error{NotATrip}!Trip {
    var trip: Trip = .{};
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    if (!std.mem.eql(u8, std.mem.trimEnd(u8, lines.next() orelse "", "\r"), file_magic)) return error.NotATrip;
    var highest: VisitId = 0;
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse return error.NotATrip;
        const key = line[0..eq];
        const value = line[eq + 1 ..];
        if (std.mem.eql(u8, key, "name")) {
            trip.name = text(Name, value);
        } else if (std.mem.eql(u8, key, "mode")) {
            var parts = std.mem.tokenizeScalar(u8, value, ' ');
            const tag = std.meta.stringToEnum(Mode.Tag, parts.next() orelse return error.NotATrip) orelse return error.NotATrip;
            const on = std.mem.eql(u8, parts.next() orelse "0", "1");
            trip.mode = switch (tag) {
                .walking => .{ .walking = .{ .quiet_streets = on } },
                .cycling => .{ .cycling = .{ .prefer_greenways = on } },
                .driving => .{ .driving = .{ .avoid_highways = on } },
            };
        } else if (std.mem.eql(u8, key, "next")) {
            trip.next_id = std.fmt.parseInt(VisitId, value, 10) catch return error.NotATrip;
        } else if (std.mem.eql(u8, key, "stop")) {
            var parts = std.mem.splitScalar(u8, value, ' ');
            const id = std.fmt.parseInt(VisitId, parts.next() orelse "", 10) catch return error.NotATrip;
            const place = PlaceKey.parse(parts.next() orelse "") orelse return error.NotATrip;
            const when = parts.next() orelse return error.NotATrip;
            // Ids are identity: zero, or the same id twice, makes the file unusable.
            if (id == 0 or find(&trip, id) != null) return error.NotATrip;
            var stop: Stop = .{ .id = id, .place = place, .note = text(Note, parts.rest()) };
            if (!std.mem.eql(u8, when, "-")) {
                const colon = std.mem.indexOfScalar(u8, when, ':') orelse return error.NotATrip;
                const hour = std.fmt.parseInt(u16, when[0..colon], 10) catch return error.NotATrip;
                const minute = std.fmt.parseInt(u16, when[colon + 1 ..], 10) catch return error.NotATrip;
                if (hour > 23 or minute > 59) return error.NotATrip;
                stop.arrival = .{ .minute = hour * 60 + minute };
            }
            trip.stops.append(stop) catch return error.NotATrip;
            highest = @max(highest, id);
        }
        // Unknown keys are skipped, so a newer file still opens.
    }
    if (highest == std.math.maxInt(VisitId)) return error.NotATrip;
    trip.next_id = @max(trip.next_id, highest + 1);
    return trip;
}

// ---- tests ----

const t = std.testing;
const testing = @import("testing.zig");

const Rig = struct {
    map: Map,
    host: testing.Host,
    box: route.Box,
    owner: g.Owner,
    trips: Trips,

    fn start(rig: *Rig) !void {
        return rig.startWith(0);
    }

    fn startWith(rig: *Rig, route_delay_ms: u32) !void {
        rig.map = try Map.load(t.allocator, Map.embedded);
        rig.host.init();
        rig.box = .{};
        rig.owner = try g.Owner.new(&rig.host.rt);
        try rig.trips.init(t.allocator, rig.owner, &rig.map, .{ .worker = &rig.host.worker, .box = &rig.box, .route_delay_ms = route_delay_ms });
    }

    fn stop(rig: *Rig) void {
        rig.trips.deinit();
        rig.owner.deinit();
        rig.host.deinit();
        rig.box.deinit();
        rig.map.deinit();
    }

    /// The directions once every pending load has landed.
    fn legs(rig: *Rig) !Legs {
        try rig.host.settle();
        return rig.trips.legs.get();
    }

    fn named(rig: *Rig, name: []const u8) PlaceIndex {
        for (rig.map.places, 0..) |place, i| if (std.mem.eql(u8, place.name, name)) return @intCast(i);
        unreachable;
    }
};

test "a trip stays small" {
    // Stores copy values, so a visit and a whole trip must be cheap to copy.
    try t.expect(@sizeOf(Stop) <= 128);
    try t.expect(@sizeOf(Trip) <= 4096);
}

test "two visits to one place are two stops, and an editor follows its visit through a reorder" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop();
    const trips = &rig.trips;
    const powells = rig.named("Powell's City of Books");
    const first = try trips.addStop(powells);
    const dinner = try trips.addStop(rig.named("Shake Shack"));
    const again = try trips.addStop(powells);
    try t.expect(first != again);

    const doc = try trips.active();
    const stops = doc.stops();
    const editor_owner = try doc.owner.child();
    const note = try (try stops.atKey(again).attached()).field(.note).erase(editor_owner);
    try note.set(text(Note, "pick up the order"));

    try trips.moveStop(again, -1);
    try trips.moveStop(again, -1);
    const seq = try trips.sequence.get();
    try t.expectEqualSlices(VisitId, &.{ again, first, dinner }, seq.id[0..seq.len]);
    try t.expectEqual(seq.place[0], seq.place[1]);
    // The editor still writes the visit it was opened on, now in first position.
    try note.set(text(Note, "pick up the order, then coffee"));
    try t.expectEqualStrings("pick up the order, then coffee", (try stops.atIndex(0).field(.note).get()).slice());
    try t.expectEqualStrings("", (try stops.atKey(first).field(.note).get()).slice());

    // Removing the visit ends the editor; it does not jump to a neighbour.
    try trips.removeStop(again);
    try t.expectError(error.Absent, note.set(text(Note, "lost")));
    try t.expectEqual(null, try stops.atKey(again).tryGet());
    // A later visit never takes the old id.
    try t.expect(try trips.addStop(powells) > again);
    editor_owner.deinit();
}

test "the route follows order and travel mode, not notes" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop();
    const trips = &rig.trips;
    const a = try trips.addStop(rig.named("Powell's City of Books"));
    _ = try trips.addStop(rig.named("Shake Shack"));
    _ = try trips.addStop(rig.named("Multnomah Whiskey Library"));

    const walking = try rig.legs();
    try t.expectEqual(3, walking.seq.len);
    for (walking.leg[0..2]) |leg| {
        try t.expectEqual(.routed, leg.state);
        try t.expect(leg.metres > 20 and leg.metres < 2000 and leg.seconds > 10);
        try t.expect(leg.count >= 2);
    }

    // A note is not part of the route: the directions are not worked out again.
    const stops = (try trips.active()).stops();
    try stops.atKey(a).field(.note).set(text(Note, "browse the Pearl Room"));
    try stops.atKey(a).field(.arrival).set(.{ .minute = 18 * 60 });
    try t.expectEqual(walking.generation, (try rig.legs()).generation);

    // The mode is: same streets, different pace.
    const doc = try trips.active();
    try t.expect(try doc.store.field(.mode).is(.walking));
    try trips.setMode(.cycling);
    try t.expect(try doc.store.field(.mode).is(.cycling));
    const cycling = try rig.legs();
    try t.expect(cycling.generation != walking.generation);
    try t.expect(cycling.total().seconds < walking.total().seconds);
    // An option of one mode cannot be set while another mode is chosen.
    try t.expectError(error.Absent, doc.store.field(.mode).variantField(.driving, .avoid_highways).set(true));
    try doc.store.field(.mode).variantField(.cycling, .prefer_greenways).set(false);
    try t.expect(!(try trips.options.get()).prefer_greenways);

    try trips.moveStop(a, 1);
    try t.expect((try rig.legs()).generation != cycling.generation);
}

test "merging a revision keeps the trip, its owner and an open editor; reopening starts fresh" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop();
    const trips = &rig.trips;
    const powells = rig.named("Powell's City of Books");
    const books = try trips.addStop(powells);
    const dinner = try trips.addStop(rig.named("Shake Shack"));
    const doc = try trips.active();
    const stops = doc.stops();
    const editor_owner = try doc.owner.child();
    const note = try (try stops.atKey(dinner).attached()).field(.note).erase(editor_owner);
    try note.set(text(Note, "table for four"));

    // Someone else's copy: reordered, books dropped, a bar added, dinner retimed.
    var file_buf: [file_capacity]u8 = undefined;
    var theirs = try doc.store.getUntracked();
    _ = try theirs.stops.orderedRemove(0);
    theirs.stops.items()[0].arrival = .{ .minute = 19 * 60 + 30 };
    try theirs.stops.insert(0, .{ .id = 9, .place = rig.map.places[rig.named("Multnomah Whiskey Library")].key });
    theirs.next_id = 2; // an older counter must not win
    const revision = try parseFile(try writeFile(&file_buf, &theirs));

    const outcome = try trips.merge(revision);
    try t.expectEqual(Notice{ .merged = .{ .kept = 1, .added = 1, .removed = 1 } }, outcome);
    try t.expectEqual(doc, try trips.active());
    const seq = try trips.sequence.get();
    try t.expectEqualSlices(VisitId, &.{ 9, dinner }, seq.id[0..seq.len]);
    try t.expectEqual(null, try stops.atKey(books).tryGet());
    // The open editor survived, sees the merged time, and still writes its visit.
    try t.expectEqualStrings("table for four", (try note.get()).slice());
    try t.expectEqual(19 * 60 + 30, (try stops.atKey(dinner).field(.arrival).get()).?.minute);
    try note.set(text(Note, "table for five"));
    try t.expectEqualStrings("table for five", (try stops.atIndex(1).field(.note).get()).slice());
    try t.expect(try trips.addStop(powells) >= 10);

    // A revision may keep a visit's id and order but send it somewhere else.
    // The sequence and the directions must follow; a note alone must not.
    var moved = try doc.store.getUntracked();
    const before = try rig.legs();
    moved.stops.items()[1].note = text(Note, "same place, new note");
    _ = try trips.merge(moved);
    try t.expectEqual(before.generation, (try rig.legs()).generation);
    moved.stops.items()[1].place = rig.map.places[powells].key;
    _ = try trips.merge(moved);
    try t.expectEqual(powells, (try trips.sequence.get()).place[1].?);
    try t.expect((try rig.legs()).generation != before.generation);

    // Reopening is a new trip: new Owner, new Store, and the old editor is gone.
    const nodes_before = rig.host.rt.stats.nodes;
    try trips.open(revision);
    try t.expect(try trips.active() != doc);
    try t.expectError(error.Disposed, note.get());
    try t.expectEqual(2, (try trips.sequence.get()).len);
    try t.expect(rig.host.rt.stats.nodes <= nodes_before);
}

test "opening a trip never leaves a freed or leaked trip published, even when a set reports an old error" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop();
    const trips = &rig.trips;
    _ = try trips.addStop(rig.named("Shake Shack"));

    // Some earlier effect failed; the next write reports it after doing its job.
    rig.host.rt.recordImmediateFailure(error.ObserverFailed);
    var other: Trip = .{};
    try other.stops.append(.{ .id = 5, .place = .{ .kind = .node, .id = 1 } });
    try other.stops.append(.{ .id = 6, .place = .{ .kind = .node, .id = 2 } });
    trips.open(other) catch {};
    // Whichever trip is published is alive and whole. The testing allocator
    // fails this test if the other one leaked or was freed twice.
    const doc = try trips.active();
    const len = try doc.stops().len();
    try t.expect(len == 1 or len == 2);
    try trips.open(.{});
    try t.expectEqual(0, try (try trips.active()).stops().len());

    // A file may start the id counter at its ceiling. Adding then reports that
    // ids ran out instead of wrapping round to a used one.
    try trips.open(try parseFile("zkit-trip 1\nnext=4294967295\n"));
    try t.expectError(error.VisitIdsExhausted, trips.addStop(rig.named("Shake Shack")));
    try t.expectEqual(0, (try trips.sequence.get()).len);
}

test "a trip file round-trips and a damaged one is refused whole" {
    var trip: Trip = .{ .name = text(Name, "Friday night"), .mode = .{ .driving = .{ .avoid_highways = true } } };
    try trip.stops.append(.{ .id = 4, .place = .{ .kind = .way, .id = 34198762 }, .arrival = .{ .minute = 19 * 60 + 5 }, .note = text(Note, "Burnside door = main door") });
    try trip.stops.append(.{ .id = 2, .place = .{ .kind = .node, .id = 77 } });
    trip.next_id = 5;
    var buf: [file_capacity]u8 = undefined;
    const written = try writeFile(&buf, &trip);
    const back = try parseFile(written);
    try t.expectEqualStrings("Friday night", back.name.slice());
    try t.expectEqual(trip.mode, back.mode);
    try t.expectEqual(5, back.next_id);
    try t.expectEqual(2, back.stops.len);
    try t.expectEqual(trip.stops.slice()[0], back.stops.slice()[0]);
    try t.expectEqual(null, back.stops.slice()[1].arrival);

    try t.expectError(error.NotATrip, parseFile("hello"));
    try t.expectError(error.NotATrip, parseFile("zkit-trip 1\nstop=1 n5 - a\nstop=1 n6 - b\n"));
    try t.expectError(error.NotATrip, parseFile("zkit-trip 1\nstop=1 n5 25:00 a\n"));
    try t.expectEqual(8, (try parseFile("zkit-trip 1\nnext=3\nstop=7 n5 - \n")).next_id);
}

test "directions load off the UI thread: the previous route stays, marked stale, and edits made meanwhile fold into one reload" {
    var rig: Rig = undefined;
    try rig.startWith(30);
    defer rig.stop();
    const trips = &rig.trips;
    const host = &rig.host;
    const a = try trips.addStop(rig.named("Powell's City of Books"));
    _ = try trips.addStop(rig.named("Shake Shack"));
    // Nothing is worked out on this thread: the answer is simply not there yet.
    try host.turn();
    const waiting = try trips.legs.get();
    try t.expect(waiting.none and waiting.stale);
    try t.expect(try trips.plan.loading());

    const first = try rig.legs();
    try t.expect(!first.none and !first.stale and first.leg[0].state == .routed);
    const loads = trips.requests;

    // Three edits while one load runs: the route on show is the old one, flagged.
    _ = try trips.addStop(rig.named("Multnomah Whiskey Library"));
    try host.turn();
    const during = try trips.legs.get();
    try t.expect(during.stale);
    try t.expectEqual(first.generation, during.generation);
    try t.expectEqual(2, during.seq.len);
    try trips.setMode(.cycling);
    try host.turn();
    try trips.moveStop(a, 2);
    try host.turn();
    try t.expect((try trips.legs.get()).stale);

    // It settles on the last edit: the plan on show is the newest request's.
    const last = try rig.legs();
    try t.expect(!last.stale and last.seq.len == 3 and last.mode == .cycling);
    try t.expect(std.meta.eql(last.seq, try trips.sequence.get()));
    try t.expect(!try trips.plan.loading());
    {
        var guard = try trips.plan.read();
        defer guard.deinit();
        try t.expectEqual(trips.requests, guard.value.*.?.ok.serial);
    }
    try t.expect(trips.requests > loads);

    // Choosing the alternate changes what is on show without a new load.
    if (last.has_alternate) {
        try trips.chooseAlternate(true);
        const other = try trips.legs.get();
        try t.expect(other.alternate and other.generation != last.generation);
        try t.expect(!try trips.plan.loading());
    }

    // Closing everything mid-load leaves nothing behind (checked by the allocator and the stats).
    _ = try trips.addStop(rig.named("Powell's City of Books"));
    try host.turn();
    try t.expect(try trips.plan.loading());
}
