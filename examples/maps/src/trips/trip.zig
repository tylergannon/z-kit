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
const far = @import("far.zig");
const geo = @import("../geo.zig");
const mapdata = @import("../portland/mapdata.zig");
const Map = mapdata.Map;
const PlaceKey = mapdata.PlaceKey;
const PlaceIndex = mapdata.PlaceIndex;

pub const max_stops = 24;
pub const Note = s.Vec(u8, 72);
pub const Name = s.Vec(u8, 40);
pub const Label = s.Vec(u8, 64);
/// A point on the planet.
pub const Spot = struct { lat: f64, lon: f64 };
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
    /// A point anywhere on the planet rather than one of the bundled places:
    /// `lat`, `lon` and `label` say where and what to call it, and `place` is unused.
    spot: bool = false,
    lat: f64 = 0,
    lon: f64 = 0,
    label: Label = text(Label, ""),

    pub const no_place: PlaceKey = .{ .kind = .node, .id = 0 };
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
    /// The way chosen for this trip, when one was.
    way: Way = .{},

    pub const store_options = .{
        .stops = .{ .key = .id },
        // A merged revision may come from an older copy. Never step the counter
        // back, or a later visit could reuse an id that an editor still follows.
        .next_id = .{ .patch = keepHighest },
        // A merged copy brings visits, not the reader's choice of road.
        .way = .{ .patch = keepMine },
    };

    fn keepMine(_: *Way, _: Way) void {}

    fn keepHighest(mine: *VisitId, incoming: VisitId) void {
        mine.* = @max(mine.*, incoming);
    }
};

