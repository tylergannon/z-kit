//! Places anywhere in the world: searching for them, the card for one of
//! them, and the ones the user saved.
//!
//! Everything a widget shows is derived here from a few inputs: the text in
//! the search box, the question last sent, the card that is open, and the
//! book of saved places and recent searches. The network is only ever touched
//! on a worker, through `world_services`, with the worker's own cancel flag;
//! a question that has been overtaken is called back at once so it gives up
//! its place in the queue.
//!
//! An answer is shown only for the question it answers. Search answers carry
//! the serial of their question, details carry the place they are about, and
//! both are checked against what is on screen now, so a late reply can never
//! fill a cleared box, a different card or a closed one.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const s = @import("reactive_stores");
const ws = @import("world_services");
const wt = @import("world_tiles");
const state = @import("../state.zig");
const jump = @import("jump.zig");

/// Text kept by value, cut at a whole character if it is too long.
pub fn Str(comptime capacity: usize) type {
    return struct {
        bytes: [capacity]u8 = @splat(0),
        len: u16 = 0,

        const Self = @This();

        pub fn from(raw: []const u8) Self {
            var out: Self = .{};
            out.set(raw);
            return out;
        }

        pub fn set(self: *Self, raw: []const u8) void {
            var n = @min(raw.len, capacity);
            // Never half a character.
            while (n != 0 and n < raw.len and (raw[n] & 0xC0) == 0x80) n -= 1;
            @memcpy(self.bytes[0..n], raw[0..n]);
            @memset(self.bytes[n..], 0);
            self.len = @intCast(n);
        }

        pub fn text(self: *const Self) []const u8 {
            return self.bytes[0..self.len];
        }

        /// The text with a zero after it, for C.
        pub fn z(self: *const Self, buf: *[capacity + 1]u8) [*:0]const u8 {
            @memcpy(buf[0..self.len], self.text());
            buf[self.len] = 0;
            return @ptrCast(buf);
        }

        pub fn eql(a: *const Self, b: *const Self) bool {
            return std.mem.eql(u8, a.text(), b.text());
        }
    };
}

pub const Text = Str(120);
pub const OsmType = ws.OsmRef.Type;

pub const Place = struct {
    lat: f64 = 0,
    lon: f64 = 0,
    osm: ?ws.OsmRef = null,
    name: Str(160) = .{},
    /// What kind of thing it is, in plain words: "Café", "Station", "City".
    kind: Str(48) = .{},
    /// Where it is, widest last: "Minato, Tokyo, Japan".
    where: Str(120) = .{},
    address: Str(160) = .{},
    /// The neighbourhood, when the search gave one: what tells two branches in one district apart.
    quarter: Str(64) = .{},
    /// The zoom level that shows it well.
    level: f32 = 16,

    /// One number per place, for telling two apart and for keeping a saved one.
    pub fn id(p: *const Place) u64 {
        if (p.osm) |ref| return (@as(u64, @backingInt(ref.type)) + 1) << 60 | (ref.id & ((1 << 60) - 1));
        // No OSM object behind it (typed coordinates): the spot itself, to about a metre.
        const lat: i64 = @intFromFloat(@round(p.lat * 1e5));
        const lon: i64 = @intFromFloat(@round(p.lon * 1e5));
        return @as(u64, @bitCast(lat * 40_000_000 + lon)) & ((1 << 60) - 1);
    }

    pub fn fromCoordinates(lat: f64, lon: f64) Place {
        var p: Place = .{ .lat = lat, .lon = lon, .level = 15 };
        var buf: [48]u8 = undefined;
        p.name.set(std.fmt.bufPrint(&buf, "{d:.5}, {d:.5}", .{ lat, lon }) catch "");
        p.kind.set("Coordinates");
        return p;
    }
};

/// What a place's own record adds to its card. An empty field is a fact not known.
pub const Facts = struct {
    hours: Str(200) = .{},
    phone: Str(48) = .{},
    website: Str(200) = .{},
    cuisine: Str(80) = .{},
    wheelchair: Str(40) = .{},
    address: Str(160) = .{},

    pub fn any(f: *const Facts) bool {
        return f.hours.len + f.phone.len + f.website.len + f.cuisine.len + f.wheelchair.len + f.address.len != 0;
    }
};

pub const max_results = 10;
/// Every place kept: the ones under Saved, and the ones a guide, Home or Work points at.
pub const max_saved = 96;
pub const max_recents = 8;

pub const Found = struct {
    /// The question this answers.
    serial: u32 = 0,
    /// Read from the downloaded maps: names only, and a street's place is roughly right.
    local: bool = false,
    items: [max_results]Place = undefined,
    len: u8 = 0,

    pub fn list(f: *const Found) []const Place {
        return f.items[0..f.len];
    }
};

pub const Saved = struct {
    /// This save's own number: given once, kept on disk, never given again.
    /// It is not which place this is (`place.id()` says that, and it can change
    /// when a bare point is found to be a known place); it is which save this is.
    id: u32,
    place: Place,
    facts: Facts = .{},
    /// Listed under Saved, with a star. A place kept only because a guide,
    /// Home or Work points at it is not: taking the star off a place that is
    /// in a guide leaves it in the guide.
    starred: bool = true,
};

/// What is kept between runs.
pub const Book = struct {
    saved: s.Vec(Saved, max_saved) = .{},
    recents: s.Vec(Text, max_recents) = .{},
    /// The number the next save gets. Kept on disk, so a number taken out is never given again.
    next_id: u32 = 1,

    pub const store_options = .{
        .saved = .{ .key = .id },
        .next_id = .{ .patch = keepHighest },
    };

    fn keepHighest(mine: *u32, incoming: u32) void {
        mine.* = @max(mine.*, incoming);
    }

    /// Takes the next number for a new save.
    pub fn take(book: *Book) u32 {
        const id = book.next_id;
        book.next_id += 1;
        return id;
    }
};

/// The question last sent to the search service.
pub const Asked = struct {
    text: Text,
    serial: u32,
    /// The middle of the map when it was sent, and how much ground the map showed.
    at: ws.LatLon,
    level: f32,
    /// The dispatch that carries it. Null when it could not be started.
    ticket: ?u64 = null,
    /// Asked for the part of the world on show only ("Search This Area").
    here: bool = false,
    /// The part of the world it was asked for, when it was for a part: the area
    /// on show, or the neighbourhood of the view for a kind of place ("bakery").
    within: ?ws.Bounds = null,
    /// Answered from the names on the downloaded maps, not by the search service.
    local: bool = false,
};

pub const Status = enum {
    /// Nothing typed.
    idle,
    /// The text is coordinates: no search is needed for those.
    coordinates,
    /// Typed, and the answer is not here yet.
    waiting,
    /// Typed, but never sent: it was typed offline and the connection is back.
    /// Nothing typed offline is sent without the user saying so.
    unsent,
    ok,
    /// Answered: nothing by that name.
    empty,
    /// The Offline Only switch is on.
    offline,
    /// The service asked for a pause.
    limited,
    /// No answer in time.
    slow,
    failed,
};

pub const FactsState = union(enum) {
    /// Nothing to fetch, or nothing more to say.
    none,
    loading,
    ready: Facts,
    unavailable,
};

pub const Card = struct {
    place: Place,
    /// Counts cards opened, so the same place opened twice is two visits.
    visit: u32,
    /// This visit saved the place while it was still only a point. The book
    /// says what is saved; this says only whose save it was, so that naming
    /// the point moves this visit's save and no bookmark made before it.
    saved_here: bool = false,
    /// The map it was opened from. When that map closes, the card goes with it.
    pane: u8 = 0,
};

pub const SearchInput = struct {
    backend: Backend,
    text: Text,
    serial: u32,
    bias: ?ws.LatLon,
    /// Only places inside this are wanted.
    within: ?ws.Bounds = null,
    /// When set, the names on the downloaded maps in this store answer, and nobody is asked.
    local: ?*wt.store.Store = null,
};

pub const DetailsInput = struct {
    backend: Backend,
    osm: ws.OsmRef,
};

pub const Details = struct {
    osm: ws.OsmRef,
    found: bool,
    facts: Facts,
};

/// Who answers. In the app it is `world_services`; a test puts its own two
/// functions here and needs no network.
/// A question about one point: what stands there.
pub const WhereInput = struct { backend: Backend, lat: f64, lon: f64 };
pub const Where = struct { found: bool, place: Place = .{ .lat = 0, .lon = 0 } };

pub const Backend = struct {
    client: ?*ws.Client = null,
    /// Added before every call, to watch overlapping ones. `ZKIT_MAPS_SERVICE_DELAY_MS`.
    delay_ms: u32 = 0,
    find: *const fn (g.Control, *const SearchInput) anyerror!Found = findByService,
    look: *const fn (g.Control, *const DetailsInput) anyerror!Details = lookByService,
    where: *const fn (g.Control, *const WhereInput) anyerror!Where = whereByService,
};

/// A mark on the map for a world place.
pub const Pin = struct {
    /// Where, in the map's own units.
    x: f64,
    y: f64,
    kind: Kind,
    /// Which result or which kept place.
    index: u8 = 0,
    /// For a guide's place: the symbol and colour of the first guide it is in.
    symbol: u8 = 0,
    tint: u8 = 0,

    /// A kept place wears one mark: Home or Work before the star, the star before a guide's badge.
    pub const Kind = enum { result, saved, open, guide, home, work };
};

pub const Pins = struct {
    items: [max_results + max_saved + 1]Pin = undefined,
    len: u8 = 0,

    pub fn list(p: *const Pins) []const Pin {
        return p.items[0..p.len];
    }
};

/// Which list the arrow keys walk.
pub const Listing = enum { none, results, recents };

/// What a card button last said, under the buttons.
pub const Note = enum { none, copied_coordinates, copied_address, book_full };

const SearchAction = g.Action(SearchInput, Found);
const DetailsAction = g.Action(DetailsInput, Details);

/// Typing pauses this long before a question is sent, so a word typed
/// quickly is one or two questions, not one per letter.
pub const typing_pause_ms = 300;

/// What a search of the downloaded maps is, said wherever its answers are shown.
pub const local_notice = "Search names on the downloaded map. Street locations are approximate. House numbers and some businesses won\u{2019}t appear.";