/// Which of the ways offered was chosen: the road's own number (`Choice.id`),
/// and the visits it was chosen for (`Sequence.visits`). A number, not a row:
/// the same road stays chosen if it is listed elsewhere. With other visits, or
/// in another trip, it is no choice at all.
pub const Way = struct {
    road: u64 = 0,
    visits: u64 = 0,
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
    /// Where each visit is. Null only for a bundled place this map no longer has.
    at: [max_stops]?Spot = @splat(null),
    /// A visit lies beyond the bundled map, so the directions come from the routing service.
    far: bool = false,

    /// One number for where the visits are, in order. Not their notes, times or how one travels.
    pub fn visits(seq: *const Sequence) u64 {
        var hash = std.hash.Wyhash.init(seq.len);
        for (seq.at[0..seq.len]) |maybe| {
            const here: [2]i32 = if (maybe) |at| .{ @intFromFloat(@round(at.lat * 1e6)), @intFromFloat(@round(at.lon * 1e6)) } else .{ std.math.maxInt(i32), 0 };
            hash.update(std.mem.asBytes(&here));
        }
        return hash.final();
    }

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

/// Who worked the directions out.
pub const Source = enum { this_computer, service };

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
    /// The way chosen earlier is not among the ways offered now. The one shown is the first, and is not that choice.
    choice_gone: bool = false,
    source: Source = .this_computer,
    /// Why the routing service gave no directions for these visits.
    failure: far.Failure = .none,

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
    /// A visit was asked for and the trip has as many as it holds. Stays until one is removed.
    full,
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

    /// The road chosen for the visits as they now are (`Trip.way`), or 0 for
    /// whichever the plan puts first.
    chosen: g.Memo(u64),

    sequence: g.Memo(Sequence),
    options: g.Memo(routing.Options),
    /// Directions for `sequence` and `options`, worked out on a worker thread.
    /// One load runs at a time; edits made meanwhile fold into one reload, and
    /// the previous plan stays readable until the new one lands.
    plan: g.AsyncDerived(route.Plan),
    /// The numbers of the plan on show, small enough to copy into the views.
    legs: g.Memo(Legs),

    /// What the visits that are plain points are called, for "Arrive at ...".
    names: g.Memo(Names),
    /// Who answers for a trip that leaves the bundled map. Null until `attach`.
    backend: ?far.Backend = null,
    /// The Offline Only switch, when the app has one.
    offline: ?g.RwSignal(bool),
    service_switching: ?g.RwSignal(bool),
    /// Directions from the routing service. The newest question calls the older ones back.
    service: far.Action,
    /// The question `service` was last asked, or null when there is none to ask.
    asked: g.RwSignal(?Asked),
    ticket: ?far.Action.Ticket = null,
    /// Bumped to ask the same question again.
    again: g.RwSignal(u32),
    /// Set when the visits change here: the route that answers is brought into view once.
    frame_next: bool = false,
    /// Names the trip file as it was last read or written here (0: none), so the
    /// draft kept beside it can say which file it grew from.
    file_base: u64 = 0,
    /// The turn last chosen in the list: lit there, and ringed on the map.
    turn: g.RwSignal(?Lit),

    pub const Names = [max_stops]Label;

    /// Where a turn is: on the bundled map, or anywhere on the planet.
    pub const Turn = union(enum) { local: geo.Point, spot: geo.World.Spot };

    /// One turn of the directions on show: which row of the list it is, and where.
    /// The row says which turn; two turns can share a place, as arriving and setting off again do.
    pub const Lit = struct { row: u16, at: Turn };

    pub const Asked = struct {
        /// Null when the question could not be sent at all.
        ticket: ?u64,
        seq: Sequence,
        mode: routing.Mode,
    };

    const Wanted = struct { seq: Sequence, mode: routing.Mode, names: Names, offline: bool, again: u32 };

    pub const Setup = struct {
        worker: *g.Worker,
        /// Outlives the worker.
        box: *route.Box,
        /// Test knob: makes every route take this much longer.
        route_delay_ms: u32 = 0,
        offline: ?g.RwSignal(bool) = null,
        service_switching: ?g.RwSignal(bool) = null,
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
            .chosen = undefined,
            .plan = undefined,
            .current = try .new(owner, null),
            .show = try .new(owner, false),
            .inspected = try .new(owner, null),
            .notice = try .new(owner, .none),
            .sequence = undefined,
            .options = undefined,
            .legs = undefined,
            .names = undefined,
            .offline = setup.offline,
            .service_switching = setup.service_switching,
            .service = try .new(owner, setup.worker, far.load),
            .asked = try .new(owner, null),
            .again = try .new(owner, 0),
            .turn = try .new(owner, null),
        };
        trips.sequence = try .new(owner, trips, computeSequence);
        trips.options = try .new(owner, trips, computeOptions);
        try trips.open(.{});
        _ = try g.ImmediateEffect.new(owner, trips, disarmOnEdit);
        trips.chosen = try .new(owner, trips, computeChosen);
        trips.names = try .new(owner, trips, computeNames);
        trips.plan = try .new(owner, setup.worker, trips, request, route.load);
        trips.legs = try .new(owner, trips, computeLegs);
        _ = try g.ImmediateEffect.new(owner, trips, offlineChanged);
        _ = try g.watch(owner, trips, wanted, ask, true);
        _ = try g.watch(owner, trips, shownRoute, forgetTurn, false);
    }

    // Read the document, not the notice. Arming New must not disarm itself.
    fn disarmOnEdit(trips: *Trips) anyerror!void {
        const doc = try trips.current.get() orelse return;
        var guard = try doc.store.read();
        guard.deinit();
        if (try trips.notice.getUntracked() == .confirm_new) try trips.notice.set(.none);
    }

    fn shownRoute(trips: *Trips) anyerror!u32 {
        return (try trips.legs.get()).generation;
    }

    /// Other directions are on show: a turn of the ones before is no turn of these.
    fn forgetTurn(trips: *Trips, _: u32, _: ?u32) anyerror!void {
        if (try trips.turn.getUntracked() != null) try trips.turn.set(null);
    }

    /// Call once the client exists. A trip already open is asked about then.
    pub fn attach(trips: *Trips, backend: far.Backend) !void {
        trips.backend = backend;
        try trips.retry();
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
        const map = trips.map;
        for (seq.id[0..seq.len], seq.place[0..seq.len], seq.at[0..seq.len]) |id, *place, *at| {
            const stop = stops.atKey(id);
            if (try stop.field(.spot).tryGet() orelse continue) {
                const here: Spot = .{ .lat = try stop.field(.lat).tryGet() orelse continue, .lon = try stop.field(.lon).tryGet() orelse continue };
                at.* = here;
                // A point on the bundled map is routed on this computer like any place of it.
                if (!map.bounds.contains(map.fromLatLon(.{ .lat = here.lat, .lon = here.lon }))) seq.far = true;
                continue;
            }
            const key = try stop.field(.place).tryGet() orelse continue;
            place.* = map.find(key);
            if (place.*) |index| {
                const here = map.latLon(map.places[index].at);
                at.* = .{ .lat = here.lat, .lon = here.lon };
            }
        }
        return seq;
    }

    fn computeChosen(trips: *Trips) anyerror!u64 {
        const seq = try trips.sequence.get();
        const open_doc = try trips.current.get() orelse return 0;
        const way = try open_doc.store.field(.way).get();
        return if (way.road != 0 and way.visits == seq.visits()) way.road else 0;
    }

    fn computeNames(trips: *Trips) anyerror!Names {
        var names: Names = @splat(text(Label, ""));
        const seq = try trips.sequence.get();
        const open_doc = try trips.current.get() orelse return names;
        const stops = open_doc.stops();
        for (seq.id[0..seq.len], seq.place[0..seq.len], names[0..seq.len]) |id, place, *name| {
            if (place) |index| name.* = text(Label, trips.map.places[index].name) else if (try stops.atKey(id).field(.label).tryGet()) |label| name.* = label;
        }
        return names;
    }

    fn computeOptions(trips: *Trips) anyerror!routing.Options {
        const open_doc = try trips.current.get() orelse return .{};
        return (try open_doc.store.field(.mode).get()).options();
    }

    /// The tracked source of `plan`: runs on the UI thread whenever the visits
    /// or the travel options change, and hands the worker plain data.
    fn request(trips: *Trips) anyerror!route.Request {
        var seq = try trips.sequence.get();
        const options = try trips.options.get();
        // A trip that leaves the bundled map is the routing service's: nothing of it is worked out here.
        const names: Names = if (seq.far) @splat(text(Label, "")) else try trips.names.get();
        if (seq.far) seq = .{ .far = true };
        trips.requests +%= 1;
        return .{ .box = trips.box, .map = trips.map, .serial = trips.requests, .seq = seq, .names = names, .options = options, .delay_ms = trips.route_delay_ms };
    }

    /// What the routing service is to be asked. Tracked: any change asks again.
    fn wanted(trips: *Trips) anyerror!Wanted {
        const seq = try trips.sequence.get();
        const offline = (if (trips.offline) |signal| try signal.get() else false) or
            (if (trips.service_switching) |signal| try signal.get() else false);
        const again = try trips.again.get();
        // Only a trip that leaves the bundled map has a question. Any other is one and the same "nothing".
        if (!seq.far or seq.len < 2) return .{ .seq = .{}, .mode = .walking, .names = @splat(text(Label, "")), .offline = offline, .again = again };
        return .{ .seq = seq, .mode = (try trips.options.get()).mode, .names = try trips.names.get(), .offline = offline, .again = again };
    }

    // Worker.pump may start a queued request before the next deferred effect.
    fn offlineChanged(trips: *Trips) anyerror!void {
        if (trips.offline) |signal| if (try signal.get()) try trips.retire();
    }

    fn retire(trips: *Trips) !void {
        if (trips.ticket) |ticket| {
            trips.ticket = null;
            try ticket.abort();
        }
        // The answer that stands is for a question nobody asks any more: its
        // line is let go of now, not held until the next trip abroad.
        try trips.service.clear();
        if (try trips.asked.getUntracked() != null) try trips.asked.set(null);
    }

    fn ask(trips: *Trips, want: Wanted, _: ?Wanted) anyerror!void {
        const whole = for (want.seq.at[0..want.seq.len]) |at| {
            if (at == null) break false;
        } else true;
        const backend = trips.backend;
        if (!want.seq.far or want.offline or backend == null or !whole) {
            // Nothing to ask, or nobody to ask: whatever is on its way is called back. Offline, no socket opens.
            try trips.retire();
            return;
        }
        trips.requests +%= 1;
        const before = trips.ticket;
        trips.ticket = trips.service.dispatchLatest(.{
            .backend = backend.?,
            .world = trips.map.world,
            .serial = trips.requests,
            .seq = want.seq,
            .mode = want.mode,
            .names = want.names,
        }) catch |err| switch (err) {
            error.Disposed => return err,
            else => null,
        };
        // A question that could not be sent retires nobody: the one before is called back by hand.
        if (trips.ticket == null) if (before) |old| try old.abort();
        try trips.asked.set(.{ .ticket = if (trips.ticket) |ticket| ticket.id else null, .seq = want.seq, .mode = want.mode });
    }

    /// The numbers for a trip the routing service answers for.
    fn serviceLegs(trips: *Trips, seq: Sequence, chosen: u64) anyerror!Legs {
        const mode = (try trips.options.get()).mode;
        const offline = if (trips.offline) |signal| try signal.get() else false;
        const asked = try trips.asked.get();
        const pending = try trips.service.pending();
        const published = try trips.service.publishedId();
        var out: Legs = .{ .seq = seq, .mode = mode, .source = .service };
        if (seq.len < 2) return out;
        if (offline) {
            out.failure = .offline;
            return out;
        }
        for (seq.at[0..seq.len]) |at| if (at == null) {
            out.failure = .unknown_place;
            return out;
        };
        const mine = if (asked) |a| std.meta.eql(a.seq, seq) and a.mode == mode else false;
        if (mine and asked.?.ticket == null) {
            out.failure = .unavailable;
            return out;
        }
        if (asked == null and trips.backend == null) {
            out.failure = .unavailable;
            return out;
        }
        const answered = mine and !pending and published == asked.?.ticket;
        var guard = try (try trips.service.value()).read();
        defer guard.deinit();
        const outcome = guard.value.* orelse {
            out.stale = true;
            return out;
        };
        switch (outcome) {
            .err => |err| {
                // A failure is this question's own or it is nothing: an older one says nothing about these visits.
                if (answered) out.failure = .of(err) else out.stale = true;
                return out;
            },
            .ok => |*plan| {
                const use = if (plan.alternate) |other| other.id == chosen else false;
                return .{
                    .generation = plan.serial *% 2 +% @intFromBool(use),
                    .choice_gone = chosen != 0 and !use and plan.primary.id != chosen,
                    .seq = plan.seq,
                    .mode = plan.mode,
                    .leg = plan.choice(use).legs,
                    .none = false,
                    // Not this question's answer: the route before it, shown as such until the new one lands.
                    .stale = !answered,
                    .has_alternate = plan.alternate != null,
                    .alternate = use,
                    .source = .service,
                };
            },
        }
    }

    fn computeLegs(trips: *Trips) anyerror!Legs {
        const chosen = try trips.chosen.get();
        const seq = try trips.sequence.get();
        if (seq.far) return trips.serviceLegs(seq, chosen);
        const loading = try trips.plan.loading();
        const options = try trips.options.get();
        var guard = try trips.plan.read();
        defer guard.deinit();
        const outcome = guard.value.* orelse return .{ .stale = loading };
        const plan = switch (outcome) {
            .ok => |*found| found,
            .err => return .{ .stale = loading },
        };
        const use = if (plan.alternate) |other| other.id == chosen else false;
        // Stale also when the request for these very visits has not been sent yet.
        const current = std.meta.eql(plan.seq, seq) and std.meta.eql(plan.options, options);
        return .{
            .generation = plan.serial *% 2 +% @intFromBool(use),
            .choice_gone = chosen != 0 and !use and plan.primary.id != chosen and plan.seq.len >= 2,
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
        return trips.addPlace(place, .end);
    }

    /// Adds a bundled place as the trip's first or last visit.
    pub fn addPlace(trips: *Trips, place: PlaceIndex, end: End) !VisitId {
        const open_doc = try trips.active();
        var next = try open_doc.store.getUntracked();
        const id = next.next_id;
        // Ids are never reused, so a file that starts the counter at its ceiling
        // leaves none to give.
        next.next_id = std.math.add(VisitId, id, 1) catch return error.VisitIdsExhausted;
        try trips.put(&next, .{ .id = id, .place = trips.map.places[place].key }, end);
        trips.frame_next = true;
        try open_doc.store.patch(next);
        return id;
    }

    pub const End = enum { start, end };

    /// Adds a point anywhere on the planet as the trip's first or last visit.
    /// Nothing already in the trip is replaced. Asking for the point that is
    /// already at that end adds nothing.
    pub fn addSpot(trips: *Trips, where: Spot, name: []const u8, end: End) !VisitId {
        // To the precision the trip file keeps (about 0.1 m), so the trip read back is this very trip, road chosen and all.
        const at: Spot = .{ .lat = @round(where.lat * 1e6) / 1e6, .lon = @round(where.lon * 1e6) / 1e6 };
        const open_doc = try trips.active();
        var next = try open_doc.store.getUntracked();
        if (next.stops.len != 0) {
            const edge = next.stops.slice()[if (end == .start) 0 else next.stops.len - 1];
            if (edge.spot and @abs(edge.lat - at.lat) < 1e-6 and @abs(edge.lon - at.lon) < 1e-6) return edge.id;
        }
        const id = next.next_id;
        next.next_id = std.math.add(VisitId, id, 1) catch return error.VisitIdsExhausted;
        var buf: [48]u8 = undefined;
        const label = if (name.len != 0) name else coordinates(&buf, at);
        const stop: Stop = .{ .id = id, .place = Stop.no_place, .spot = true, .lat = at.lat, .lon = at.lon, .label = text(Label, label) };
        try trips.put(&next, stop, end);
        trips.frame_next = true;
        try open_doc.store.patch(next);
        return id;
    }

    /// Puts a visit at one end. A trip that is full says so and is left as it was.
    fn put(trips: *Trips, next: *Trip, stop: Stop, end: End) !void {
        if (next.stops.len == max_stops) {
            try trips.notice.set(.full);
            return error.TripFull;
        }
        if (end == .start) try next.stops.insert(0, stop) else try next.stops.append(stop);
    }

    /// The first visit and the last change places; the visits between stay as they are.
    pub fn swapEnds(trips: *Trips) !void {
        const open_doc = try trips.active();
        var next = try open_doc.store.getUntracked();
        if (next.stops.len < 2) return;
        std.mem.swap(Stop, &next.stops.items()[0], &next.stops.items()[next.stops.len - 1]);
        trips.frame_next = true;
        try open_doc.store.patch(next);
    }

    /// The whole trip the other way round.
    pub fn reverse(trips: *Trips) !void {
        const open_doc = try trips.active();
        var next = try open_doc.store.getUntracked();
        if (next.stops.len < 2) return;
        std.mem.reverse(Stop, next.stops.items());
        trips.frame_next = true;
        try open_doc.store.patch(next);
    }

    /// Moves a visit to position `to`, counted from 0, in one step: the visits between shift along.
    pub fn moveTo(trips: *Trips, id: VisitId, to: usize) !void {
        const open_doc = try trips.active();
        var next = try open_doc.store.getUntracked();
        const at = find(&next, id) orelse return;
        const target = @min(to, next.stops.len - 1);
        if (target == at) return;
        const moved = try next.stops.orderedRemove(at);
        try next.stops.insert(target, moved);
        trips.frame_next = true;
        try open_doc.store.patch(next);
    }

    /// Asks the routing service again, after a failure.
    pub fn retry(trips: *Trips) !void {
        try trips.again.set(try trips.again.getUntracked() +% 1);
    }

    /// Rings a turn on the map, or none.
    pub fn showTurn(trips: *Trips, lit: ?Lit) !void {
        try trips.turn.set(lit);
    }

    pub fn removeStop(trips: *Trips, id: VisitId) !void {
        const open_doc = try trips.active();
        var next = try open_doc.store.getUntracked();
        _ = try next.stops.orderedRemove(find(&next, id) orelse return);
        if (try trips.notice.getUntracked() == .full) try trips.notice.set(.none);
        trips.frame_next = true;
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
        trips.frame_next = true;
        try open_doc.store.patch(next);
    }

    pub fn setMode(trips: *Trips, tag: Mode.Tag) !void {
        const mode = (try trips.active()).store.field(.mode);
        if (std.meta.activeTag(try mode.getUntracked()) == tag) return;
        // Another way of travelling is another route: it is brought into view when it lands.
        trips.frame_next = true;
        try mode.set(.fresh(tag));
    }

    pub fn setName(trips: *Trips, name: []const u8) !void {
        const field = (try trips.active()).store.field(.name);
        const next = text(Name, name);
        if (!std.meta.eql(try field.getUntracked(), next)) try field.set(next);
    }

    pub fn inspect(trips: *Trips, id: ?VisitId) !void {
        if (try trips.inspected.getUntracked() != id) try trips.inspected.set(id);
    }

    /// Chooses the first way or the second of the directions on show. What is
    /// kept is which road that is, so it stays chosen when it is offered again.
    pub fn chooseAlternate(trips: *Trips, alternate: bool) !void {
        const legs = try trips.legs.getUntracked();
        var id: u64 = 0;
        switch (legs.source) {
            .this_computer => {
                var guard = try trips.plan.read();
                defer guard.deinit();
                if (guard.value.*) |*outcome| switch (outcome.*) {
                    .ok => |*plan| id = plan.choice(alternate).id,
                    .err => {},
                };
            },
            .service => {
                var guard = try (try trips.service.value()).readUntracked();
                defer guard.deinit();
                if (guard.value.*) |*outcome| switch (outcome.*) {
                    .ok => |*plan| id = plan.choice(alternate).id,
                    .err => {},
                };
            },
        }
        const field = (try trips.active()).store.field(.way);
        const next: Way = if (id == 0) .{} else .{ .road = id, .visits = (try trips.sequence.getUntracked()).visits() };
        if (!std.meta.eql(try field.getUntracked(), next)) try field.set(next);
    }

    pub fn setShown(trips: *Trips, on: bool) !void {
        if (try trips.show.getUntracked() != on) try trips.show.set(on);
    }
};