pub const World = struct {
    app: *state.App,
    /// Null when the app runs with nothing to ask (a failed start).
    backend: ?Backend = null,

    text: g.RwSignal(Text),
    asked: g.RwSignal(?Asked),
    /// The row the arrow keys are on, if any.
    cursor: g.RwSignal(?u8),
    card: g.RwSignal(?Card),
    /// The search box has the keyboard.
    focused: g.RwSignal(bool),
    /// The pause after typing is running: the question goes out when it ends.
    pausing: g.RwSignal(bool),
    /// The dispatch fetching the open card's details, if one is.
    details_asked: g.RwSignal(?u64),
    note: g.RwSignal(Note),
    book: s.Store(Book),

    search: SearchAction,
    search_ticket: ?SearchAction.Ticket = null,
    details: DetailsAction,
    details_ticket: ?DetailsAction.Ticket = null,
    /// Which record a name clicked on the map belongs to.
    named: g.Action(WhereInput, Where) = undefined,
    named_ticket: ?g.Action(WhereInput, Where).Ticket = null,
    named_asked: ?struct { ticket: u64, visit: u32 } = null,
    serial: u32 = 0,
    visits: u32 = 0,
    /// The pause after typing. Removed in `deinit`.
    timer: c.guint = 0,
    /// Carries the Offline Only switch to the client, one call at a time.
    offline_told: bool = false,

    status: g.Memo(Status) = undefined,
    listing: g.Memo(Listing) = undefined,
    /// Saved places, the results on show and the open card's place, in drawing order.
    pins: g.Memo(Pins) = undefined,
    rows: g.Memo(Found) = undefined,
    /// The map has moved away from where the answer on show was asked for.
    moved: g.Memo(bool) = undefined,
    /// The map the user last touched shows somewhere far from the bundled Portland map.
    away: g.Memo(bool) = undefined,
    facts: g.Memo(FactsState) = undefined,
    /// Whether the open card's place is in the book.
    card_saved: g.Memo(bool) = undefined,

    /// `world` must stay at this address.
    pub fn init(world: *World, app: *state.App, owner: g.Owner, worker: *g.Worker) !void {
        world.* = .{
            .app = app,
            .text = try .new(owner, .{}),
            .asked = try .new(owner, null),
            .cursor = try .new(owner, null),
            .card = try .new(owner, null),
            .focused = try .new(owner, false),
            .pausing = try .new(owner, false),
            .details_asked = try .new(owner, null),
            .note = try .new(owner, .none),
            .book = try s.Store(Book).new(owner, .{}),
            .search = try .new(owner, worker, find),
            .details = try .new(owner, worker, lookUp),
        };
        world.status = try .new(owner, world, computeStatus);
        world.rows = try .new(owner, world, computeRows);
        world.listing = try .new(owner, world, computeListing);
        world.pins = try .new(owner, world, computePins);
        world.moved = try .new(owner, world, computeMoved);
        world.away = try .new(owner, world, computeAway);
        world.named = try .new(owner, worker, whereAt);
        world.facts = try .new(owner, world, computeFacts);
        world.card_saved = try .new(owner, world, computeCardSaved);
        // Immediate: the switch has stopped everything by the time setting it returns.
        _ = try g.ImmediateEffect.new(owner, world, offlineChanged);
        _ = try g.watch(owner, world, statusOf, onStatus, false);
        _ = try g.watch(owner, world, coverage, coverageChanged, false);
        _ = try g.watch(owner, world, arrivedDetails, keepDetails, false);
        // From the first look on: a map can close before this has looked once.
        _ = try g.watch(owner, world, cardOrphaned, closeOrphan, true);
        _ = try g.watch(owner, world, arrivedNamed, knowNamed, false);
    }

    pub fn deinit(world: *World) void {
        if (world.timer != 0) _ = c.g_source_remove(world.timer);
        world.timer = 0;
    }

    // ---- searching ----

    /// The search box changed. Nothing is sent yet: typing pauses first.
    pub fn typed(world: *World, raw: []const u8) !void {
        const text: Text = .from(std.mem.trim(u8, raw, " \t"));
        if (text.eql(&try world.text.getUntracked())) return;
        try world.text.set(text);
        if (try world.cursor.getUntracked() != null) try world.cursor.set(null);
        world.rest();
        try world.callBack();
        if (try world.asked.getUntracked() != null) try world.asked.set(null);
        if (!try world.searchable(text)) return;
        world.timer = c.g_timeout_add(typing_pause_ms, onPause, world);
        try world.pausing.set(true);
    }

    /// Whether this text is a question for the search service at all.
    fn searchable(world: *World, text: Text) !bool {
        if (text.len < 2 or jump.coordinates(text.text()) != null) return false;
        if (try world.app.prefs.offline_only.getUntracked()) return world.onDisk() != null;
        return world.backend != null;
    }

    /// The store whose downloaded maps can be searched by name: there is one
    /// once an offline area has been downloaded whole.
    fn onDisk(world: *World) ?*wt.store.Store {
        const areas = &world.app.areas;
        const base = areas.base orelse return null;
        for (areas.infos) |*info| if (info.updated_at != 0) return base.store;
        return null;
    }

    /// Which downloaded maps there are to search: changes when one is added, made whole or taken away.
    fn coverage(world: *World) anyerror!u64 {
        var key: u64 = 0;
        for (try world.app.areas.list()) |*info| {
            if (info.updated_at != 0) key +%= std.hash.int(info.id) +% 1;
        }
        return key;
    }

    /// An answer from the downloaded maps is only as good as the maps it was read from.
    /// When those change under it, the same question is put to what is there now;
    /// with none left, the answer goes and the words wait for Enter.
    fn coverageChanged(world: *World, now: u64, was: ?u64) anyerror!void {
        if (was == now) return;
        const asked = try world.asked.getUntracked() orelse return;
        if (!asked.local) return;
        if (world.onDisk() != null and asked.text.eql(&try world.text.getUntracked())) return world.send(.{ .on_disk = asked });
        try world.callBack();
        try world.asked.set(null);
    }

    /// The same, for a memo: it is told when the list of areas changes.
    fn onDiskTracked(world: *World) !?*wt.store.Store {
        _ = try world.app.areas.list();
        return world.onDisk();
    }

    fn rest(world: *World) void {
        if (world.timer != 0) _ = c.g_source_remove(world.timer);
        world.timer = 0;
        if (world.pausing.getUntracked() catch false) world.pausing.set(false) catch |err| std.log.warn("world search pause: {t}", .{err});
    }

    /// Removed in `rest`, so the world is alive.
    fn onPause(data: ?*anyopaque) callconv(.c) c.gboolean {
        const world: *World = @ptrCast(@alignCast(data.?));
        world.timer = 0;
        world.rest();
        world.ask() catch |err| std.log.warn("world search could not start: {t}", .{err});
        return 0;
    }

    /// Sends the text now in the box, for the map as it stands: Enter, Retry,
    /// "Search this area", or the end of the typing pause.
    pub fn ask(world: *World) !void {
        return world.send(.anywhere);
    }

    /// The same, for the part of the world the map shows now and nowhere else.
    pub fn askHere(world: *World) !void {
        return world.send(.here);
    }

    /// Retry: the question as it was asked, for the same part of the world,
    /// wherever the map has gone since. A new text is a new question.
    pub fn askAgain(world: *World) !void {
        const asked = try world.asked.getUntracked() orelse return world.ask();
        const text = try world.text.getUntracked();
        return world.send(if (asked.text.eql(&text)) .{ .as_before = asked } else .anywhere);
    }

    const Area = union(enum) {
        anywhere,
        here,
        as_before: Asked,
        /// The same question, put to the downloaded maps because the service could not be reached.
        on_disk: Asked,
    };

    fn send(world: *World, area: Area) !void {
        world.rest();
        const text = try world.text.getUntracked();
        if (!try world.searchable(text)) return;
        const offline = try world.app.prefs.offline_only.getUntracked();
        // Offline the downloaded maps answer; so they do for a question the service could not take.
        const local: ?*wt.store.Store = if (offline or area == .on_disk or (area == .as_before and area.as_before.local)) world.onDisk() else null;
        if (local == null and (offline or area == .on_disk)) return;
        const backend = world.backend orelse if (local != null) Backend{} else return;
        var here = world.view();
        var here_only = area == .here and here.bounds != null;
        var within: ?ws.Bounds = switch (area) {
            .here => here.bounds,
            // A kind of place means the ones around here, not one far away that has the word in its name.
            // The downloaded maps know names, not kinds: "bakery" there is a name like any other.
            .anywhere => if (local == null and ws.geocode.categoryTags(text.text()).len != 0) around(here) else null,
            .as_before, .on_disk => |asked| asked.within,
        };
        switch (area) {
            .as_before, .on_disk => |asked| {
                here.at = asked.at;
                here.level = asked.level;
                here_only = asked.here;
            },
            else => {},
        }
        if (within) |box| if (!box.valid()) {
            within = null;
            here_only = false;
        };
        try world.callBack();
        if (try world.cursor.getUntracked() != null) try world.cursor.set(null);
        world.serial +%= 1;
        // The newest question retires the ones before it and calls their workers back.
        world.search_ticket = world.search.dispatchLatest(.{
            .backend = backend,
            .text = text,
            .serial = world.serial,
            .bias = here.at,
            .within = within,
            .local = local,
        }) catch |err| switch (err) {
            error.Disposed => return err,
            // Could not start: the status says so, since no dispatch carries this question.
            else => null,
        };
        try world.asked.set(.{
            .text = text,
            .serial = world.serial,
            .at = here.at,
            .level = here.level,
            .ticket = if (world.search_ticket) |ticket| ticket.id else null,
            .here = here_only,
            .within = within,
            .local = local != null,
        });
    }

    fn statusOf(world: *World) anyerror!Status {
        return world.status.get();
    }

    /// The service could not be reached: where there are downloaded maps, their
    /// names answer the same question instead, and the list says that is what it shows.
    fn onStatus(world: *World, status: Status, _: ?Status) anyerror!void {
        if (status != .failed and status != .slow) return;
        const asked = try world.asked.getUntracked() orelse return;
        if (asked.local or world.onDisk() == null) return;
        if (!asked.text.eql(&try world.text.getUntracked())) return;
        try world.send(.{ .on_disk = asked });
    }

    /// Calls back the question in the air, if any: its worker stops and the
    /// service's one place in the queue is free for the next.
    fn callBack(world: *World) !void {
        const ticket = world.search_ticket orelse return;
        world.search_ticket = null;
        try ticket.abort();
    }

    /// The view, widened to a neighbourhood when it shows only a few streets.
    fn around(here: View) ?ws.Bounds {
        const shown = here.bounds orelse return null;
        const reach = 0.04;
        const wide = reach / @max(0.2, @cos(std.math.degreesToRadians(here.at.lat)));
        var box = shown;
        box.south = @max(-85, @min(box.south, here.at.lat - reach));
        box.north = @min(85, @max(box.north, here.at.lat + reach));
        if (box.east >= box.west and box.east - box.west < 2 * wide) {
            box.west = here.at.lon - wide;
            box.east = here.at.lon + wide;
            if (box.west < -180) box.west += 360;
            if (box.east > 180) box.east -= 360;
        }
        return box;
    }

    const View = struct { at: ws.LatLon, level: f32, bounds: ?ws.Bounds = null };

    /// The middle of the map the user last touched.
    fn view(world: *World) View {
        const app = world.app;
        const fallback: View = .{ .at = .{ .lat = app.map.lat0, .lon = app.map.lon0 }, .level = 12 };
        const active = app.active_pane.getUntracked() catch return fallback;
        const pane = (app.panes[active].getUntracked() catch return fallback) orelse return fallback;
        const cam = pane.camera.getUntracked() catch return fallback;
        const at = app.map.world.latLon(.{ .x = cam.x, .y = cam.y });
        // What the map shows, unless that is more than once round the planet.
        const size = pane.size.getUntracked() catch return fallback;
        const half_w = size.w / 2 / cam.zoom;
        const half_h = size.h / 2 / cam.zoom;
        const nw = app.map.world.latLon(.{ .x = cam.x - half_w, .y = cam.y - half_h });
        const se = app.map.world.latLon(.{ .x = cam.x + half_w, .y = cam.y + half_h });
        const shown: ?ws.Bounds = if (size.w < 1 or 2 * half_w >= app.map.world.width()) null else .{ .south = se.lat, .west = nw.lon, .north = nw.lat, .east = se.lon };
        return .{ .at = .{ .lat = std.math.clamp(at.lat, -85, 85), .lon = at.lon }, .level = @floatCast(app.map.world.level(cam.zoom)), .bounds = shown };
    }

    fn computeStatus(world: *World) anyerror!Status {
        const text = try world.text.get();
        if (text.len == 0) return .idle;
        if (jump.coordinates(text.text()) != null) return .coordinates;
        if (text.len < 2) return .idle;
        const local = try world.onDiskTracked() != null;
        if (try world.app.prefs.offline_only.get() and !local) return .offline;
        if (world.backend == null and !local) return .failed;
        const asked = try world.asked.get() orelse return if (try world.pausing.get()) .waiting else .unsent;
        if (!asked.text.eql(&text)) return .waiting;
        const ticket = asked.ticket orelse return .failed;
        if (try world.search.pending()) return .waiting;
        // The outcome kept is this question's own, success or failure. One left
        // by an earlier question says nothing about this one.
        if (try world.search.publishedId() != ticket) return .unsent;
        var guard = try (try world.search.value()).read();
        defer guard.deinit();
        const outcome = guard.value.* orelse return .unsent;
        return switch (outcome) {
            .ok => |found| if (found.serial != asked.serial) .unsent else if (found.len == 0) .empty else .ok,
            .err => |err| switch (err) {
                error.Offline => .offline,
                error.RateLimited => .limited,
                error.Timeout => .slow,
                else => .failed,
            },
        };
    }

    fn computeRows(world: *World) anyerror!Found {
        if (try world.status.get() != .ok) return .{};
        var guard = try (try world.search.value()).read();
        defer guard.deinit();
        const outcome = guard.value.* orelse return .{};
        return switch (outcome) {
            .ok => |found| found,
            .err => .{},
        };
    }

    fn computeMoved(world: *World) anyerror!bool {
        const status = try world.status.get();
        if (status != .ok and status != .empty) return false;
        const asked = try world.asked.get() orelse return false;
        const app = world.app;
        const pane = try app.panes[try app.active_pane.get()].get() orelse return false;
        const cam = try pane.camera.get();
        const size = try pane.size.get();
        const then = app.map.world.fromLatLon(.{ .lat = asked.at.lat, .lon = asked.at.lon });
        // A third of the view away, or a zoom level in or out, is somewhere else.
        const far = @max(@abs(cam.x - then.x) * cam.zoom / @max(1, size.w), @abs(cam.y - then.y) * cam.zoom / @max(1, size.h));
        return far > 0.33 or @abs(app.map.world.level(cam.zoom) - asked.level) > 1;
    }

    fn computeAway(world: *World) anyerror!bool {
        const app = world.app;
        const pane = try app.panes[try app.active_pane.get()].get() orelse return false;
        const cam = try pane.camera.get();
        const at = app.map.world.latLon(.{ .x = cam.x, .y = cam.y });
        return metres(at.lat, at.lon, app.map.lat0, app.map.lon0) > 60_000;
    }

    fn computeListing(world: *World) anyerror!Listing {
        if (try world.status.get() == .ok) return .results;
        if ((try world.text.get()).len != 0 or !try world.focused.get()) return .none;
        return if ((try world.book.field(.recents).get()).len != 0) .recents else .none;
    }

    /// One mark per place: the open card's place is drawn once, as the open one.
    /// A saved place that is also among the results stands where the result
    /// says it is now: its star and its row open the same spot.
    fn current(entry: *const Saved, rows: *const Found) *const Place {
        for (rows.list()) |*row| if (row.id() == entry.place.id()) return row;
        return &entry.place;
    }

    fn computePins(world: *World) anyerror!Pins {
        var pins: Pins = .{};
        const map = world.app.map.world;
        const card = try world.card.get();
        const open_id: ?u64 = if (card) |open_card| open_card.place.id() else null;
        const rows = try world.rows.get();
        var saved_ids: [max_saved]u64 = undefined;
        {
            var guard = try world.book.field(.saved).read();
            defer guard.deinit();
            for (guard.value.slice(), 0..) |*entry, i| {
                saved_ids[i] = entry.place.id();
                if (entry.place.id() == open_id) continue;
                const kind = try world.app.guides.markOf(entry) orelse continue;
                const place = current(entry, &rows);
                const at = map.fromLatLon(.{ .lat = place.lat, .lon = place.lon });
                var mark: Pin = .{ .x = at.x, .y = at.y, .kind = kind, .index = @intCast(i) };
                if (kind == .guide) if (try world.app.guides.lookOf(.{ .kind = .save, .id = entry.id })) |look| {
                    mark.symbol = look.symbol;
                    mark.tint = look.colour;
                };
                pins.items[pins.len] = mark;
                pins.len += 1;
            }
        }
        // A saved place among the results keeps its saved look.
        const saved_count = pins.len;
        for (rows.list(), 0..) |row, i| {
            const id = row.id();
            if (id == open_id) continue;
            // Told apart by which place it is, not by where it stands: two
            // places on one spot are two marks, one place is one.
            const kept = for (pins.items[0..saved_count]) |pin| {
                if (saved_ids[pin.index] == id) break true;
            } else false;
            if (kept) continue;
            const at = map.fromLatLon(.{ .lat = row.lat, .lon = row.lon });
            pins.items[pins.len] = .{ .x = at.x, .y = at.y, .kind = .result, .index = @intCast(i) };
            pins.len += 1;
        }
        if (card) |open_card| {
            const at = map.fromLatLon(.{ .lat = open_card.place.lat, .lon = open_card.place.lon });
            pins.items[pins.len] = .{ .x = at.x, .y = at.y, .kind = .open };
            pins.len += 1;
        }
        return pins;
    }

    /// The place a pin stands for.
    pub fn pinPlace(world: *World, pin: Pin) ?Place {
        switch (pin.kind) {
            .open => return if (world.card.getUntracked() catch null) |card| card.place else null,
            .result => {
                const rows = world.rows.getUntracked() catch return null;
                return if (pin.index < rows.len) rows.items[pin.index] else null;
            },
            .saved, .guide, .home, .work => {
                const book = world.book.getUntracked() catch return null;
                const rows = world.rows.getUntracked() catch return null;
                return if (pin.index < book.saved.len) current(&book.saved.slice()[pin.index], &rows).* else null;
            },
        }
    }

    /// Opens the place a pin stands for.
    pub fn openPin(world: *World, pin: Pin) !void {
        switch (pin.kind) {
            .open => {},
            .result => {
                const rows = try world.rows.getUntracked();
                if (pin.index < rows.len) try world.open(rows.items[pin.index]);
            },
            .saved, .guide, .home, .work => {
                const book = try world.book.getUntracked();
                if (pin.index < book.saved.len) {
                    const rows = try world.rows.getUntracked();
                    try world.open(current(&book.saved.slice()[pin.index], &rows).*);
                }
            },
        }
    }

    /// Moves the keyboard's row. `by` is +1 or -1; past either end it leaves the list.
    pub fn step(world: *World, by: i8) !void {
        const count: i16 = switch (try world.listing.getUntracked()) {
            .none => 0,
            .results => (try world.rows.getUntracked()).len,
            .recents => @intCast((try world.book.getUntracked()).recents.len),
        };
        if (count == 0) return;
        const now: i16 = if (try world.cursor.getUntracked()) |at| at else -1;
        const next = now + by;
        try world.cursor.set(if (next < 0 or next >= count) null else @intCast(next));
    }

    // ---- the card ----

    /// Opens the card for a place, at once, from what is already known. Only
    /// one card is open at a time: the Portland card closes.
    pub fn open(world: *World, place: Place) !void {
        try world.dropDetails();
        try world.dropNamed();
        world.visits +%= 1;
        try world.app.select(null);
        try world.app.tools.closeCard();
        if (try world.note.getUntracked() != .none) try world.note.set(.none);
        try world.card.set(.{ .place = place, .visit = world.visits, .pane = try world.app.active_pane.getUntracked() });
        try world.fetchDetails();
    }

    /// The open card learns more about its place: what stands at a point that
    /// was opened as coordinates, or which record a name on the map belongs to.
    /// Only the card of that visit; one opened since is left alone.
    pub fn adopt(world: *World, visit_id: u32, place: Place) !void {
        const card = try world.card.getUntracked() orelse return;
        if (card.visit != visit_id) return;
        try world.dropDetails();
        // Saved on this visit while it was still only a point: the save is of
        // this place, so it goes over to the place's own identity. If that
        // place is kept already, both stay as they are: nothing the user kept
        // is taken away or folded into another on its own, and whatever points
        // at either still finds it. A bookmark of the bare point made on an
        // earlier visit stays as it is too.
        const was = card.place.id();
        const now = place.id();
        if (card.saved_here and was != now) {
            var book = try world.book.getUntracked();
            const known = for (book.saved.slice()) |entry| {
                if (entry.place.id() == now) break true;
            } else false;
            for (book.saved.items(), 0..) |*entry, i| {
                if (entry.place.id() != was) continue;
                _ = i;
                if (known) break;
                // The same save, now of the place found there: its own number and its star stay.
                entry.* = .{ .id = entry.id, .place = place, .starred = entry.starred };
                try world.book.patch(book);
                break;
            }
        }
        try world.card.set(.{ .place = place, .visit = card.visit, .pane = card.pane });
        try world.fetchDetails();
    }

    /// Opens the card for a place named on the map. The name and the spot are
    /// known at once; which record it is, and so its details, is asked for and
    /// taken only if what comes back has that name.
    pub fn openNamed(world: *World, place: Place, fly: bool) !void {
        if (fly) try world.visit(place) else try world.open(place);
        const card = try world.card.getUntracked() orelse return;
        const backend = world.backend orelse return;
        if (try world.app.prefs.offline_only.getUntracked()) return;
        world.named_ticket = world.named.dispatchLatest(.{ .backend = backend, .lat = place.lat, .lon = place.lon }) catch |err| switch (err) {
            error.Disposed => return err,
            else => null,
        };
        world.named_asked = if (world.named_ticket) |ticket| .{ .ticket = ticket.id, .visit = card.visit } else null;
    }

    fn arrivedNamed(world: *World) anyerror!usize {
        return (try world.named.version()).get();
    }

    fn knowNamed(world: *World, _: usize, _: ?usize) anyerror!void {
        const asked = world.named_asked orelse return;
        if (try world.named.pending()) return;
        world.named_asked = null;
        world.named_ticket = null;
        if (try world.named.publishedId() != asked.ticket) return;
        const card = try world.card.getUntracked() orelse return;
        if (card.visit != asked.visit) return;
        var found: ?Place = null;
        {
            var guard = try (try world.named.value()).readUntracked();
            defer guard.deinit();
            const outcome = guard.value.* orelse return;
            switch (outcome) {
                .ok => |where| if (where.found) {
                    found = where.place;
                },
                .err => {},
            }
        }
        var place = found orelse return;
        // The nearest thing to the spot may be the shop next door. Only the one with this name is it.
        if (!sameName(place.name.text(), card.place.name.text())) return;
        place.lat = card.place.lat;
        place.lon = card.place.lon;
        place.name = card.place.name;
        place.level = card.place.level;
        try world.adopt(asked.visit, place);
    }

    fn dropNamed(world: *World) !void {
        world.named_asked = null;
        const ticket = world.named_ticket orelse return;
        world.named_ticket = null;
        try ticket.abort();
    }

    /// The open card's map is gone.
    fn cardOrphaned(world: *World) anyerror!bool {
        const card = try world.card.get() orelse return false;
        return try world.app.panes[card.pane].get() == null;
    }

    /// A card does not outlive the map it was opened from, nor does its request.
    fn closeOrphan(world: *World, orphaned: bool, _: ?bool) anyerror!void {
        if (orphaned) try world.close();
    }

    pub fn close(world: *World) !void {
        try world.dropDetails();
        try world.dropNamed();
        if (try world.card.getUntracked() != null) try world.card.set(null);
    }

    /// Opens a place's card and flies the map to it.
    pub fn visit(world: *World, place: Place) !void {
        try world.open(place);
        try world.app.camera.jumpTo(place.lat, place.lon, place.level);
    }

    /// Every result on the map at once, clear of the panels.
    pub fn frameAll(world: *World) !void {
        const rows = try world.rows.getUntracked();
        if (rows.len == 0) return;
        const app = world.app;
        const first = app.map.world.fromLatLon(.{ .lat = rows.items[0].lat, .lon = rows.items[0].lon });
        var x0 = first.x;
        var x1 = first.x;
        var y0 = first.y;
        var y1 = first.y;
        for (rows.list()[1..]) |place| {
            var at = app.map.world.fromLatLon(.{ .lat = place.lat, .lon = place.lon });
            // The short way round from the first one, so Fiji and Samoa are neighbours.
            at.x = app.map.world.nearest(first.x, at.x);
            x0 = @min(x0, at.x);
            x1 = @max(x1, at.x);
            y0 = @min(y0, at.y);
            y1 = @max(y1, at.y);
        }
        const serial = if (try app.camera.show_area.getUntracked()) |last| last.serial +% 1 else 0;
        try app.camera.show_area.set(.{ .rect = .{ .x0 = @floatCast(x0), .y0 = @floatCast(y0), .x1 = @floatCast(x1), .y1 = @floatCast(y1) }, .serial = serial });
    }

    /// Opens a row of the answer on show, flies there, and remembers the search.
    pub fn choose(world: *World, index: usize) !void {
        const rows = try world.rows.getUntracked();
        if (index >= rows.len) return;
        const place = rows.items[index];
        try world.remember(try world.text.getUntracked());
        try world.visit(place);
    }

    pub fn retryDetails(world: *World) !void {
        try world.dropDetails();
        try world.fetchDetails();
    }

    fn dropDetails(world: *World) !void {
        if (try world.details_asked.getUntracked() != null) try world.details_asked.set(null);
        const ticket = world.details_ticket orelse return;
        world.details_ticket = null;
        try ticket.abort();
    }

    fn fetchDetails(world: *World) !void {
        const card = try world.card.getUntracked() orelse return;
        const osm = card.place.osm orelse return;
        const backend = world.backend orelse return;
        if (try world.app.prefs.offline_only.getUntracked()) return;
        // A saved place already has what was fetched for it: the service is not asked twice.
        if (world.savedFacts(card.place.id())) |facts| if (facts.any()) return;
        world.details_ticket = world.details.dispatchLatest(.{ .backend = backend, .osm = osm }) catch |err| switch (err) {
            error.Disposed => return err,
            else => null,
        };
        try world.details_asked.set(if (world.details_ticket) |ticket| ticket.id else null);
    }

    fn savedFacts(world: *World, id: u64) ?Facts {
        const book = world.book.getUntracked() catch return null;
        for (book.saved.slice()) |entry| if (entry.place.id() == id) return entry.facts;
        return null;
    }

    fn computeFacts(world: *World) anyerror!FactsState {
        const card = try world.card.get() orelse return .none;
        const id = card.place.id();
        const saved = try world.book.field(.saved).get();
        for (saved.slice()) |entry| if (entry.place.id() == id and entry.facts.any()) return .{ .ready = entry.facts };
        // Which record this is, is still being asked: for a name clicked on the
        // map, or for a point whose What's Here was handed to this visit.
        // Until that answers, nothing is known to be missing.
        if (try world.named.pending()) return .loading;
        if (try world.app.tools.menu_asked.get()) |asked| {
            if (asked.visit == card.visit and asked.ticket != null) return .loading;
        }
        const osm = card.place.osm orelse return .none;
        if (world.backend == null or try world.app.prefs.offline_only.get()) return .none;
        // No dispatch carries this visit (it could not start, or the card was
        // opened offline): say so, with Retry. An outcome an earlier visit left
        // behind, success or failure, is not this visit's.
        const ticket = try world.details_asked.get() orelse return .unavailable;
        if (try world.details.pending()) return .loading;
        if (try world.details.publishedId() != ticket) return .unavailable;
        var guard = try (try world.details.value()).read();
        defer guard.deinit();
        const outcome = guard.value.* orelse return .unavailable;
        return switch (outcome) {
            // Details for another place say nothing about this one.
            .ok => |d| if (!d.osm.eql(osm)) .unavailable else if (d.found and d.facts.any()) .{ .ready = d.facts } else .none,
            .err => .unavailable,
        };
    }

    fn computeCardSaved(world: *World) anyerror!bool {
        const card = try world.card.get() orelse return false;
        const id = card.place.id();
        var guard = try world.book.field(.saved).read();
        defer guard.deinit();
        for (guard.value.slice()) |entry| if (entry.place.id() == id) return entry.starred;
        return false;
    }

    fn arrivedDetails(world: *World) anyerror!usize {
        return (try world.details.version()).get();
    }

    /// Details that arrived for a saved place are kept with it, so the card
    /// opens with them offline and after a restart.
    fn keepDetails(world: *World, _: usize, _: ?usize) anyerror!void {
        var found: ?Details = null;
        {
            var guard = try (try world.details.value()).readUntracked();
            defer guard.deinit();
            if (guard.value.*) |outcome| switch (outcome) {
                .ok => |d| found = d,
                .err => {},
            };
        }
        const d = found orelse return;
        if (!d.found or !d.facts.any()) return;
        const key = (Place{ .osm = d.osm }).id();
        var book = try world.book.getUntracked();
        for (book.saved.items()) |*entry| {
            if (entry.place.id() != key) continue;
            entry.facts = d.facts;
            return world.book.patch(book);
        }
    }

    // ---- the book ----

    /// Saves the open card's place, or takes it out again. False if the book is full.
    pub fn toggleSaved(world: *World) !bool {
        const card = try world.card.getUntracked() orelse return true;
        const id = card.place.id();
        var book = try world.book.getUntracked();
        for (book.saved.items(), 0..) |*entry, i| {
            if (entry.place.id() != id) continue;
            if (!entry.starred) {
                // Kept for a guide, Home or Work until now: it gains its star.
                entry.starred = true;
                try world.book.patch(book);
                return true;
            }
            try world.unstar(&book, i);
            if (card.saved_here) {
                var mine = card;
                mine.saved_here = false;
                try world.card.set(mine);
            }
            return true;
        }
        if (book.saved.len == max_saved) return false;
        var entry: Saved = .{ .id = book.take(), .place = card.place };
        // What the card shows now goes with it.
        switch (try world.facts.getUntracked()) {
            .ready => |facts| entry.facts = facts,
            else => {},
        }
        try book.saved.append(entry);
        try world.book.patch(book);
        if (card.place.osm == null) {
            var mine = card;
            mine.saved_here = true;
            try world.card.set(mine);
        }
        return true;
    }

    pub fn unsave(world: *World, id: u64) !void {
        var book = try world.book.getUntracked();
        for (book.saved.slice(), 0..) |entry, i| {
            if (entry.place.id() != id) continue;
            return world.unstar(&book, i);
        }
    }

    /// Takes the star off a kept place. If a guide, Home or Work still points
    /// at it, it stays kept for them; otherwise it goes.
    fn unstar(world: *World, book: *Book, index: usize) !void {
        const entry = &book.saved.items()[index];
        if (try world.app.guides.pointedAt(.{ .kind = .save, .id = entry.id })) {
            entry.starred = false;
        } else _ = try book.saved.orderedRemove(index);
        try world.book.patch(book.*);
    }

    /// The number of the kept place that is this place, if it is kept.
    pub fn keptAs(world: *World, place_id: u64) !?u32 {
        var guard = try world.book.field(.saved).readUntracked();
        defer guard.deinit();
        for (guard.value.slice()) |entry| if (entry.place.id() == place_id) return entry.id;
        return null;
    }

    /// Keeps a place because a guide, Home or Work is about to point at it:
    /// without a star, unless it has one already. Its number, or null when the book is full.
    pub fn keep(world: *World, place: Place) !?u32 {
        if (try world.keptAs(place.id())) |id| return id;
        var book = try world.book.getUntracked();
        if (book.saved.len == max_saved) return null;
        var entry: Saved = .{ .id = book.take(), .place = place, .starred = false };
        if (world.savedFacts(place.id())) |facts| entry.facts = facts;
        if (try world.card.getUntracked()) |card| if (card.place.id() == place.id()) switch (try world.facts.getUntracked()) {
            .ready => |facts| entry.facts = facts,
            else => {},
        };
        try book.saved.append(entry);
        try world.book.patch(book);
        return entry.id;
    }

    /// Nothing points at this kept place any more. Without a star it goes.
    pub fn release(world: *World, id: u32) !void {
        if (try world.app.guides.pointedAt(.{ .kind = .save, .id = id })) return;
        var book = try world.book.getUntracked();
        for (book.saved.slice(), 0..) |entry, i| {
            if (entry.id != id) continue;
            if (entry.starred) return;
            _ = try book.saved.orderedRemove(i);
            return world.book.patch(book);
        }
    }

    /// Puts back a kept place that `release` let go, under the number it had.
    /// If the same place has been kept again since, that one is used. The
    /// number it is kept under now, or null when there is no room.
    pub fn putBack(world: *World, was: Saved) !?u32 {
        if (try world.keptAs(was.place.id())) |id| return id;
        var book = try world.book.getUntracked();
        if (book.saved.len == max_saved) return null;
        for (book.saved.slice()) |entry| if (entry.id == was.id) return null;
        var entry = was;
        entry.starred = false;
        book.next_id = @max(book.next_id, was.id + 1);
        try book.saved.append(entry);
        try world.book.patch(book);
        return entry.id;
    }

    /// A kept place by its number.
    pub fn keptById(world: *World, id: u32) !?Saved {
        var guard = try world.book.field(.saved).read();
        defer guard.deinit();
        for (guard.value.slice()) |entry| if (entry.id == id) return entry;
        return null;
    }

    /// A place of the bundled map as a place of the world: the same
    /// OpenStreetMap object, so one kept as either is found as both.
    pub fn fromBundled(map: *const mapdata.Map, index: mapdata.PlaceIndex) Place {
        const local = map.places[index];
        const at = map.world.latLon(.{ .x = local.at.x, .y = local.at.y });
        var place: Place = .{ .lat = at.lat, .lon = at.lon, .level = 17, .osm = .{ .type = switch (local.key.kind) {
            .node => .node,
            .way => .way,
            .relation => .relation,
        }, .id = local.key.id } };
        place.name.set(local.name);
        place.kind.set(local.kind);
        place.where.set(local.city);
        place.address.set(local.street);
        return place;
    }

    /// The bundled map's own place that a place of the world is, if it is one.
    pub fn bundled(map: *const mapdata.Map, place: *const Place) ?mapdata.PlaceIndex {
        const osm = place.osm orelse return null;
        return map.find(.{ .kind = switch (osm.type) {
            .node => .node,
            .way => .way,
            .relation => .relation,
        }, .id = osm.id });
    }

    /// Puts a search at the top of the recent ones.
    pub fn remember(world: *World, text: Text) !void {
        if (text.len == 0) return;
        var book = try world.book.getUntracked();
        for (book.recents.slice(), 0..) |old, i| {
            if (!std.ascii.eqlIgnoreCase(old.text(), text.text())) continue;
            if (i == 0) return;
            _ = try book.recents.orderedRemove(i);
            break;
        }
        if (book.recents.len == max_recents) _ = try book.recents.orderedRemove(max_recents - 1);
        try book.recents.insert(0, text);
        try world.book.patch(book);
    }

    pub fn forget(world: *World, index: usize) !void {
        var book = try world.book.getUntracked();
        if (index >= book.recents.len) return;
        _ = try book.recents.orderedRemove(index);
        // The highlight does not stay behind on a row that has gone.
        if (try world.cursor.getUntracked() != null) try world.cursor.set(null);
        try world.book.patch(book);
    }

    pub fn forgetAll(world: *World) !void {
        var book = try world.book.getUntracked();
        if (book.recents.len == 0) return;
        book.recents = .{};
        if (try world.cursor.getUntracked() != null) try world.cursor.set(null);
        try world.book.patch(book);
    }

    // ---- the Offline Only switch ----

    /// Offline: whatever was asked is called back here and now, and nothing
    /// new is sent (`searchable`, `fetchDetails`). The client is told on a
    /// worker, because its switch waits for transfers to stop.
    fn offlineChanged(world: *World) anyerror!void {
        if (try world.app.prefs.offline_only.get()) try world.stopAsking();
        try world.tellClient();
    }

    /// Calls back everything asked of the services, here and now.
    fn stopAsking(world: *World) !void {
        world.rest();
        try world.callBack();
        try world.dropDetails();
        try world.dropNamed();
        // What was asked is no longer being asked. Back online, the text
        // waits for Enter or Retry; it is not sent again by itself.
        if (try world.asked.getUntracked() != null) try world.asked.set(null);
    }

    const Told = struct { world: *World, offline: bool };

    fn tellClient(world: *World) !void {
        const client = (world.backend orelse return).client orelse return;
        if (try world.app.cache.switching.getUntracked()) return;
        const offline = try world.app.prefs.offline_only.getUntracked();
        if (offline == world.offline_told) return;
        const Order = struct { client: *ws.Client, offline: bool };
        _ = try world.app.worker.submitScoped(world.app.owner, Order, void, .{ .client = client, .offline = offline }, Told{ .world = world, .offline = offline }, struct {
            fn work(_: g.Control, order: *const Order) anyerror!void {
                order.client.setOffline(order.offline);
            }
        }.work, struct {
            fn land(told: Told, result: anyerror!void) anyerror!void {
                try told.world.app.cache.switching.set(false);
                result catch return;
                told.world.offline_told = told.offline;
                // The switch may have moved again meanwhile.
                try told.world.tellClient();
            }
        }.land);
        try world.app.cache.switching.set(true);
    }

    /// Call once the client exists, before the first frame. `offline` is how the client was opened.
    pub fn attach(world: *World, client: *ws.Client, offline: bool, delay_ms: u32) void {
        world.backend = .{ .client = client, .delay_ms = delay_ms };
        world.offline_told = offline;
    }
};