/// "48.85837, 2.29448"
pub fn coordinates(buf: []u8, at: Spot) []const u8 {
    return std.mem.print(buf, "{d:.5}, {d:.5}", .{ at.lat, at.lon }) catch "";
}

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
//   spot=4 48.858370,2.294481 - Eiffel Tower<TAB>a note
//
// A `spot` is a point anywhere on the planet. A reader from before they existed skips the line.

const file_magic = "zkit-trip 1";

/// Writes `trip` as text. `buf` of `file_capacity` bytes is always enough.
pub const file_capacity = 256 + max_stops * 224;

pub fn writeFile(buf: []u8, trip: *const Trip) ![]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    const option: u1 = switch (trip.mode) {
        .walking => |o| @intFromBool(o.quiet_streets),
        .cycling => |o| @intFromBool(o.prefer_greenways),
        .driving => |o| @intFromBool(o.avoid_highways),
    };
    try w.print("{s}\nname={s}\nmode={t} {d}\nnext={d}\n", .{ file_magic, trip.name.slice(), std.meta.activeTag(trip.mode), option, trip.next_id });
    if (trip.way.road != 0) try w.print("way={d} {d}\n", .{ trip.way.road, trip.way.visits });
    for (trip.stops.slice()) |stop| {
        var key: [24]u8 = undefined;
        if (stop.spot) try w.print("spot={d} {d:.6},{d:.6} ", .{ stop.id, stop.lat, stop.lon }) else try w.print("stop={d} {s} ", .{ stop.id, try stop.place.write(&key) });
        if (stop.arrival) |arrival| try w.print("{d}:{d:0>2}", .{ arrival.minute / 60, arrival.minute % 60 }) else try w.writeAll("-");
        if (stop.spot) try w.print(" {s}\t{s}\n", .{ stop.label.slice(), stop.note.slice() }) else try w.print(" {s}\n", .{stop.note.slice()});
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
        } else if (std.mem.eql(u8, key, "way")) {
            var parts = std.mem.tokenizeScalar(u8, value, ' ');
            const road = std.fmt.parseInt(u64, parts.next() orelse "", 10) catch return error.NotATrip;
            const visits = std.fmt.parseInt(u64, parts.next() orelse "", 10) catch return error.NotATrip;
            trip.way = .{ .road = road, .visits = visits };
        } else if (std.mem.eql(u8, key, "next")) {
            trip.next_id = std.fmt.parseInt(VisitId, value, 10) catch return error.NotATrip;
        } else if (std.mem.eql(u8, key, "stop") or std.mem.eql(u8, key, "spot")) {
            var parts = std.mem.splitScalar(u8, value, ' ');
            const id = std.fmt.parseInt(VisitId, parts.next() orelse "", 10) catch return error.NotATrip;
            const where = parts.next() orelse "";
            const when = parts.next() orelse return error.NotATrip;
            // Ids are identity: zero, or the same id twice, makes the file unusable.
            if (id == 0 or find(&trip, id) != null) return error.NotATrip;
            var stop: Stop = undefined;
            if (key[1] == 'p') {
                const comma = std.mem.indexOfScalar(u8, where, ',') orelse return error.NotATrip;
                const lat = std.fmt.parseFloat(f64, where[0..comma]) catch return error.NotATrip;
                const lon = std.fmt.parseFloat(f64, where[comma + 1 ..]) catch return error.NotATrip;
                if (!(@abs(lat) <= 90 and @abs(lon) <= 180)) return error.NotATrip;
                const rest = parts.rest();
                const tab = std.mem.indexOfScalar(u8, rest, '\t') orelse rest.len;
                var buf: [48]u8 = undefined;
                const label = if (tab != 0) rest[0..tab] else coordinates(&buf, .{ .lat = lat, .lon = lon });
                stop = .{ .id = id, .place = Stop.no_place, .spot = true, .lat = lat, .lon = lon, .label = text(Label, label), .note = text(Note, rest[@min(rest.len, tab + 1)..]) };
            } else stop = .{ .id = id, .place = PlaceKey.parse(where) orelse return error.NotATrip, .note = text(Note, parts.rest()) };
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
const testing = @import("../testing.zig");

const Rig = struct {
    map: Map,
    host: testing.Host,
    box: route.Box,
    owner: g.Owner,
    trips: Trips,
    offline: g.RwSignal(bool),
    /// The shared client is between online and offline.
    switching: g.RwSignal(bool),

    fn start(rig: *Rig) !void {
        return rig.startWith(0);
    }

    /// Starts with the stand-in for the routing service answering.
    fn startFar(rig: *Rig) !void {
        try rig.startWith(0);
        try rig.trips.attach(Service.backend);
    }

    /// Runs until the stand-in has been called this many times.
    fn reached(rig: *Rig, calls: u32) !void {
        for (0..5000) |_| {
            if (Service.calls.load(.seq_cst) >= calls) return;
            try rig.host.turn();
            rig.host.ms(1);
        }
        return error.Timeout;
    }

    fn startWith(rig: *Rig, route_delay_ms: u32) !void {
        rig.map = try Map.load(t.allocator, Map.embedded);
        rig.host.init();
        rig.box = .{};
        rig.owner = try g.Owner.new(&rig.host.rt);
        rig.offline = try .new(rig.owner, false);
        rig.switching = try .new(rig.owner, false);
        Service.reset();
        try rig.trips.init(t.allocator, rig.owner, &rig.map, .{ .worker = &rig.host.worker, .box = &rig.box, .route_delay_ms = route_delay_ms, .offline = rig.offline, .service_switching = rig.switching });
    }

    fn stop(rig: *Rig) void {
        Service.release.store(true, .seq_cst);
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

/// A stand-in for the routing service. Each call is numbered; a test can hold
/// calls back, make them fail, and see which were called back.
const Service = struct {
    var calls: std.atomic.Value(u32) = .init(0);
    var canceled: std.atomic.Value(u32) = .init(0);
    var release: std.atomic.Value(bool) = .init(false);
    /// Which calls (counted from 0) wait for `release`, as bits.
    var held: std.atomic.Value(u32) = .init(0);
    /// What a call fails with: 0 nothing, else an index into `failures`.
    var failing: [8]std.atomic.Value(u8) = @splat(.init(0));
    /// Every answer is the same length, so the same road is the same road from call to call.
    var fixed: std.atomic.Value(bool) = .init(false);
    /// The service lists its two ways the other way round.
    var swapped: std.atomic.Value(bool) = .init(false);
    const failures = [_]anyerror{ error.NoRoute, error.Timeout, error.RateLimited, error.ResponseTooLarge, error.Offline };

    fn reset() void {
        calls.store(0, .seq_cst);
        canceled.store(0, .seq_cst);
        release.store(false, .seq_cst);
        held.store(0, .seq_cst);
        swapped.store(false, .seq_cst);
        fixed.store(false, .seq_cst);
        for (&failing) |*slot| slot.store(0, .seq_cst);
    }

    fn fail(call: usize, with: anyerror) void {
        for (failures, 1..) |known, code| if (known == with) failing[call].store(@intCast(code), .seq_cst);
    }

    /// A route of `1000 * (call + 1)` metres straight from the first visit to
    /// the last, with a second way when driving.
    fn answer(control: g.Control, req: *const far.Request) anyerror!far.Plan {
        const n = calls.fetchAdd(1, .seq_cst);
        if (held.load(.seq_cst) & (@as(u32, 1) << @intCast(n)) != 0) {
            while (!release.load(.seq_cst)) {
                control.check() catch |err| {
                    _ = canceled.fetchAdd(1, .seq_cst);
                    return err;
                };
                try control.io.sleep(.fromMilliseconds(1), .awake);
            }
        }
        if (n < failing.len) {
            const code = failing[n].load(.seq_cst);
            if (code != 0) return failures[code - 1];
        }
        const first = req.seq.at[0].?;
        const last = req.seq.at[req.seq.len - 1].?;
        const geometry = [_]far.LatLon{ .{ .lat = first.lat, .lon = first.lon }, .{ .lat = last.lat, .lon = last.lon } };
        const metres: f64 = if (fixed.load(.seq_cst)) 7000 else @floatFromInt(1000 * (n + 1));
        var names: [max_stops][80]u8 = undefined;
        var steps: [max_stops]far.ServiceStep = undefined;
        var service_legs: [max_stops - 1]far.ServiceLeg = undefined;
        for (0..req.seq.len - 1) |i| {
            const to = req.seq.at[i + 1].?;
            steps[i] = .{
                .position = .{ .lat = to.lat, .lon = to.lon },
                .road_name = "",
                .travel_mode = "",
                .instruction = try std.fmt.bufPrint(&names[i], "Arrive at {s}", .{req.names[i + 1].slice()}),
                .distance_m = 0,
                .duration_s = 0,
                .maneuver = .{ .kind = .arrive },
            };
            service_legs[i] = .{ .distance_m = metres / @as(f64, @floatFromInt(req.seq.len - 1)), .duration_s = 60, .steps = steps[i..][0..1] };
        }
        const one: far.ServiceRoute = .{ .distance_m = metres, .duration_s = 60 * @as(f64, @floatFromInt(req.seq.len - 1)), .geometry = &geometry, .legs = service_legs[0 .. req.seq.len - 1] };
        // The second way: two minutes longer, all of it on the first leg.
        var slower_legs = service_legs;
        slower_legs[0].duration_s += 120;
        var two = one;
        two.duration_s += 120;
        two.legs = slower_legs[0 .. req.seq.len - 1];
        // A way round, listed second, or first when the test says the service changed its mind.
        const bend = [_]far.LatLon{ geometry[0], .{ .lat = first.lat + 0.01, .lon = last.lon }, geometry[1] };
        two.geometry = &bend;
        two.distance_m += 500;
        const routes = if (swapped.load(.seq_cst)) [_]far.ServiceRoute{ two, one } else [_]far.ServiceRoute{ one, two };
        return far.planOf(control.gpa, req, if (req.mode == .driving) &routes else routes[0..1], &.{});
    }

    const backend: far.Backend = .{ .route = answer };
};

const eiffel: Spot = .{ .lat = 48.858370, .lon = 2.294481 };
const louvre: Spot = .{ .lat = 48.860611, .lon = 2.337644 };
const pioneer_square: Spot = .{ .lat = 45.51890, .lon = -122.67930 };

test "points on the bundled map are routed on this computer, and the routing service is never asked" {
    var rig: Rig = undefined;
    try rig.startFar();
    defer rig.stop();
    const trips = &rig.trips;
    try rig.offline.set(true);
    _ = try trips.addSpot(pioneer_square, "Pioneer Courthouse Square", .end);
    _ = try trips.addPlace(rig.named("Powell's City of Books"), .start);
    const seq = try trips.sequence.get();
    try t.expect(!seq.far);
    try t.expectEqual(null, seq.place[1]);
    const legs = try rig.legs();
    try t.expectEqual(Source.this_computer, legs.source);
    try t.expectEqual(far.Failure.none, legs.failure);
    try t.expect(!legs.stale and !legs.none);
    try t.expectEqual(Leg.State.routed, legs.leg[0].state);
    try t.expect(legs.leg[0].metres > 300 and legs.leg[0].metres < 3000);
    try t.expectEqual(0, Service.calls.load(.seq_cst));
    // The last turn names the point as the user knows it.
    var guard = try trips.plan.read();
    defer guard.deinit();
    const steps = guard.value.*.?.ok.primary.steps;
    try t.expectEqualStrings("Arrive at Pioneer Courthouse Square", steps[steps.len - 1].text());
}

test "a trip that leaves the bundled map is the routing service's, whole, and says so" {
    var rig: Rig = undefined;
    try rig.startFar();
    defer rig.stop();
    const trips = &rig.trips;
    _ = try trips.addSpot(louvre, "Louvre Museum", .end);
    // One visit: nothing to ask.
    try t.expectEqual(0, Service.calls.load(.seq_cst));
    _ = try trips.addSpot(eiffel, "Eiffel Tower", .start);
    try trips.setMode(.driving);
    // On its way: nothing stands in for the answer.
    const waiting = try trips.legs.get();
    try t.expect(waiting.stale and waiting.none);
    try t.expectEqual(Source.service, waiting.source);
    var legs = try rig.legs();
    try t.expect((try trips.sequence.get()).far);
    try t.expectEqual(Source.service, legs.source);
    try t.expect(!legs.stale and !legs.none and legs.has_alternate);
    try t.expectEqual(routing.Mode.driving, legs.mode);
    const first_metres = legs.total().metres;
    // The other way is the same trip with its own numbers.
    try trips.chooseAlternate(true);
    legs = try trips.legs.get();
    try t.expect(legs.alternate);
    try t.expectEqual(first_metres, legs.total().metres);
    try t.expectEqual(180, legs.total().seconds);
    // A place in Portland joins it: still one trip, one answer, from the service.
    const calls = Service.calls.load(.seq_cst);
    _ = try trips.addPlace(rig.named("Powell's City of Books"), .end);
    legs = try rig.legs();
    try t.expectEqual(calls + 1, Service.calls.load(.seq_cst));
    try t.expectEqual(3, legs.seq.len);
    try t.expectEqual(Source.service, legs.source);
    try t.expectEqual(2, legs.total().routed);
    // The bundled router worked on none of it.
    var guard = try trips.plan.read();
    defer guard.deinit();
    try t.expectEqual(0, guard.value.*.?.ok.primary.line.len);
}

test "an answer from the routing service is let go of when the trip no longer asks for it" {
    var rig: Rig = undefined;
    try rig.startFar();
    defer rig.stop();
    const trips = &rig.trips;
    const far_end = try trips.addSpot(louvre, "Louvre Museum", .end);
    _ = try trips.addSpot(eiffel, "Eiffel Tower", .start);
    _ = try rig.legs();
    {
        var guard = try (try trips.service.value()).readUntracked();
        defer guard.deinit();
        try t.expect(guard.value.* != null);
    }
    try t.expect(try trips.service.publishedId() != null);
    // One visit left: nothing to ask, and the line that was drawn is not kept.
    try trips.removeStop(far_end);
    _ = try trips.legs.get();
    try rig.host.settle();
    var guard = try (try trips.service.value()).readUntracked();
    defer guard.deinit();
    try t.expect(guard.value.* == null);
    try t.expectEqual(null, try trips.service.publishedId());
    try t.expect(!try trips.service.pending());
}

test "changing how you travel calls the slower answers back: drive, walk, drive shows only the last" {
    var rig: Rig = undefined;
    try rig.startFar();
    defer rig.stop();
    const trips = &rig.trips;
    try trips.setMode(.driving);
    _ = try trips.addSpot(eiffel, "Eiffel Tower", .end);
    _ = try trips.addSpot(louvre, "Louvre Museum", .end);
    const before = try rig.legs();
    try t.expectEqual(1000, before.total().metres);
    // What a view would draw, each time anything it reads changes: never a
    // route for one way of travelling passed off as current for another.
    const Watcher = struct {
        var wrong: u32 = 0;
        fn look(watched: *Trips) anyerror!void {
            const shown = try watched.legs.get();
            const mode = (try watched.options.get()).mode;
            if (!shown.stale and !shown.none and shown.mode != mode) wrong += 1;
        }
    };
    Watcher.wrong = 0;
    _ = try g.RenderEffect.new(rig.owner, trips, Watcher.look);

    Service.held.store(0b110, .seq_cst);
    try trips.setMode(.walking);
    try rig.reached(2);
    // The drive stays on show, marked as the route before.
    var legs = try trips.legs.get();
    try t.expect(legs.stale and !legs.none);
    try t.expectEqual(routing.Mode.driving, legs.mode);
    try t.expectEqual(1000, legs.total().metres);
    try trips.setMode(.cycling);
    try rig.reached(3);
    Service.held.store(0, .seq_cst);
    try trips.setMode(.driving);
    try rig.reached(4);
    try rig.host.settle();
    // Both held answers were called back, and neither was ever shown.
    try t.expectEqual(2, Service.canceled.load(.seq_cst));
    legs = try trips.legs.get();
    try t.expect(!legs.stale);
    try t.expectEqual(routing.Mode.driving, legs.mode);
    try t.expectEqual(4000, legs.total().metres);
    Service.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expectEqual(4000, (try trips.legs.get()).total().metres);
    try t.expectEqual(0, Watcher.wrong);
}

test "Offline Only asks nobody and says so; the visits are kept and asked about once it is off" {
    var rig: Rig = undefined;
    try rig.startFar();
    defer rig.stop();
    const trips = &rig.trips;
    try rig.offline.set(true);
    _ = try trips.addSpot(eiffel, "Eiffel Tower", .end);
    _ = try trips.addSpot(louvre, "Louvre Museum", .end);
    var legs = try rig.legs();
    try t.expectEqual(far.Failure.offline, legs.failure);
    try t.expect(legs.none and !legs.stale);
    try t.expectEqual(2, legs.seq.len);
    try t.expectEqual(0, Service.calls.load(.seq_cst));
    try trips.retry();
    try rig.host.settle();
    try t.expectEqual(0, Service.calls.load(.seq_cst));
    try rig.offline.set(false);
    legs = try rig.legs();
    try t.expectEqual(1, Service.calls.load(.seq_cst));
    try t.expectEqual(far.Failure.none, legs.failure);
    try t.expect(!legs.none and !legs.stale);
    // Going offline with an answer on its way calls it back, and the route is not shown as current.
    Service.held.store(0b10, .seq_cst);
    try trips.setMode(.cycling);
    try rig.reached(2);
    try rig.offline.set(true);
    try rig.host.settle();
    try t.expectEqual(1, Service.canceled.load(.seq_cst));
    try t.expectEqual(far.Failure.offline, (try trips.legs.get()).failure);
}

test "Offline Only calls the question back at once, and nothing is asked until the client is back online" {
    var rig: Rig = undefined;
    try rig.startFar();
    defer rig.stop();
    const trips = &rig.trips;
    Service.held.store(0b1, .seq_cst);
    _ = try trips.addSpot(eiffel, "Eiffel Tower", .end);
    _ = try trips.addSpot(louvre, "Louvre Museum", .end);
    try rig.reached(1);
    try t.expect(trips.ticket != null);
    // The switch itself retires the question: no turn of the loop is needed, so a queued job cannot slip out first.
    try rig.offline.set(true);
    try t.expect(trips.ticket == null);
    try t.expect(try trips.asked.getUntracked() == null);
    try rig.host.settle();
    try t.expect(!try trips.service.pending());
    try t.expectEqual(1, Service.canceled.load(.seq_cst));
    // Back on, while the client is still being told: nobody is asked, and no "offline" failure is left behind.
    try rig.switching.set(true);
    try rig.offline.set(false);
    try rig.host.settle();
    try t.expectEqual(1, Service.calls.load(.seq_cst));
    try rig.switching.set(false);
    const legs = try rig.legs();
    try t.expectEqual(2, Service.calls.load(.seq_cst));
    try t.expectEqual(far.Failure.none, legs.failure);
    try t.expect(!legs.none and !legs.stale);
}

test "a choice of road belongs to its trip and its visits: a new trip, or other visits, has made none" {
    var rig: Rig = undefined;
    try rig.startFar();
    defer rig.stop();
    const trips = &rig.trips;
    Service.fixed.store(true, .seq_cst);
    try trips.setMode(.driving);
    _ = try trips.addSpot(eiffel, "Eiffel Tower", .end);
    _ = try trips.addSpot(louvre, "Louvre Museum", .end);
    _ = try rig.legs();
    try trips.chooseAlternate(true);
    try t.expect((try rig.legs()).alternate);
    // The file keeps the choice with the trip.
    var buf: [file_capacity]u8 = undefined;
    const kept = try parseFile(try writeFile(&buf, &try (try trips.active()).store.getUntracked()));
    try t.expect(kept.way.road != 0);
    // Another visit: other roads altogether. Nothing was chosen among them, and nothing is said to be missing.
    const third = try trips.addSpot(.{ .lat = 48.8738, .lon = 2.2950 }, "Arc de Triomphe", .end);
    var legs = try rig.legs();
    try t.expect(!legs.alternate and !legs.choice_gone);
    try t.expectEqual(0, try trips.chosen.get());
    // The visits as they were: the choice is theirs still.
    try trips.removeStop(third);
    legs = try rig.legs();
    try t.expect(legs.alternate and !legs.choice_gone);
    // A new trip somewhere else has no choice to miss.
    try trips.open(.{});
    try trips.setMode(.walking);
    _ = try trips.addSpot(.{ .lat = 35.6812, .lon = 139.7671 }, "Tokyo Station", .end);
    _ = try trips.addSpot(.{ .lat = 35.6586, .lon = 139.7454 }, "Tokyo Tower", .end);
    legs = try rig.legs();
    try t.expect(!legs.none and !legs.choice_gone);
    // The trip that was kept opens with its choice.
    try trips.open(kept);
    legs = try rig.legs();
    try t.expect(legs.alternate and !legs.choice_gone);
    // A merged copy brings visits, not somebody else's choice of road.
    var theirs = kept;
    theirs.way = .{ .road = 5, .visits = kept.way.visits };
    _ = try trips.merge(theirs);
    try t.expect((try rig.legs()).alternate);
}

test "another way of travelling is a new route to bring into view; a trip opened from a file is not" {
    var rig: Rig = undefined;
    try rig.startFar();
    defer rig.stop();
    const trips = &rig.trips;
    try trips.open(try parseFile("zkit-trip 1\nmode=driving 0\nspot=1 48.858370,2.294481 - Eiffel Tower\t\nspot=2 48.860611,2.337644 - Louvre Museum\t\n"));
    _ = try rig.legs();
    try t.expect(!trips.frame_next);
    try trips.setMode(.driving);
    try t.expect(!trips.frame_next);
    try trips.setMode(.walking);
    try t.expect(trips.frame_next);
}

test "a point is kept as exactly as the trip file writes it, so the trip read back is the same trip" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop();
    const trips = &rig.trips;
    _ = try trips.addSpot(.{ .lat = 45.5228493817, .lon = -122.6848834561 }, "", .end);
    _ = try trips.addSpot(.{ .lat = 45.5214105049, .lon = -122.6801850313 }, "", .end);
    const before = try (try trips.active()).store.getUntracked();
    const visits = (try trips.sequence.get()).visits();
    var buf: [file_capacity]u8 = undefined;
    const back = try parseFile(try writeFile(&buf, &before));
    for (before.stops.slice(), back.stops.slice()) |mine, read| {
        try t.expectEqual(mine.lat, read.lat);
        try t.expectEqual(mine.lon, read.lon);
    }
    try trips.open(back);
    try t.expectEqual(visits, (try trips.sequence.get()).visits());
}

test "a full trip says so and stays as it was; the ends swap in one step" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop();
    const trips = &rig.trips;
    var first: VisitId = 0;
    for (0..max_stops) |i| {
        const id = try trips.addSpot(.{ .lat = 45.52 + @as(f64, @floatFromInt(i)) * 0.0001, .lon = -122.68 }, "", .end);
        if (i == 0) first = id;
    }
    try t.expectError(error.TripFull, trips.addSpot(.{ .lat = 45.53, .lon = -122.68 }, "One too many", .end));
    try t.expectError(error.TripFull, trips.addPlace(0, .start));
    try t.expectEqual(Notice.full, try trips.notice.get());
    var seq = try trips.sequence.get();
    try t.expectEqual(max_stops, seq.len);
    try t.expectEqual(first, seq.id[0]);
    // The ends change places and the visits between keep their order.
    const second = seq.id[1];
    const last = seq.id[max_stops - 1];
    try trips.swapEnds();
    seq = try trips.sequence.get();
    try t.expectEqual(last, seq.id[0]);
    try t.expectEqual(second, seq.id[1]);
    try t.expectEqual(first, seq.id[max_stops - 1]);
    // Room again: the notice has nothing left to say.
    try trips.removeStop(first);
    try t.expectEqual(Notice.none, try trips.notice.get());
    _ = try trips.addSpot(.{ .lat = 45.53, .lon = -122.68 }, "Now it fits", .end);
}

test "the warning before New is for the trip as it stood: any change to the trip takes it back" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop();
    const trips = &rig.trips;
    _ = try trips.addSpot(.{ .lat = 45.521977, .lon = -122.679961 }, "One", .end);
    // Arming does not disarm itself, and waiting changes nothing.
    try trips.notice.set(.{ .confirm_new = 1 });
    try rig.host.settle();
    try t.expectEqual(1, (try trips.notice.get()).confirm_new);
    // Another visit: the trip warned about is not this one.
    _ = try trips.addSpot(.{ .lat = 45.519617, .lon = -122.674811 }, "Two", .end);
    try t.expectEqual(Notice.none, try trips.notice.getUntracked());
    // The same two visits the other way round is a change too, with the count unchanged.
    try trips.notice.set(.{ .confirm_new = 2 });
    try trips.reverse();
    try t.expectEqual(Notice.none, try trips.notice.getUntracked());
    // So is a note.
    try trips.notice.set(.{ .confirm_new = 2 });
    const first = (try trips.sequence.get()).id[0];
    try (try trips.active()).stops().atKey(first).field(.note).set(text(Note, "bring a coat"));
    try t.expectEqual(Notice.none, try trips.notice.getUntracked());
    // Other notices are left alone.
    try trips.notice.set(.saved);
    try trips.setMode(.driving);
    try t.expectEqual(Notice.saved, try trips.notice.getUntracked());
}

test "two roads that part between two junctions are two roads" {
    const Fork = struct {
        var swapped = std.atomic.Value(bool).init(false);
        fn answer(ctl: g.Control, req: *const far.Request) anyerror!far.Plan {
            var north: [47]far.LatLon = undefined;
            for (&north, 0..) |*p, i| p.* = .{ .lat = 48.858, .lon = 2.29 + @as(f64, @floatFromInt(i)) * 0.001 };
            var south = north;
            north[21].lat += 0.001;
            south[21].lat -= 0.001;
            const legs1 = [_]far.ServiceLeg{.{ .distance_m = 3600, .duration_s = 490, .steps = &.{} }};
            const legs2 = [_]far.ServiceLeg{.{ .distance_m = 3600, .duration_s = 570, .steps = &.{} }};
            const a: far.ServiceRoute = .{ .distance_m = 3600, .duration_s = 490, .legs = &legs1, .geometry = &north };
            const b: far.ServiceRoute = .{ .distance_m = 3600, .duration_s = 570, .legs = &legs2, .geometry = &south };
            return far.planOf(ctl.gpa, req, if (swapped.load(.seq_cst)) &.{ b, a } else &.{ a, b }, &.{});
        }
    };
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop();
    Fork.swapped.store(false, .seq_cst);
    const trips = &rig.trips;
    try trips.attach(.{ .route = Fork.answer });
    try trips.setMode(.driving);
    _ = try trips.addSpot(.{ .lat = 48.858, .lon = 2.29 }, "Start", .start);
    _ = try trips.addSpot(.{ .lat = 48.858, .lon = 2.336 }, "End", .end);
    try t.expectEqual(490, (try rig.legs()).total().seconds);
    try trips.chooseAlternate(true);
    try t.expectEqual(570, (try rig.legs()).total().seconds);
    try trips.chooseAlternate(false);
    try t.expectEqual(490, (try rig.legs()).total().seconds);
    try trips.chooseAlternate(true);
    Fork.swapped.store(true, .seq_cst);
    try trips.retry();
    try t.expectEqual(570, (try rig.legs()).total().seconds);
}