fn wait(control: g.Control, ms: u32) !void {
    var waited: u32 = 0;
    while (waited < ms) : (waited += 10) {
        try control.check();
        try control.io.sleep(.fromMilliseconds(10), .awake);
    }
    try control.check();
}

/// On a worker: the names on the downloaded maps that hold this text, nearest first among equals.
fn findOnDisk(control: g.Control, store: *wt.store.Store, in: *const SearchInput) anyerror!Found {
    const hits = try store.searchOffline(control.gpa, in.text.text(), .{
        .near = if (in.bias) |at| .{ .lat = at.lat, .lon = at.lon } else null,
        // More than are shown: one name often stands on the map several times over (each
        // entrance of a station, each piece of a street), and those are shown as one row.
        .limit = max_results * 4,
        .cancel = control.flag,
    });
    defer control.gpa.free(hits);
    var found: Found = .{ .serial = in.serial, .local = true };
    for (hits) |*hit| {
        if (found.len == max_results) break;
        var place: Place = .{ .lat = hit.position.lat, .lon = hit.position.lon };
        place.name.set(hit.name());
        if (place.name.len == 0) continue;
        if (sameNearby(found.list(), &place)) continue;
        // What the map itself says it is, and no more: there is no address behind a name on a tile.
        place.kind.set(switch (hit.kind) {
            .place => "Place",
            .poi => "Place of interest",
            .street => "Street, about here",
        });
        place.level = switch (hit.kind) {
            .place => 13,
            .poi => 17,
            .street => 16,
        };
        found.items[found.len] = place;
        found.len += 1;
    }
    return found;
}

/// How close two things of one name on a downloaded map are taken for one thing: nobody can choose between them.
const same_within_m = 250;

fn sameNearby(kept: []const Place, place: *const Place) bool {
    for (kept) |*other| {
        if (!std.ascii.eqlIgnoreCase(other.name.text(), place.name.text())) continue;
        if (metres(other.lat, other.lon, place.lat, place.lon) <= same_within_m) return true;
    }
    return false;
}

/// On a worker.
fn find(control: g.Control, in: *const SearchInput) anyerror!Found {
    try wait(control, in.backend.delay_ms);
    var found = if (in.local) |store| try findOnDisk(control, store, in) else try in.backend.find(control, in);
    const box = in.within orelse return found;
    // Asked for this part of the world only: what lies outside is not an answer.
    var kept: u8 = 0;
    for (found.list()) |place| {
        if (!box.contains(.{ .lat = place.lat, .lon = place.lon })) continue;
        found.items[kept] = place;
        kept += 1;
    }
    found.len = kept;
    // Nearest the middle of the map first.
    if (in.bias) |from| std.mem.sort(Place, found.items[0..kept], from, nearer);
    return found;
}

/// The first `count` comma-separated parts of a "district, city, region, country" line.
pub fn nearestParts(where: []const u8, count: usize) []const u8 {
    var seen: usize = 0;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, where, at, ", ")) |comma| : (at = comma + 2) {
        seen += 1;
        if (seen == count) return where[0..comma];
    }
    return where;
}