test "no way between two visits is said plainly, keeps the visits, and does not spoil the next trip" {
    var rig: Rig = undefined;
    try rig.startFar();
    defer rig.stop();
    const trips = &rig.trips;
    Service.fail(0, error.NoRoute);
    Service.fail(1, error.Timeout);
    Service.fail(3, error.ResponseTooLarge);
    const ocean = try trips.addSpot(.{ .lat = 40.0, .lon = -35.0 }, "", .end);
    _ = try trips.addSpot(louvre, "Louvre Museum", .end);
    var legs = try rig.legs();
    try t.expectEqual(far.Failure.no_route, legs.failure);
    try t.expect(legs.none and !legs.stale);
    try t.expectEqual(2, (try trips.sequence.get()).len);
    // A point with no name is called by where it is.
    try t.expectEqualStrings("40.00000, -35.00000", (try trips.names.get())[0].slice());
    // Asked again by hand: this time it is slow, which is a different thing to say.
    try trips.retry();
    legs = try rig.legs();
    try t.expectEqual(far.Failure.slow, legs.failure);
    // Another trip: its answer is its own.
    try trips.removeStop(ocean);
    _ = try trips.addSpot(eiffel, "Eiffel Tower", .start);
    // While it is asked, the failure before says nothing about these visits.
    const asking = try trips.legs.get();
    try t.expectEqual(far.Failure.none, asking.failure);
    try t.expect(asking.stale);
    legs = try rig.legs();
    try t.expectEqual(far.Failure.none, legs.failure);
    try t.expect(!legs.none and !legs.stale);
    try t.expectEqual(3000, legs.total().metres);
    // An answer too long to take: said, and the route before it is not passed off as this one.
    try trips.setMode(.cycling);
    legs = try rig.legs();
    try t.expectEqual(far.Failure.too_long, legs.failure);
    try t.expect(legs.none);
    try trips.setMode(.walking);
    legs = try rig.legs();
    try t.expectEqual(far.Failure.none, legs.failure);
    try t.expectEqual(5000, legs.total().metres);
}