/// Where a row says its place is. Two rows of one name in one district would
/// read alike, so each of those says its neighbourhood, or else its street,
/// instead of the wider part.
pub fn rowWhere(found: *const Found, index: usize, buf: []u8) []const u8 {
    const place = &found.items[index];
    const usual = nearestParts(place.where.text(), 2);
    if (place.address.len == 0 and place.quarter.len == 0) return usual;
    const alike = for (found.list(), 0..) |*other, i| {
        if (i == index) continue;
        if (!std.ascii.eqlIgnoreCase(other.name.text(), place.name.text())) continue;
        if (std.mem.eql(u8, nearestParts(other.where.text(), 2), usual)) break true;
    } else false;
    if (!alike) return usual;
    // A street line of numbers alone ("17 6") says nothing to a reader; a named quarter does.
    const street = if (place.quarter.len != 0) place.quarter.text() else nearestParts(place.address.text(), 1);
    const near = nearestParts(place.where.text(), 1);
    if (near.len == 0 or std.mem.eql(u8, street, near)) return street;
    return std.fmt.bufPrint(buf, "{s}, {s}", .{ street, near }) catch street;
}

test "rows of one name in one district say their streets" {
    var found: Found = .{};
    const names = [_][]const u8{ "Tully's Coffee", "Tully's Coffee", "Tully's Coffee", "Kiko" };
    const quarters = [_][]const u8{ "Nihonbashi-Kayabacho 1-chome", "", "", "Ginza 4" };
    const addresses = [_][]const u8{ "17 6, Chuo, Nihonbashi-Kayabacho 1-chome, Tokyo, Japan", "5 Harumi-dori, Chuo, Tokyo, Japan", "", "" };
    for (names, quarters, addresses) |name, quarter, address| {
        var place: Place = .{ .lat = 35, .lon = 139 };
        place.name.set(name);
        place.where.set("Chuo, Tokyo, Japan");
        place.quarter.set(quarter);
        place.address.set(address);
        found.items[found.len] = place;
        found.len += 1;
    }
    var buf: [200]u8 = undefined;
    try t.expectEqualStrings("Nihonbashi-Kayabacho 1-chome, Chuo", rowWhere(&found, 0, &buf));
    try t.expectEqualStrings("5 Harumi-dori, Chuo", rowWhere(&found, 1, &buf));
    // Nothing narrower is known of the third; the fourth has no namesake.
    try t.expectEqualStrings("Chuo, Tokyo", rowWhere(&found, 2, &buf));
    try t.expectEqualStrings("Chuo, Tokyo", rowWhere(&found, 3, &buf));
}

test "a row names the nearest parts of where a place is" {
    try t.expectEqualStrings("Le Marais, Paris", nearestParts("Le Marais, Paris, Île-de-France, France", 2));
    try t.expectEqualStrings("Illinois, United States", nearestParts("Illinois, United States", 2));
    try t.expectEqualStrings("Japan", nearestParts("Japan", 2));
    try t.expectEqualStrings("", nearestParts("", 2));
}

fn nearer(from: ws.LatLon, a: Place, b: Place) bool {
    return metres(from.lat, from.lon, a.lat, a.lon) < metres(from.lat, from.lon, b.lat, b.lon);
}

/// On a worker.
fn lookUp(control: g.Control, in: *const DetailsInput) anyerror!Details {
    try wait(control, in.backend.delay_ms);
    return in.backend.look(control, in);
}

fn findByService(control: g.Control, in: *const SearchInput) anyerror!Found {
    const client = in.backend.client orelse return error.Unavailable;
    var results = try ws.geocode.searchWithOptions(client, in.text.text(), .{ .viewport_bias = in.bias, .bbox = in.within }, control.flag);
    defer results.deinit();
    return rowsOf(results.places, in.serial);
}

/// The rows for what the service found, in its order.
fn rowsOf(places: []const ws.geocode.Place, serial: u32) Found {
    var found: Found = .{ .serial = serial };
    var localities: [max_results]bool = undefined;
    for (places) |from| {
        if (found.len == max_results) break;
        const place = placeOf(from);
        if (place.name.len == 0) continue;
        // A station and its entrances are made one by the service. Here only a
        // town and the district of the same name are: two shops of one name are two shops.
        const locality = std.mem.eql(u8, from.osm_key, "place") or std.mem.eql(u8, from.osm_key, "boundary");
        const twin = for (found.list(), 0..) |other, i| {
            if (!locality or !localities[i]) continue;
            if (!std.ascii.eqlIgnoreCase(other.name.text(), place.name.text())) continue;
            // Or a city and the region of the same name around it.
            if (metres(other.lat, other.lon, place.lat, place.lon) < 1500 or (other.where.eql(&place.where) and metres(other.lat, other.lon, place.lat, place.lon) < 30_000)) break true;
        } else false;
        if (twin) continue;
        localities[found.len] = locality;
        found.items[found.len] = place;
        found.len += 1;
    }
    return found;
}

/// Two spellings of one name: the map's and the record's can differ in case and in what follows.
fn sameName(a: []const u8, b: []const u8) bool {
    if (a.len == 0 or b.len == 0) return false;
    const short = if (a.len <= b.len) a else b;
    const long = if (a.len <= b.len) b else a;
    return std.ascii.startsWithIgnoreCase(long, short);
}

/// On a worker: what stands at a point.
pub fn whereAt(control: g.Control, in: *const WhereInput) anyerror!Where {
    try wait(control, in.backend.delay_ms);
    return in.backend.where(control, in);
}

fn whereByService(control: g.Control, in: *const WhereInput) anyerror!Where {
    const client = in.backend.client orelse return error.Unavailable;
    var results = try ws.geocode.reverse(client, .{ .lat = in.lat, .lon = in.lon }, control.flag);
    defer results.deinit();
    for (results.places) |from| {
        var place = placeOf(from);
        // A street with no name of its own is known by its address.
        if (place.name.len == 0) place.name.set(nearestParts(from.formatted_address, 1));
        if (place.name.len == 0 and place.where.len == 0) continue;
        return .{ .found = true, .place = place };
    }
    return .{ .found = false };
}

fn lookByService(control: g.Control, in: *const DetailsInput) anyerror!Details {
    const client = in.backend.client orelse return error.Unavailable;
    var results = try ws.overpass.lookup(client, in.osm, control.flag);
    defer results.deinit();
    for (results.places) |from| {
        if (!from.osm.eql(in.osm)) continue;
        return .{ .osm = in.osm, .found = true, .facts = factsOf(from) };
    }
    return .{ .osm = in.osm, .found = false, .facts = .{} };
}

pub fn placeOf(from: ws.geocode.Place) Place {
    var p: Place = .{ .lat = from.position.lat, .lon = from.position.lon, .osm = from.osm };
    p.name.set(from.name);
    if (std.mem.eql(u8, from.category, "coordinate")) {
        p.kind.set("Coordinates");
        p.level = 15;
        return p;
    }
    var buf: [48]u8 = undefined;
    p.kind.set(kindText(from.osm_key, from.osm_value, &buf));
    // A street address when there is one. A city's "address" would only repeat where it is.
    if (from.street.len != 0) p.address.set(from.formatted_address);
    if (!std.mem.eql(u8, from.locality, from.name)) p.quarter.set(from.locality);
    p.level = levelOf(from);

    // Where: the parts that say more than the name does, narrowest first.
    var where: [120]u8 = undefined;
    var len: usize = 0;
    var last: []const u8 = from.name;
    for ([_][]const u8{ from.district, from.city, from.state, from.country }) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, last) or std.mem.eql(u8, part, from.name)) continue;
        const sep: []const u8 = if (len == 0) "" else ", ";
        if (len + sep.len + part.len > where.len) break;
        @memcpy(where[len..][0..sep.len], sep);
        len += sep.len;
        @memcpy(where[len..][0..part.len], part);
        len += part.len;
        last = part;
    }
    p.where.set(where[0..len]);
    return p;
}

fn levelOf(from: ws.geocode.Place) f32 {
    if (from.extent) |box| {
        const width = if (box.east >= box.west) box.east - box.west else 360 + box.east - box.west;
        const span = @max(width, (box.north - box.south) * 1.6);
        if (span > 0) return @floatCast(std.math.clamp(std.math.log2(360.0 / span) + 0.6, 3, 17));
    }
    if (std.mem.eql(u8, from.osm_key, "place")) {
        inline for (.{ .{ "country", 4.5 }, .{ "state", 6 }, .{ "city", 10.5 }, .{ "town", 12 }, .{ "village", 13.5 }, .{ "suburb", 13.5 } }) |pair| {
            if (std.mem.eql(u8, from.osm_value, pair[0])) return pair[1];
        }
        return 13;
    }
    return if (std.mem.eql(u8, from.osm_key, "highway")) 16 else 16.5;
}

const kinds = [_]struct { []const u8, []const u8, []const u8 }{
    .{ "place", "country", "Country" },
    .{ "place", "state", "State" },
    .{ "place", "city", "City" },
    .{ "place", "town", "Town" },
    .{ "place", "village", "Village" },
    .{ "place", "suburb", "Neighbourhood" },
    .{ "place", "neighbourhood", "Neighbourhood" },
    .{ "place", "island", "Island" },
    .{ "boundary", "", "Region" },
    .{ "highway", "bus_stop", "Bus stop" },
    .{ "highway", "", "Street" },
    .{ "railway", "station", "Station" },
    .{ "railway", "halt", "Station" },
    .{ "railway", "tram_stop", "Tram stop" },
    .{ "railway", "subway_entrance", "Station entrance" },
    .{ "public_transport", "", "Station" },
    .{ "aeroway", "aerodrome", "Airport" },
    .{ "amenity", "cafe", "Café" },
    .{ "amenity", "fast_food", "Fast food" },
    .{ "amenity", "fuel", "Petrol station" },
    .{ "amenity", "place_of_worship", "Place of worship" },
    .{ "amenity", "pub", "Pub" },
    .{ "tourism", "attraction", "Attraction" },
    .{ "tourism", "viewpoint", "Viewpoint" },
    .{ "natural", "peak", "Mountain" },
    .{ "natural", "water", "Lake" },
    .{ "waterway", "", "River" },
    .{ "leisure", "park", "Park" },
    .{ "shop", "supermarket", "Supermarket" },
    .{ "shop", "bakery", "Bakery" },
    .{ "shop", "convenience", "Convenience shop" },
    .{ "building", "", "Building" },
};

/// A kind of place in plain words, never a raw tag.
pub fn kindText(key: []const u8, value: []const u8, buf: *[48]u8) []const u8 {
    for (kinds) |row| {
        if (std.mem.eql(u8, row[0], key) and (row[1].len == 0 or std.mem.eql(u8, row[1], value))) return row[2];
    }
    // "ice_cream" reads as "Ice cream". A bare "yes" says nothing: the key does.
    const word = if (value.len == 0 or std.mem.eql(u8, value, "yes")) key else value;
    if (word.len == 0) return "Place";
    const n = @min(word.len, buf.len);
    for (word[0..n], 0..) |ch, i| buf[i] = if (ch == '_') ' ' else if (i == 0) std.ascii.toUpper(ch) else ch;
    return buf[0..n];
}

pub fn factsOf(from: ws.overpass.Place) Facts {
    var facts: Facts = .{};
    var buf: [240]u8 = undefined;
    facts.hours.set(hoursText(from.opening_hours, &buf));
    facts.phone.set(from.phone);
    if (from.website.len != 0) {
        const has_scheme = std.mem.startsWith(u8, from.website, "http://") or std.mem.startsWith(u8, from.website, "https://");
        facts.website.set(if (has_scheme) from.website else std.fmt.bufPrint(&buf, "https://{s}", .{from.website}) catch from.website);
    }
    facts.cuisine.set(listText(from.cuisine, &buf));
    facts.wheelchair.set(if (std.mem.eql(u8, from.wheelchair, "yes"))
        "Wheelchair accessible"
    else if (std.mem.eql(u8, from.wheelchair, "limited"))
        "Partly wheelchair accessible"
    else if (std.mem.eql(u8, from.wheelchair, "no"))
        "Not wheelchair accessible"
    else
        "");
    const a = from.address;
    var len: usize = 0;
    for ([_][]const u8{ a.housenumber, a.street, a.city, a.postcode, a.country }, 0..) |part, i| {
        if (part.len == 0) continue;
        // "12 Main Street", then the rest after commas.
        const sep: []const u8 = if (len == 0) "" else if (i == 1 and a.housenumber.len != 0) " " else ", ";
        if (len + sep.len + part.len > buf.len) break;
        @memcpy(buf[len..][0..sep.len], sep);
        len += sep.len;
        @memcpy(buf[len..][0..part.len], part);
        len += part.len;
    }
    facts.address.set(buf[0..len]);
    return facts;
}

/// "coffee_shop;italian" as "Coffee shop, Italian".
fn listText(raw: []const u8, buf: *[240]u8) []const u8 {
    var len: usize = 0;
    var parts = std.mem.tokenizeAny(u8, raw, ";,");
    while (parts.next()) |untrimmed| {
        const part = std.mem.trim(u8, untrimmed, " ");
        if (part.len == 0) continue;
        const sep: []const u8 = if (len == 0) "" else ", ";
        if (len + sep.len + part.len > buf.len) break;
        @memcpy(buf[len..][0..sep.len], sep);
        len += sep.len;
        for (part, 0..) |ch, i| buf[len + i] = if (ch == '_') ' ' else if (i == 0) std.ascii.toUpper(ch) else ch;
        len += part.len;
    }
    return buf[0..len];
}

const day_names = [_]struct { []const u8, []const u8 }{
    .{ "Mo", "Mon" }, .{ "Tu", "Tue" }, .{ "We", "Wed" }, .{ "Th", "Thu" }, .{ "Fr", "Fri" }, .{ "Sa", "Sat" }, .{ "Su", "Sun" }, .{ "PH", "Holidays" },
};

/// OpenStreetMap's opening hours, made a little easier to read. The times
/// are the place's own; nothing here claims it is open or closed right now.
pub fn hoursText(raw: []const u8, buf: *[240]u8) []const u8 {
    const text = std.mem.trim(u8, raw, " ");
    if (text.len == 0) return "";
    if (std.mem.eql(u8, text, "24/7")) return "Open 24 hours";
    var len: usize = 0;
    var i: usize = 0;
    next: while (i < text.len) {
        const at_word = i == 0 or !std.ascii.isAlphabetic(text[i - 1]);
        if (at_word and i + 2 <= text.len and (i + 2 == text.len or !std.ascii.isAlphabetic(text[i + 2]))) {
            for (day_names) |pair| {
                if (!std.mem.eql(u8, text[i..][0..2], pair[0])) continue;
                if (len + pair[1].len > buf.len) return buf[0..len];
                @memcpy(buf[len..][0..pair[1].len], pair[1]);
                len += pair[1].len;
                i += 2;
                continue :next;
            }
        }
        if (at_word and std.mem.startsWith(u8, text[i..], "off") and (i + 3 == text.len or !std.ascii.isAlphabetic(text[i + 3]))) {
            if (len + 6 > buf.len) return buf[0..len];
            @memcpy(buf[len..][0..6], "closed");
            len += 6;
            i += 3;
            continue;
        }
        if (len == buf.len) break;
        buf[len] = text[i];
        len += 1;
        i += 1;
    }
    return buf[0..len];
}

/// Metres between two spots on the globe.
pub fn metres(lat1: f64, lon1: f64, lat2: f64, lon2: f64) f64 {
    const rad = std.math.pi / 180.0;
    const dlat = (lat2 - lat1) * rad;
    const dlon = (lon2 - lon1) * rad;
    const a = std.math.pow(f64, @sin(dlat / 2), 2) + @cos(lat1 * rad) * @cos(lat2 * rad) * std.math.pow(f64, @sin(dlon / 2), 2);
    return 6_371_008.8 * 2 * std.math.atan2(@sqrt(a), @sqrt(1 - a));
}

const t = std.testing;

test "text is cut at a whole character" {
    const cut: Str(4) = .from("ab\u{6771}\u{4EAC}");
    try t.expectEqualStrings("ab", cut.text());
    const whole: Str(5) = .from("ab\u{6771}");
    try t.expectEqualStrings("ab\u{6771}", whole.text());
}

test "a kind of place is plain words, never a raw tag" {
    var buf: [48]u8 = undefined;
    try t.expectEqualStrings("Café", kindText("amenity", "cafe", &buf));
    try t.expectEqualStrings("Street", kindText("highway", "residential", &buf));
    try t.expectEqualStrings("Ice cream", kindText("amenity", "ice_cream", &buf));
    try t.expectEqualStrings("Building", kindText("building", "yes", &buf));
    try t.expectEqualStrings("Place", kindText("", "", &buf));
}

test "opening hours read as days and times, and say nothing about now" {
    var buf: [240]u8 = undefined;
    try t.expectEqualStrings("Mon-Fri 08:00-18:00; Sat 09:00-14:00; Sun closed", hoursText("Mo-Fr 08:00-18:00; Sa 09:00-14:00; Su off", &buf));
    try t.expectEqualStrings("Open 24 hours", hoursText("24/7", &buf));
    try t.expectEqualStrings("", hoursText("", &buf));
    // Words that merely contain a day's letters are left alone.
    try t.expectEqualStrings("Mon sunset-sunrise", hoursText("Mo sunset-sunrise", &buf));
}

test "two shops of one name are two rows; a town and its district of one name are one" {
    const shop: ws.geocode.Place = .{ .position = .{ .lat = 35.68, .lon = 139.76 }, .osm = .{ .type = .node, .id = 1 }, .name = "Tully's Coffee", .osm_key = "amenity", .osm_value = "cafe", .city = "Tokyo" };
    var near = shop;
    near.position.lat += 0.005;
    near.osm.?.id = 2;
    const town: ws.geocode.Place = .{ .position = .{ .lat = 48.85, .lon = 2.35 }, .osm = .{ .type = .relation, .id = 3 }, .name = "Paris", .osm_key = "place", .osm_value = "city", .country = "France" };
    var district = town;
    district.osm_key = "boundary";
    district.osm_value = "administrative";
    district.osm.?.id = 4;
    district.position.lat += 0.01;
    const rows = rowsOf(&.{ shop, near, town, district }, 7);
    try t.expectEqual(3, rows.len);
    try t.expectEqual(1, rows.items[0].osm.?.id);
    try t.expectEqual(2, rows.items[1].osm.?.id);
    try t.expectEqual(3, rows.items[2].osm.?.id);
}

test "a search result becomes a row: name, kind, where, and one id per place" {
    const tokyo = placeOf(.{
        .position = .{ .lat = 35.68, .lon = 139.76 },
        .osm = .{ .type = .relation, .id = 1543125 },
        .name = "Tokyo",
        .osm_key = "place",
        .osm_value = "city",
        .city = "Tokyo",
        .country = "Japan",
    });
    try t.expectEqualStrings("City", tokyo.kind.text());
    try t.expectEqualStrings("Japan", tokyo.where.text());
    const petit = placeOf(.{
        .position = .{ .lat = 48.85, .lon = 2.35 },
        .osm = .{ .type = .node, .id = 1543125 },
        .name = "Le Petit",
        .osm_key = "amenity",
        .osm_value = "cafe",
        .district = "Marais",
        .city = "Paris",
        .state = "Île-de-France",
        .country = "France",
    });
    try t.expectEqualStrings("Marais, Paris, Île-de-France, France", petit.where.text());
    // The same number under another kind of OSM object is another place.
    try t.expect(tokyo.id() != petit.id());
    const spot: Place = .fromCoordinates(48.8566, 2.3522);
    try t.expectEqualStrings("48.85660, 2.35220", spot.name.text());
    try t.expect(spot.id() != (Place.fromCoordinates(48.8566, 2.3523)).id());
    try t.expectEqual(spot.id(), (Place.fromCoordinates(48.8566, 2.3522)).id());
}

test "facts from a place's record: absent ones stay absent" {
    const facts = factsOf(.{
        .osm = .{ .type = .node, .id = 1 },
        .opening_hours = "Mo-Su 07:00-19:00",
        .website = "example.org/cafe",
        .cuisine = "coffee_shop;italian",
        .wheelchair = "limited",
        .address = .{ .housenumber = "12", .street = "Rue de Rivoli", .city = "Paris" },
    });
    try t.expectEqualStrings("Mon-Sun 07:00-19:00", facts.hours.text());
    try t.expectEqualStrings("https://example.org/cafe", facts.website.text());
    try t.expectEqualStrings("Coffee shop, Italian", facts.cuisine.text());
    try t.expectEqualStrings("Partly wheelchair accessible", facts.wheelchair.text());
    try t.expectEqualStrings("12 Rue de Rivoli, Paris", facts.address.text());
    try t.expectEqual(0, facts.phone.len);
    try t.expect(!(factsOf(.{ .osm = .{ .type = .node, .id = 1 }, .wheelchair = "designated" })).any());
}

test "distance over the globe" {
    // Portland to Tokyo is about 7,800 km.
    try t.expectApproxEqAbs(7_800_000, metres(45.52, -122.68, 35.68, 139.76), 60_000);
    // Across the date line on the equator: 0.2 degrees, not 359.8.
    try t.expectApproxEqAbs(22_240, metres(0, 179.9, 0, -179.9), 50);
}

// ---- the race rules, with a stand-in for the services ----

const testing = @import("../testing.zig");
const mapdata = @import("../portland/mapdata.zig");
const route = @import("../trips/route.zig");

/// Answers by script. A text or place whose turn is "held" waits until
/// `release` is set (or it is called back), then gives its scripted answer.
pub const TestFake = Fake;
pub const TestRig = Rig;