test "the way chosen is that road wherever the service lists it, and when it is not offered that is said" {
    var rig: Rig = undefined;
    try rig.startFar();
    defer rig.stop();
    const trips = &rig.trips;
    Service.fixed.store(true, .seq_cst);
    try trips.setMode(.driving);
    _ = try trips.addSpot(eiffel, "Eiffel Tower", .end);
    _ = try trips.addSpot(louvre, "Louvre Museum", .end);
    var legs = try rig.legs();
    try t.expect(legs.has_alternate and !legs.alternate and !legs.choice_gone);
    try t.expectEqual(60, legs.total().seconds);
    try trips.chooseAlternate(true);
    legs = try trips.legs.get();
    try t.expect(legs.alternate);
    try t.expectEqual(180, legs.total().seconds);
    const road = try trips.chosen.get();
    try t.expect(road != 0);
    // Asked again, the service lists the same two ways the other way round. The road chosen is still the one shown.
    Service.swapped.store(true, .seq_cst);
    try trips.retry();
    legs = try rig.legs();
    try t.expectEqual(2, Service.calls.load(.seq_cst));
    try t.expect(!legs.alternate and !legs.choice_gone);
    try t.expectEqual(180, legs.total().seconds);
    try t.expectEqual(road, try trips.chosen.get());
    // On foot there is one way and it is another road: shown, and not passed off as the choice.
    Service.swapped.store(false, .seq_cst);
    try trips.setMode(.walking);
    legs = try rig.legs();
    try t.expect(!legs.alternate and legs.choice_gone);
    try t.expectEqual(60, legs.total().seconds);
    // Back in the car the choice is offered again, and is taken up again.
    try trips.setMode(.driving);
    legs = try rig.legs();
    try t.expect(legs.alternate and !legs.choice_gone);
    try t.expectEqual(180, legs.total().seconds);
    // Choosing the first way is a choice too.
    try trips.chooseAlternate(false);
    legs = try trips.legs.get();
    try t.expect(!legs.alternate and !legs.choice_gone);
    try t.expectEqual(60, legs.total().seconds);
}