const Fake = struct {
    pub var calls: std.atomic.Value(u32) = .init(0);
    pub var canceled: std.atomic.Value(u32) = .init(0);
    pub var release: std.atomic.Value(bool) = .init(false);
    /// Which calls (counted from 0) are held, as bits.
    pub var held: std.atomic.Value(u32) = .init(0);
    /// Which calls fail with a timeout once let go, as bits.
    pub var failing: std.atomic.Value(u32) = .init(0);

    pub fn reset() void {
        calls.store(0, .seq_cst);
        canceled.store(0, .seq_cst);
        release.store(false, .seq_cst);
        held.store(0, .seq_cst);
        failing.store(0, .seq_cst);
    }

    pub fn turn(control: g.Control) !u32 {
        const n = calls.fetchAdd(1, .seq_cst);
        const bit = @as(u32, 1) << @intCast(n);
        if (held.load(.seq_cst) & bit != 0) {
            while (!release.load(.seq_cst)) {
                control.check() catch |err| {
                    _ = canceled.fetchAdd(1, .seq_cst);
                    return err;
                };
                try control.io.sleep(.fromMilliseconds(1), .awake);
            }
        }
        if (failing.load(.seq_cst) & bit != 0) return error.Timeout;
        return n;
    }

    /// One row, named after the text and the call that answered it.
    pub fn answer(control: g.Control, in: *const SearchInput) anyerror!Found {
        const n = try turn(control);
        var found: Found = .{ .serial = in.serial };
        if (std.mem.eql(u8, in.text.text(), "zzzz")) return found;
        var buf: [160]u8 = undefined;
        var place: Place = .{ .lat = 35.68, .lon = 139.76, .osm = .{ .type = .node, .id = 100 + in.text.len } };
        place.name.set(std.fmt.bufPrint(&buf, "{s} #{d}", .{ in.text.text(), n }) catch unreachable);
        found.items[0] = place;
        found.len = 1;
        return found;
    }

    pub fn look(control: g.Control, in: *const DetailsInput) anyerror!Details {
        const n = try turn(control);
        var facts: Facts = .{};
        var buf: [48]u8 = undefined;
        facts.phone.set(std.fmt.bufPrint(&buf, "place {d} call {d}", .{ in.osm.id, n }) catch unreachable);
        return .{ .osm = in.osm, .found = true, .facts = facts };
    }

    /// What stands at a point: named after the point and the call that answered.
    pub fn whereIs(control: g.Control, in: *const WhereInput) anyerror!Where {
        const n = try turn(control);
        var place: Place = .{ .lat = in.lat + 0.001, .lon = in.lon + 0.001, .osm = .{ .type = .way, .id = 700 + n } };
        var buf: [64]u8 = undefined;
        place.name.set(std.fmt.bufPrint(&buf, "Near {d:.2}", .{in.lat}) catch unreachable);
        place.where.set(std.fmt.bufPrint(&buf, "{d:.2} (call {d})", .{ in.lon, n }) catch unreachable);
        return .{ .found = true, .place = place };
    }

    pub const backend: Backend = .{ .find = answer, .look = look, .where = whereIs };
};

const Rig = struct {
    map: mapdata.Map,
    box: route.Box = .{},
    host: testing.Host = undefined,
    app: state.App = undefined,
    /// The main map. A card belongs to the map it was opened from.
    main: state.Pane = undefined,

    /// `rig` must stay at this address.
    pub fn start(rig: *Rig) !void {
        Fake.reset();
        rig.* = .{ .map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded) };
        rig.host.init();
        try rig.app.init(&rig.host.rt, &rig.map, &rig.host.worker, &rig.box, .{});
        rig.app.world.backend = Fake.backend;
        try rig.main.init(&rig.app, 0, state.App.home);
        try rig.main.resize(.{ .w = 1200, .h = 800 });
    }

    pub fn stop(rig: *Rig) !void {
        Fake.release.store(true, .seq_cst);
        rig.main.deinit();
        rig.app.deinit();
        try t.expectEqual(0, rig.host.rt.stats.owners);
        rig.host.deinit();
        rig.box.deinit();
        rig.map.deinit();
    }

    /// Types and sends at once, as Enter does.
    pub fn enter(rig: *Rig, text: []const u8) !void {
        try rig.app.world.typed(text);
        try rig.app.world.ask();
        try rig.host.turn();
    }

    /// Waits until this many calls have reached the stand-in service.
    pub fn reached(rig: *Rig, calls: u32) !void {
        for (0..5000) |_| {
            if (Fake.calls.load(.seq_cst) >= calls) return;
            try rig.host.turn();
            rig.host.ms(1);
        }
        return error.Timeout;
    }

    pub fn firstRow(rig: *Rig) ![]const u8 {
        const rows = try rig.app.world.rows.get();
        try t.expect(rows.len != 0);
        // Copied out by the caller before the next read.
        const Keep = struct {
            var name: Str(160) = .{};
        };
        Keep.name = rows.items[0].name;
        return Keep.name.text();
    }
};

fn cafe(id: u64) Place {
    var place: Place = .{ .lat = 48.85, .lon = 2.35, .osm = .{ .type = .node, .id = id } };
    place.name.set("Le Petit");
    return place;
}

test "the list is for the text in the box, never for text since changed or cleared" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;

    // "par" is slow. "paris" is typed over it and answers first.
    Fake.held.store(0b1, .seq_cst);
    try rig.enter("par");
    try rig.reached(1);
    try t.expectEqual(.waiting, try world.status.get());
    try rig.enter("paris");
    try rig.host.settle();
    try t.expectEqual(.ok, try world.status.get());
    try t.expectEqualStrings("paris #1", try rig.firstRow());
    // The slow one was called back, not left to run out its time.
    try t.expectEqual(1, Fake.canceled.load(.seq_cst));

    // A held search, then the box is cleared: it stays cleared when the answer could come.
    Fake.held.store(0b100, .seq_cst);
    try rig.enter("tokyo");
    try rig.reached(3);
    try world.typed("");
    try t.expectEqual(.idle, try world.status.get());
    // Clearing calls the question back there and then; it is not left to run out.
    try rig.host.settle();
    try t.expectEqual(2, Fake.canceled.load(.seq_cst));
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expectEqual(.idle, try world.status.get());
    try t.expectEqual(0, (try world.rows.get()).len);
    try t.expectEqual(null, try world.asked.get());
    try t.expect(!try world.search.pending());
    try rig.stop();
}

test "the same search twice: a late failure of the first never replaces the second's answer" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;

    // The first "tokyo" hangs and would fail. Retry sends it again and that one answers.
    Fake.held.store(0b1, .seq_cst);
    Fake.failing.store(0b1, .seq_cst);
    try rig.enter("tokyo");
    try rig.reached(1);
    try world.ask();
    try rig.host.settle();
    try t.expectEqual(.ok, try world.status.get());
    try t.expectEqualStrings("tokyo #1", try rig.firstRow());
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expectEqual(.ok, try world.status.get());
    try t.expectEqualStrings("tokyo #1", try rig.firstRow());

    // The other way round: the answer on show stays while a retry is out, then the failure is said.
    Fake.reset();
    Fake.failing.store(0b10, .seq_cst);
    try rig.enter("osaka");
    try rig.host.settle();
    try t.expectEqual(.ok, try world.status.get());
    try world.ask();
    try rig.host.settle();
    try t.expectEqual(.slow, try world.status.get());
    try t.expectEqual(0, (try world.rows.get()).len);
    // The text is still the user's.
    try t.expectEqualStrings("osaka", (try world.text.get()).text());

    // Nothing by that name is an answer, not a failure.
    try rig.enter("zzzz");
    try rig.host.settle();
    try t.expectEqual(.empty, try world.status.get());
    try rig.stop();
}

test "details belong to the card that asked: A, then B, then A again, and a card closed mid-load" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;

    // A's details hang. B opens and gets its own.
    Fake.held.store(0b1, .seq_cst);
    try world.open(cafe(1));
    try rig.reached(1);
    try t.expectEqual(.loading, std.meta.activeTag(try world.facts.get()));
    try world.open(cafe(2));
    try rig.host.settle();
    try t.expectEqualStrings("place 2 call 1", (try world.facts.get()).ready.phone.text());
    try t.expectEqual(1, Fake.canceled.load(.seq_cst));

    // Back to A: the new visit's answer, not the first visit's.
    try world.open(cafe(1));
    try rig.host.settle();
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expectEqualStrings("place 1 call 2", (try world.facts.get()).ready.phone.text());

    // Closed while loading: nothing is left running and the card stays closed.
    Fake.reset();
    Fake.held.store(0b1, .seq_cst);
    try world.open(cafe(3));
    try rig.reached(1);
    try world.close();
    try rig.host.settle();
    try t.expectEqual(1, Fake.canceled.load(.seq_cst));
    try t.expect(!try world.details.pending());
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expectEqual(null, try world.card.get());
    try t.expectEqual(.none, std.meta.activeTag(try world.facts.get()));

    // Details that could not be fetched: said, and Retry asks again.
    Fake.reset();
    Fake.failing.store(0b1, .seq_cst);
    try world.open(cafe(4));
    try rig.host.settle();
    try t.expectEqual(.unavailable, std.meta.activeTag(try world.facts.get()));
    try world.retryDetails();
    try rig.host.settle();
    try t.expectEqualStrings("place 4 call 1", (try world.facts.get()).ready.phone.text());

    // A Portland place opens: the world card closes. And the other way round.
    try rig.app.select(0);
    try t.expectEqual(null, try world.card.get());
    try world.open(cafe(5));
    try t.expectEqual(null, try rig.app.browse.selected.get());
    try rig.host.settle();
    try rig.stop();
}

test "a saved place keeps what was known and opens with it offline, asking nobody" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;

    // Saved before its details came: they are kept with it when they do.
    Fake.held.store(0b1, .seq_cst);
    try world.open(cafe(7));
    try rig.reached(1);
    try t.expect(try world.toggleSaved());
    try t.expect(try world.card_saved.get());
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expectEqualStrings("place 7 call 0", (try world.book.getUntracked()).saved.slice()[0].facts.phone.text());

    // Opened again, online: what was kept is shown and the service is not asked twice.
    try world.close();
    try world.open((try world.book.getUntracked()).saved.slice()[0].place);
    try rig.host.settle();
    try t.expectEqualStrings("place 7 call 0", (try world.facts.get()).ready.phone.text());
    try t.expectEqual(1, Fake.calls.load(.seq_cst));

    try world.close();
    try rig.app.prefs.offline_only.set(true);
    try rig.host.settle();
    try world.open((try world.book.getUntracked()).saved.slice()[0].place);
    try rig.host.settle();
    try t.expectEqualStrings("place 7 call 0", (try world.facts.get()).ready.phone.text());
    try t.expectEqual(1, Fake.calls.load(.seq_cst));
    // A place never seen before, offline: its card opens with what the row said and asks nobody.
    try world.open(cafe(8));
    try rig.host.settle();
    try t.expectEqual(.none, std.meta.activeTag(try world.facts.get()));
    try t.expectEqual(1, Fake.calls.load(.seq_cst));
    try world.open((try world.book.getUntracked()).saved.slice()[0].place);

    // Offline: a world search is not sent, and the list says why. Coordinates need nobody.
    try rig.enter("tokyo");
    try rig.host.settle();
    try t.expectEqual(.offline, try world.status.get());
    try t.expectEqual(1, Fake.calls.load(.seq_cst));
    try world.typed("48\u{00B0}51'N 2\u{00B0}21'E");
    try t.expectEqual(.coordinates, try world.status.get());

    // Taken out again.
    try t.expect(try world.toggleSaved());
    try t.expect(!try world.card_saved.get());
    try t.expectEqual(0, (try world.book.getUntracked()).saved.len);
    try rig.stop();
}

test "going offline calls back what was asked" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;
    Fake.held.store(0b11, .seq_cst);
    try rig.enter("tokyo");
    try world.open(cafe(9));
    try rig.reached(2);
    try rig.app.prefs.offline_only.set(true);
    // By the time the switch is set, before anything else gets a turn.
    try t.expect(world.search_ticket == null and world.details_ticket == null);
    try t.expectEqual(null, try world.asked.getUntracked());
    // Off and on again before anything runs still leaves nothing asked.
    try rig.app.prefs.offline_only.set(false);
    try rig.app.prefs.offline_only.set(true);
    try rig.host.settle();
    try t.expectEqual(2, Fake.canceled.load(.seq_cst));
    try t.expectEqual(.offline, try world.status.get());
    try t.expect(!try world.search.pending() and !try world.details.pending());

    // Back online with the text untouched: nothing is sent by itself and the
    // list does not claim to be searching. Retry sends it.
    Fake.reset();
    try rig.app.prefs.offline_only.set(false);
    try rig.host.settle();
    try t.expectEqual(.unsent, try world.status.get());
    try t.expectEqual(0, Fake.calls.load(.seq_cst));
    try world.ask();
    try rig.host.settle();
    try t.expectEqual(.ok, try world.status.get());

    // Typed offline, then online: the same.
    try rig.app.prefs.offline_only.set(true);
    try world.typed("paris");
    try rig.host.settle();
    try t.expectEqual(.offline, try world.status.get());
    try rig.app.prefs.offline_only.set(false);
    try rig.host.settle();
    try t.expectEqual(.unsent, try world.status.get());
    try t.expectEqual(1, Fake.calls.load(.seq_cst));
    try rig.stop();
}

test "a card closes with the map it was opened from, and its request is called back" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;
    var compare: state.Pane = undefined;
    try compare.init(&rig.app, 1, state.App.home);

    // Opened from the comparison map, details still on their way, and that map closes.
    try rig.app.activate(1);
    Fake.held.store(0b1, .seq_cst);
    try world.open(cafe(1));
    // The worker is at its work before anything here has had a turn: the map
    // closes ahead of the first look at whether the card has lost its map.
    for (0..5000) |_| {
        if (Fake.calls.load(.seq_cst) >= 1) break;
        rig.host.ms(1);
    }
    try rig.reached(1);
    compare.deinit();
    try rig.host.settle();
    try t.expectEqual(null, try world.card.get());
    try t.expectEqual(1, Fake.canceled.load(.seq_cst));
    try t.expect(!try world.details.pending());
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expectEqual(null, try world.card.get());

    // Opened from the main map, then the other map is touched and closed: the card stays.
    Fake.reset();
    try compare.init(&rig.app, 1, state.App.home);
    try rig.app.activate(0);
    try world.open(cafe(2));
    try rig.app.activate(1);
    compare.deinit();
    try rig.host.settle();
    try t.expectEqual(2, (try world.card.get()).?.place.osm.?.id);
    try t.expectEqualStrings("place 2 call 0", (try world.facts.get()).ready.phone.text());

    try rig.stop();
}

test "recent searches: newest first, no repeats, a fixed number, removable" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;
    for ([_][]const u8{ "tokyo", "paris", "Tokyo", "rome" }) |text| try world.remember(.from(text));
    {
        const book = try world.book.getUntracked();
        try t.expectEqual(3, book.recents.len);
        try t.expectEqualStrings("rome", book.recents.slice()[0].text());
        try t.expectEqualStrings("Tokyo", book.recents.slice()[1].text());
        try t.expectEqualStrings("paris", book.recents.slice()[2].text());
    }
    for (0..max_recents + 3) |i| {
        var buf: [16]u8 = undefined;
        try world.remember(.from(std.fmt.bufPrint(&buf, "place {d}", .{i}) catch unreachable));
    }
    try t.expectEqual(max_recents, (try world.book.getUntracked()).recents.len);
    try world.forget(0);
    try t.expectEqual(max_recents - 1, (try world.book.getUntracked()).recents.len);

    // The arrow keys walk the recent ones while the empty box has the keyboard.
    try t.expectEqual(.none, try world.listing.get());
    try world.focused.set(true);
    try t.expectEqual(.recents, try world.listing.get());
    try world.step(1);
    try world.step(1);
    try t.expectEqual(1, try world.cursor.get());
    try world.step(-1);
    try world.step(-1);
    try t.expectEqual(null, try world.cursor.get());
    try world.forgetAll();
    try t.expectEqual(.none, try world.listing.get());
    try rig.stop();
}

test "moving the map leaves the rows alone and offers to search there" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;
    const pane = &rig.main;

    try rig.enter("kiko");
    try rig.host.settle();
    try t.expectEqualStrings("kiko #0", try rig.firstRow());
    try world.step(1);
    try t.expect(!try world.moved.get());

    // A long way east: same rows, same keyboard row, and the offer.
    var cam = try pane.camera.getUntracked();
    cam.x += 900 / cam.zoom;
    try pane.moveTo(cam);
    try rig.host.settle();
    try t.expect(try world.moved.get());
    try t.expectEqualStrings("kiko #0", try rig.firstRow());
    try t.expectEqual(0, try world.cursor.get());
    try t.expectEqual(1, Fake.calls.load(.seq_cst));

    // Taken up: asked again from the new view, and the offer goes.
    try world.ask();
    try rig.host.settle();
    try t.expectEqualStrings("kiko #1", try rig.firstRow());
    try t.expect(!try world.moved.get());

    try rig.stop();
}

test "an outcome belongs to the question that got it: an earlier failure is not the next question's" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;

    // "rome" times out. "paris" is asked, held, and called back by going offline.
    Fake.failing.store(0b1, .seq_cst);
    Fake.held.store(0b10, .seq_cst);
    try rig.enter("rome");
    try rig.host.settle();
    try t.expectEqual(.slow, try world.status.get());
    try rig.enter("paris");
    try rig.reached(2);
    // Called back with the question still standing (as a closing worker would):
    // Rome's timeout is still the last thing kept, and it is not Paris's.
    try world.search_ticket.?.abort();
    try rig.host.settle();
    try t.expectEqual(.unsent, try world.status.get());
    try rig.app.prefs.offline_only.set(true);
    try rig.host.settle();
    try rig.app.prefs.offline_only.set(false);
    try rig.host.settle();
    // Paris never timed out; only Rome did.
    try t.expectEqual(.unsent, try world.status.get());

    // The same for a card: details seen on one visit are not shown as this visit's
    // when this visit never got to ask.
    Fake.reset();
    try world.open(cafe(1));
    try rig.host.settle();
    try t.expectEqual(.ready, std.meta.activeTag(try world.facts.get()));
    try world.close();
    // The same place again; this visit's question is called back while standing.
    Fake.held.store(0b10, .seq_cst);
    try world.open(cafe(1));
    try rig.reached(2);
    try world.details_ticket.?.abort();
    try rig.host.settle();
    try t.expectEqual(.unavailable, std.meta.activeTag(try world.facts.get()));
    Fake.reset();
    try world.close();
    try rig.app.prefs.offline_only.set(true);
    try rig.host.settle();
    try world.open(cafe(1));
    try rig.app.prefs.offline_only.set(false);
    try rig.host.settle();
    try t.expectEqual(.unavailable, std.meta.activeTag(try world.facts.get()));
    try t.expectEqual(0, Fake.calls.load(.seq_cst));
    try world.retryDetails();
    try rig.host.settle();
    try t.expectEqualStrings("place 1 call 0", (try world.facts.get()).ready.phone.text());
    try rig.stop();
}

test "marks on the map are one per place, told apart by which place it is" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;

    // The result "kiko" is node 104 in Tokyo. Save a different place on the same spot.
    var other: Place = .{ .lat = 35.68, .lon = 139.76, .osm = .{ .type = .way, .id = 104 } };
    other.name.set("Upstairs");
    try world.open(other);
    try t.expect(try world.toggleSaved());
    try world.close();
    try rig.enter("kiko");
    try rig.host.settle();
    try t.expectEqual(2, (try world.pins.get()).len);

    // Now save the result itself, at a spot a little off: still one mark for it.
    var same = (try world.rows.get()).items[0];
    same.lat += 0.0001;
    try world.open(same);
    try t.expect(try world.toggleSaved());
    try world.close();
    try rig.host.settle();
    {
        const marks = try world.pins.get();
        try t.expectEqual(2, marks.len);
        for (marks.list()) |pin| try t.expectEqual(.saved, pin.kind);
    }

    // The place has since been put somewhere a little else, as a later answer for it would.
    {
        var book = try world.book.getUntracked();
        for (book.saved.items()) |*entry| {
            if (entry.place.id() == same.id()) entry.place.lat += 0.0002;
        }
        try world.book.patch(book);
        try rig.host.settle();
    }
    same.lat += 0.0002;
    // Its star stands where its row says the place is now, and opens that spot: one place, one position.
    const row = (try world.rows.get()).items[0];
    const now = rig.app.map.world.fromLatLon(.{ .lat = row.lat, .lon = row.lon });
    const pins = try world.pins.get();
    const star = for (pins.list()) |pin| {
        // The second saved place; the first stands on the very same spot.
        if (pin.index == 1 and @abs(pin.x - now.x) < 1e-12 and @abs(pin.y - now.y) < 1e-12) break pin;
    } else return error.TestUnexpectedResult;
    // The menu on the star speaks of the same spot as a click on it.
    try t.expectEqual(row.lat, world.pinPlace(star).?.lat);
    try world.openPin(star);
    try t.expectEqual(row.lat, (try world.card.get()).?.place.lat);
    try t.expectEqual(row.id(), (try world.card.get()).?.place.id());
    try world.close();
    // With the results gone, it is back where it was saved.
    try rig.enter("");
    try rig.host.settle();
    const kept = try world.pins.get();
    const was = rig.app.map.world.fromLatLon(.{ .lat = same.lat, .lon = same.lon });
    const back = for (kept.list()) |pin| {
        if (pin.index == 1 and @abs(pin.x - was.x) < 1e-12 and @abs(pin.y - was.y) < 1e-12) break true;
    } else false;
    try t.expect(back);
    try rig.stop();
}

test "removing the highlighted recent search takes the highlight with it" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;
    try world.remember(.from("tokyo"));
    try world.remember(.from("paris"));
    try world.focused.set(true);
    try world.step(1);
    try world.step(1);
    try t.expectEqual(1, try world.cursor.get());
    try world.forget(1);
    try t.expectEqual(null, try world.cursor.get());
    try world.step(1);
    try world.forgetAll();
    try t.expectEqual(null, try world.cursor.get());
    try rig.stop();
}

test "Search This Area answers with places in the area and nothing else" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;
    // The stand-in's one answer is in Tokyo; the map shows Portland.
    try rig.enter("kiko");
    try rig.host.settle();
    try t.expectEqual(.ok, try world.status.get());
    try world.askHere();
    try rig.host.settle();
    try t.expectEqual(.empty, try world.status.get());
    try t.expect((try world.asked.get()).?.here);
    try t.expectEqual(2, Fake.calls.load(.seq_cst));

    // With Tokyo on show it is in the area.
    const at = rig.map.world.fromLatLon(.{ .lat = 35.68, .lon = 139.76 });
    try rig.main.moveTo(.{ .x = at.x, .y = at.y, .zoom = rig.map.world.zoomOf(12) });
    try world.askHere();
    try rig.host.settle();
    try t.expectEqual(.ok, try world.status.get());
    try rig.stop();
}

test "a kind of place is looked for around the view; Retry asks for the same area again" {
    var rig: Rig = undefined;
    try rig.start();
    const world = &rig.app.world;
    // The stand-in's one answer is in Tokyo; the map shows Portland.
    try rig.enter("bakery");
    try rig.host.settle();
    try t.expectEqual(.empty, try world.status.get());
    {
        const asked = (try world.asked.get()).?;
        try t.expect(!asked.here);
        // A few streets on show: the neighbourhood is asked for, not just those streets.
        const box = asked.within.?;
        try t.expect(box.north - box.south >= 0.079);
        try t.expect(box.contains(asked.at));
    }
    // A name is looked for everywhere.
    try rig.enter("bakery lane");
    try rig.host.settle();
    try t.expectEqual(.ok, try world.status.get());
    try t.expectEqual(null, (try world.asked.get()).?.within);

    // Over Tokyo the same word finds it. The request fails; the map moves off; Retry
    // asks for Tokyo again, where a fresh question would ask for Portland.
    const home = try rig.main.camera.getUntracked();
    const at = rig.map.world.fromLatLon(.{ .lat = 35.68, .lon = 139.76 });
    try rig.main.moveTo(.{ .x = at.x, .y = at.y, .zoom = rig.map.world.zoomOf(12) });
    Fake.reset();
    Fake.failing.store(0b1, .seq_cst);
    try rig.enter("bakery");
    try rig.host.settle();
    try t.expectEqual(.slow, try world.status.get());
    try rig.main.moveTo(home);
    try world.askAgain();
    try rig.host.settle();
    try t.expectEqual(.ok, try world.status.get());
    try world.ask();
    try rig.host.settle();
    try t.expectEqual(.empty, try world.status.get());
    try rig.stop();
}