test "an answer still on its way for Paris never touches a Portland trip started since" {
    var rig: Rig = undefined;
    try rig.startFar();
    defer rig.stop();
    const trips = &rig.trips;
    Service.held.store(0b1, .seq_cst);
    Service.fail(1, error.Timeout);
    const far_from = try trips.addSpot(eiffel, "Eiffel Tower", .end);
    const far_to = try trips.addSpot(louvre, "Louvre Museum", .end);
    try rig.reached(1);
    // The trip becomes a walk in Portland, offline, while Paris is still being asked.
    try trips.removeStop(far_from);
    try trips.removeStop(far_to);
    _ = try trips.addPlace(rig.named("Powell's City of Books"), .end);
    _ = try trips.addPlace(rig.named("Shake Shack"), .end);
    try rig.offline.set(true);
    // Called back on the next turn of the loop, before any answer: nothing of it is expected any more.
    try rig.host.turn();
    try t.expectEqual(null, try trips.asked.get());
    try t.expectEqual(null, trips.ticket);
    var legs = try rig.legs();
    try t.expectEqual(1, Service.canceled.load(.seq_cst));
    try t.expectEqual(Source.this_computer, legs.source);
    try t.expectEqual(far.Failure.none, legs.failure);
    try t.expect(!legs.stale and !legs.none);
    const walk = legs.total().metres;
    Service.release.store(true, .seq_cst);
    try rig.host.settle();
    legs = try trips.legs.get();
    try t.expectEqual(Source.this_computer, legs.source);
    try t.expectEqual(walk, legs.total().metres);
    // The same two points again, online: asked afresh, and the answer shown is this asking's own.
    try rig.offline.set(false);
    try trips.open(.{});
    _ = try trips.addSpot(eiffel, "Eiffel Tower", .end);
    _ = try trips.addSpot(louvre, "Louvre Museum", .end);
    legs = try rig.legs();
    try t.expectEqual(2, Service.calls.load(.seq_cst));
    try t.expectEqual(far.Failure.slow, legs.failure);
    try trips.retry();
    legs = try rig.legs();
    try t.expectEqual(far.Failure.none, legs.failure);
    try t.expectEqual(3000, legs.total().metres);
}

test "with no routing service a trip beyond the map says so, and one on the map is untouched" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop();
    const trips = &rig.trips;
    _ = try trips.addSpot(eiffel, "Eiffel Tower", .end);
    _ = try trips.addSpot(louvre, "Louvre Museum", .end);
    const legs = try rig.legs();
    try t.expectEqual(far.Failure.unavailable, legs.failure);
    try t.expectEqual(0, Service.calls.load(.seq_cst));
}

test "naming an end adds a visit there and replaces nothing; the trip reverses and a visit moves in one step" {
    var rig: Rig = undefined;
    try rig.startFar();
    defer rig.stop();
    const trips = &rig.trips;
    const powells = try trips.addStop(rig.named("Powell's City of Books"));
    const shack = try trips.addStop(rig.named("Shake Shack"));
    const to = try trips.addSpot(louvre, "Louvre Museum", .end);
    const from = try trips.addSpot(eiffel, "Eiffel Tower", .start);
    var seq = try trips.sequence.get();
    try t.expectEqualSlices(VisitId, &.{ from, powells, shack, to }, seq.id[0..seq.len]);
    // The same point at the same end again: nothing new.
    try t.expectEqual(to, try trips.addSpot(louvre, "Louvre Museum", .end));
    try t.expectEqual(from, try trips.addSpot(eiffel, "", .start));
    try t.expectEqual(4, (try trips.sequence.get()).len);
    // The same point at the other end is a round trip.
    const back = try trips.addSpot(eiffel, "Eiffel Tower", .end);
    try trips.reverse();
    seq = try trips.sequence.get();
    try t.expectEqualSlices(VisitId, &.{ back, to, shack, powells, from }, seq.id[0..seq.len]);
    try trips.moveTo(from, 1);
    try trips.moveTo(back, 99);
    seq = try trips.sequence.get();
    try t.expectEqualSlices(VisitId, &.{ from, to, shack, powells, back }, seq.id[0..seq.len]);
    try t.expectEqual(eiffel, seq.at[0].?);
    try t.expect(seq.place[2] != null and seq.at[2] != null);
    try rig.host.settle();
}

test "a trip file keeps points on the planet, and a file from before them still opens" {
    var trip: Trip = .{ .name = text(Name, "Paris"), .mode = .{ .driving = .{} } };
    try trip.stops.append(.{ .id = 1, .place = Stop.no_place, .spot = true, .lat = eiffel.lat, .lon = eiffel.lon, .label = text(Label, "Tour Eiffel \u{2013} 東京"), .note = text(Note, "meet at the north pillar") });
    try trip.stops.append(.{ .id = 2, .place = .{ .kind = .way, .id = 34198762 }, .arrival = .{ .minute = 19 * 60 + 30 } });
    try trip.stops.append(.{ .id = 5, .place = Stop.no_place, .spot = true, .lat = -33.856784, .lon = 151.215297, .label = text(Label, "Sydney Opera House"), .arrival = .{ .minute = 5 } });
    trip.next_id = 6;
    var buf: [file_capacity]u8 = undefined;
    const bytes = try writeFile(&buf, &trip);
    const back = try parseFile(bytes);
    try t.expect(std.meta.eql(trip, back));
    // A reader from before points skips their lines and keeps the rest in order.
    try t.expect(std.mem.indexOf(u8, bytes, "\nspot=1 48.858370,2.294481 - Tour Eiffel") != null);
    try t.expect(std.mem.indexOf(u8, bytes, "\nstop=2 w34198762 19:30 \n") != null);
    // A point with no name is called by where it is; one off the planet is no trip.
    const bare = try parseFile("zkit-trip 1\nspot=1 10.5,-20.25 -\n");
    try t.expectEqualStrings("10.50000, -20.25000", bare.stops.slice()[0].label.slice());
    try t.expectError(error.NotATrip, parseFile("zkit-trip 1\nspot=1 95.0,10.0 - Nowhere\t\n"));
    try t.expectError(error.NotATrip, parseFile("zkit-trip 1\nspot=1 nan,10.0 - Nowhere\t\n"));
    // The fullest trip there can be fits the buffer.
    var full: Trip = .{ .name = text(Name, &@as([40]u8, @splat('n'))) };
    for (0..max_stops) |i| try full.stops.append(.{ .id = std.math.maxInt(VisitId) - 1 - @as(VisitId, @intCast(i)), .place = Stop.no_place, .spot = true, .lat = -89.123456, .lon = -179.123456, .label = text(Label, &@as([64]u8, @splat('L'))), .note = text(Note, &@as([72]u8, @splat('N'))), .arrival = .{ .minute = 23 * 60 + 59 } });
    _ = try writeFile(&buf, &full);
}

test "a trip stays small" {
    // Stores copy values, so a visit and a whole trip must be cheap to copy.
    // A visit that is a point on the planet carries its own position and name,
    // which a bundled place looks up: 88 bytes more a visit than before them.
    try t.expect(@sizeOf(Stop) <= 216);
    try t.expect(@sizeOf(Trip) <= 5376);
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
