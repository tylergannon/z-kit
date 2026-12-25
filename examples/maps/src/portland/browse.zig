//! Owns what is looked for, listed and picked among Portland's own places.
//!
//! The query, chips and tab are inputs; everything else here follows from them,
//! from the maps on screen and from the search worker's answers. No GTK in here.
const std = @import("std");
const g = @import("reactive_graph");
const hours = @import("hours.zig");
const mapdata = @import("mapdata.zig");
const search = @import("search.zig");
const state = @import("../state.zig");
const App = state.App;
const Category = mapdata.Category;
const CategorySet = mapdata.CategorySet;
const PlaceIndex = mapdata.PlaceIndex;
const PlaceSet = mapdata.PlaceSet;

pub const Query = search.Query;

/// Which list the sidebar shows.
pub const ListMode = enum { in_view, saved, guides };

/// What was just copied from a place's card.
pub const Notice = enum { none, address, coordinates };

/// Streets the search found, small enough to copy into the views.
pub const Streets = struct {
    items: [search.max_streets]search.Street = @splat(.{ .line = 0, .at = .{ .x = 0, .y = 0 } }),
    len: u8 = 0,

    pub fn slice(s: *const Streets) []const search.Street {
        return s.items[0..s.len];
    }
};

pub const Browse = struct {
    app: *App,
    search_delay: search.Delay,

    /// Finds places and streets on a worker thread. `query` is the input; a watch
    /// dispatches it, and `matching`, `streets` and `searching` read what came back.
    search: search.Action,
    /// The dispatch for the text now in the box, kept so clearing the box can abort it.
    search_ticket: ?search.Action.Ticket = null,

    query: g.RwSignal(Query),
    /// Category chips that are switched on. None on means every category.
    categories: g.RwSignal(CategorySet),
    /// The time in Portland, refreshed by a timer; open/closed lines derive from it.
    /// Null when the time there cannot be worked out, and then nothing claims "open".
    now: g.RwSignal(?hours.Moment),
    /// Short confirmation after a copy action, cleared by a timer.
    notice: g.RwSignal(Notice),
    selected: g.RwSignal(?PlaceIndex),
    /// The sidebar row under the pointer, if any.
    row_hover: g.RwSignal(?PlaceIndex),
    saved: g.RwSignal(PlaceSet),
    list_mode: g.RwSignal(ListMode),
    /// The street just chosen from the search list (an index into `Map.lines`),
    /// drawn highlighted until the view that set it clears it.
    marked_street: g.RwSignal(?u32),

    /// A search or a category chip is narrowing the map.
    focused: g.Memo(bool),
    /// The place to highlight everywhere: the hovered row, else the pin under the pointer.
    hovered: g.Memo(?PlaceIndex),
    /// Where "nearest first" is measured from.
    anchor: g.Memo(?PlaceIndex),
    /// Places matching the search text and the category chips. While a search
    /// is still running this holds the previous answer.
    matching: g.Memo(PlaceSet),
    /// Streets whose name matches the search text.
    streets: g.Memo(Streets),
    /// The answer on show is not yet the answer to what is typed.
    searching: g.Memo(bool),
    /// The newest search could not be started. Written only by `runSearch`.
    search_refused: g.RwSignal(bool),
    /// The typed text has no answer and none is on its way.
    search_failed: g.Memo(bool),
    /// Matching places inside the active pane's viewport.
    in_view: g.Memo(PlaceSet),
    /// What the sidebar lists: places in view while browsing (the best-known
    /// `list_cap` when there are more), every match while searching.
    listed: g.Memo(PlaceSet),

    /// Rows the sidebar shows at most while browsing; `in_view` has the full count.
    pub const list_cap = 80;

    /// `b` must stay at this address: memos keep a pointer to it. The app may
    /// still be filling in: nothing of it is read until a memo is first asked.
    pub fn init(b: *Browse, app: *App, owner: g.Owner, worker: *g.Worker, search_delay: search.Delay) !void {
        b.* = .{
            .app = app,
            .search_delay = search_delay,
            .search = try .new(owner, worker, search.find),
            .query = try .new(owner, .{}),
            .categories = try .new(owner, .empty),
            .now = try .new(owner, null),
            .notice = try .new(owner, .none),
            .selected = try .new(owner, null),
            .row_hover = try .new(owner, null),
            .saved = try .new(owner, .empty),
            .list_mode = try .new(owner, .in_view),
            .marked_street = try .new(owner, null),
            .search_refused = try .new(owner, false),
            .focused = undefined,
            .hovered = undefined,
            .matching = undefined,
            .streets = undefined,
            .searching = undefined,
            .search_failed = undefined,
            .in_view = undefined,
            .listed = undefined,
            .anchor = undefined,
        };
        b.focused = try .new(owner, b, computeFocused);
        b.hovered = try .new(owner, b, computeHovered);
        b.matching = try .new(owner, b, computeMatching);
        b.streets = try .new(owner, b, computeStreets);
        b.searching = try .new(owner, b, computeSearching);
        b.search_failed = try .new(owner, b, computeSearchFailed);
        _ = try g.watch(owner, b, queryOf, runSearch, true);
        b.in_view = try .new(owner, b, computeInView);
        b.listed = try .new(owner, b, computeListed);
        b.anchor = try .new(owner, b, computeAnchor);
    }

    /// While a trip is being planned the list is ranked from its last visit, so
    /// opening one candidate after another does not reshuffle it. Otherwise from the open place.
    fn computeAnchor(b: *Browse) anyerror!?PlaceIndex {
        if (try b.app.trips.show.get()) {
            const seq = try b.app.trips.sequence.get();
            var i: usize = seq.len;
            while (i != 0) {
                i -= 1;
                if (seq.place[i]) |place| return place;
            }
        }
        return b.selected.get();
    }

    fn computeHovered(b: *Browse) anyerror!?PlaceIndex {
        if (try b.row_hover.get()) |place| return place;
        for (b.app.panes) |slot| {
            const pane = try slot.get() orelse continue;
            if (try pane.pin_hover.get()) |place| return place;
        }
        return null;
    }

    fn computeFocused(b: *Browse) anyerror!bool {
        return (try b.query.get()).len != 0 or (try b.categories.get()).count() != 0;
    }

    fn queryOf(b: *Browse) anyerror!Query {
        return b.query.get();
    }

    /// Sends each new search text to a worker. Older searches may still be running;
    /// the Action lets only the newest one publish. Clearing the box aborts.
    fn runSearch(b: *Browse, query: Query, _: ?Query) anyerror!void {
        if (query.len == 0) {
            const ticket = b.search_ticket orelse return;
            b.search_ticket = null;
            return ticket.abort();
        }
        // A search that cannot start (out of memory, say) is a state to show, not a crash.
        const ticket = b.search.dispatch(.{ .map = b.app.map, .query = query, .delay_ms = b.search_delay.of(query) }) catch |err| switch (err) {
            error.Disposed => return err,
            else => {
                if (!try b.search_refused.getUntracked()) try b.search_refused.set(true);
                return;
            },
        };
        b.search_ticket = ticket;
        if (try b.search_refused.getUntracked()) try b.search_refused.set(false);
    }

    /// The answer to show for the typed text: the current one, or while a new one is
    /// on its way the previous one if it was for an earlier stage of the same typing
    /// (one text begins with the other). An answer to something else is not shown.
    fn shown(b: *Browse) !?search.Results {
        const query = try b.query.get();
        if (query.len == 0 or try b.answer() == .failed) return null;
        const results = try b.found() orelse return null;
        const old = results.query.text();
        const new = query.text();
        if (!std.mem.startsWith(u8, new, old) and !std.mem.startsWith(u8, old, new)) return null;
        return results;
    }

    const Answer = enum { none, current, waiting, failed };

    /// Where the typed text stands: answered, on its way, or given up on. Older
    /// searches still running do not count as "on its way" when the newest one
    /// was refused.
    fn answer(b: *Browse) !Answer {
        const query = try b.query.get();
        if (query.len == 0) return .none;
        if (try b.found()) |results| {
            if (std.mem.eql(u8, results.query.text(), query.text())) return .current;
        }
        if (try b.search_refused.get()) return .failed;
        return if (try b.search.pending()) .waiting else .failed;
    }

    /// The newest published answer, copied out so no guard outlives this call.
    fn found(b: *Browse) !?search.Results {
        var guard = try (try b.search.value()).read();
        defer guard.deinit();
        const outcome = guard.value.* orelse return null;
        return switch (outcome) {
            .ok => |results| results,
            .err => null,
        };
    }

    fn computeMatching(b: *Browse) anyerror!PlaceSet {
        const query = try b.query.get();
        // Typed words look in every category; the chips only narrow browsing.
        if (query.len != 0) {
            // The old answer stays while the new one is on its way, but not once that failed.
            return if (try b.shown()) |results| results.places else .empty;
        }
        const categories = try b.categories.get();
        const any_category = categories.count() == 0;
        var set: PlaceSet = .empty;
        for (b.app.map.places, 0..) |place, i| {
            if (any_category or categories.contains(place.category)) set.set(i);
        }
        return set;
    }

    fn computeStreets(b: *Browse) anyerror!Streets {
        var streets: Streets = .{};
        const results = try b.shown() orelse return streets;
        for (results.streetList(), 0..) |street, i| streets.items[i] = street;
        streets.len = results.street_count;
        return streets;
    }

    fn computeSearching(b: *Browse) anyerror!bool {
        return try b.answer() == .waiting;
    }

    fn computeSearchFailed(b: *Browse) anyerror!bool {
        return try b.answer() == .failed;
    }

    fn computeInView(b: *Browse) anyerror!PlaceSet {
        var set: PlaceSet = .empty;
        const active = try b.app.active_pane.get();
        const pane = try b.app.panes[active].get() orelse try b.app.panes[0].get() orelse return set;
        // Zoomed out past where pins show, nothing is "on the map" to list.
        if (!state.Pane.pinsVisible(b.app.map.world, try pane.camera.get())) return set;
        const rect = try pane.viewport.get();
        const matching = try b.matching.get();
        for (b.app.map.places, 0..) |place, i| {
            if (matching.isSet(i) and rect.contains(place.at)) set.set(i);
        }
        return set;
    }

    fn computeListed(b: *Browse) anyerror!PlaceSet {
        if (try b.list_mode.get() == .saved) {
            // Everything you saved, whatever the category chips say; only the search narrows it.
            var set = try b.saved.get();
            const query = try b.query.get();
            if (query.len == 0) return set;
            var saved = set.iterator(.{});
            while (saved.next()) |i| {
                if (i >= b.app.map.places.len or !search.matches(b.app.map.places[i], query.text())) set.unset(i);
            }
            return set;
        }
        // A search lists every match, wherever it is.
        if ((try b.query.get()).len != 0) return try b.matching.get();
        const in_view = try b.in_view.get();
        if (in_view.count() <= list_cap) return in_view;
        // Too many to scan in a list: keep the best-known, a whole rank at a time.
        var set: PlaceSet = .empty;
        var left: usize = list_cap;
        for (0..4) |rank| {
            for (b.app.map.places, 0..) |place, i| {
                if (left == 0) return set;
                if (place.rank == rank and in_view.isSet(i)) {
                    set.set(i);
                    left -= 1;
                }
            }
        }
        return set;
    }

    pub fn hoverRow(b: *Browse, place: ?PlaceIndex) !void {
        if (try b.row_hover.getUntracked() != place) try b.row_hover.set(place);
    }

    pub fn toggleSaved(b: *Browse, place: PlaceIndex) !void {
        var guard = try b.saved.write();
        defer guard.deinit();
        guard.value.toggle(place);
        try guard.commit();
    }

    pub fn toggleCategory(b: *Browse, category: Category) !void {
        var guard = try b.categories.write();
        defer guard.deinit();
        guard.value.toggle(category);
        try guard.commit();
    }

    pub fn setCategory(b: *Browse, category: Category, on: bool) !void {
        if ((try b.categories.getUntracked()).contains(category) != on) try b.toggleCategory(category);
    }
};

const testing = @import("../testing.zig");
const route = @import("../trips/route.zig");
const Map = mapdata.Map;
const Pane = state.Pane;

test "the sidebar follows the active pane and survives that pane closing" {
    const gpa = std.testing.allocator;
    var map = try Map.load(gpa, Map.embedded);
    defer map.deinit();
    var box: route.Box = .{};
    defer box.deinit();
    var host: testing.Host = undefined;
    host.init();
    defer host.deinit();
    const rt = &host.rt;
    var app: App = undefined;
    try app.init(rt, &map, &host.worker, &box, .{});
    defer app.deinit();

    var main: Pane = undefined;
    try main.init(&app, 0, App.home);
    try main.size.set(.{ .w = 900, .h = 700 });
    const near = (try app.browse.in_view.get()).count();
    try std.testing.expect(near > 0 and near < map.places.len);

    var other: Pane = undefined;
    try other.init(&app, 1, .{ .x = 0, .y = 0, .zoom = 0.2 });
    try other.size.set(.{ .w = 900, .h = 700 });
    try app.activate(1);
    try std.testing.expectEqual(map.places.len, (try app.browse.in_view.get()).count());

    other.deinit();
    try rt.executor.runUntilIdle();
    try std.testing.expectEqual(near, (try app.browse.in_view.get()).count());

    try app.browse.query.set(.from("  STUMPTOWN "));
    try std.testing.expectEqual(0, (try app.browse.matching.get()).count());
    try host.settle();
    try std.testing.expect(!try app.browse.searching.get());
    const hits = try app.browse.matching.get();
    try std.testing.expect(hits.count() >= 1 and hits.count() < 10);

    // Category chips narrow the same derived list, and a long list is capped.
    try app.browse.query.set(.{});
    try app.browse.toggleCategory(.food);
    for (map.places, 0..) |place, i| try std.testing.expectEqual(place.category == .food, (try app.browse.matching.get()).isSet(i));
    try std.testing.expect(try app.browse.focused.get());
    try app.browse.toggleCategory(.food);
    try main.moveTo(.{ .x = 0, .y = 0, .zoom = 0.3 });
    try std.testing.expect((try app.browse.in_view.get()).count() > Browse.list_cap);
    try std.testing.expectEqual(Browse.list_cap, (try app.browse.listed.get()).count());

    // A pin stays hovered while the pointer is on it, and stops when the map slides away.
    try main.moveTo(.{ .x = App.home.x, .y = App.home.y, .zoom = 2.5 });
    const cam = try main.camera.get();
    const size = try main.size.get();
    const first = map.places[(try app.browse.in_view.get()).findFirstSet().?];
    const pointer = cam.toScreen(size, first.at);
    try main.pointer.set(pointer);
    const under = (try app.browse.hovered.get()).?;
    const at = cam.toScreen(size, map.places[under].at);
    try std.testing.expect(std.math.hypot(at.x - pointer.x, at.y - pointer.y) < 16);
    try main.moveTo(.{ .x = cam.x + 300, .y = cam.y, .zoom = cam.zoom });
    try std.testing.expect(try app.browse.hovered.get() != under);
    try app.browse.hoverRow(3);
    try std.testing.expectEqual(3, try app.browse.hovered.get());
    main.deinit();
}

test "overlapping searches: the newest text wins, and aborting it does not revive an older one" {
    const gpa = std.testing.allocator;
    var map = try Map.load(gpa, Map.embedded);
    defer map.deinit();
    var box: route.Box = .{};
    defer box.deinit();
    var host: testing.Host = undefined;
    host.init();
    defer host.deinit();

    // The older search finishes last. The newer one still stands.
    {
        var app: App = undefined;
        try app.init(&host.rt, &map, &host.worker, &box, .{ .search_delay = .{ .ms = 40, .only = .from("po") } });
        defer app.deinit();
        try app.browse.query.set(.from("po"));
        try host.turn();
        try app.browse.query.set(.from("powell"));
        try host.turn();
        try std.testing.expect(try app.browse.searching.get());
        try host.settle();
        try std.testing.expect(!try app.browse.searching.get());
        try std.testing.expectEqualStrings("powell", (try app.browse.found()).?.query.text());
        const hits = try app.browse.matching.get();
        try std.testing.expect(hits.count() >= 1 and hits.count() < 10);
        try std.testing.expect(!try app.browse.search.pending());
    }

    // Two slow searches, then the box is cleared: the newer is aborted and the
    // older one, still running, never publishes.
    {
        var app: App = undefined;
        try app.init(&host.rt, &map, &host.worker, &box, .{ .search_delay = .{ .ms = 30 } });
        defer app.deinit();
        try app.browse.query.set(.from("po"));
        try host.turn();
        try app.browse.query.set(.from("powell"));
        try host.turn();
        try app.browse.query.set(.{});
        try host.settle();
        try std.testing.expectEqual(null, try app.browse.found());
        try std.testing.expect(!try app.browse.search.pending());
        try std.testing.expectEqual(map.places.len, (try app.browse.matching.get()).count());
    }
    try std.testing.expectEqual(0, host.rt.stats.owners);
}

test "a search that cannot start says so instead of searching for ever" {
    const gpa = std.testing.allocator;
    var map = try Map.load(gpa, Map.embedded);
    defer map.deinit();
    var box: route.Box = .{};
    defer box.deinit();
    var host: testing.Host = undefined;
    host.init();
    defer host.deinit();
    var app: App = undefined;
    try app.init(&host.rt, &map, &host.worker, &box, .{});
    defer app.deinit();
    try host.settle();

    host.flaky.left.store(0, .monotonic);
    try app.browse.query.set(.from("powell"));
    try host.turn();
    host.flaky.left.store(std.math.maxInt(i64), .monotonic);
    try host.settle();
    try std.testing.expect(!try app.browse.searching.get());
    try std.testing.expect(try app.browse.search_failed.get());
    try std.testing.expectEqual(0, (try app.browse.matching.get()).count());
    // Changing the text searches again.
    try app.browse.query.set(.from("powel"));
    try host.settle();
    try std.testing.expect(!try app.browse.searching.get());
    try std.testing.expect(!try app.browse.search_failed.get());
    try std.testing.expect((try app.browse.matching.get()).count() > 0);
}

test "an answer to an unrelated earlier search is not shown while the new one is on its way" {
    const gpa = std.testing.allocator;
    var map = try Map.load(gpa, Map.embedded);
    defer map.deinit();
    var box: route.Box = .{};
    defer box.deinit();
    var host: testing.Host = undefined;
    host.init();
    defer host.deinit();
    var app: App = undefined;
    try app.init(&host.rt, &map, &host.worker, &box, .{ .search_delay = .{ .ms = 40, .only = .from("po") } });
    defer app.deinit();

    try app.browse.query.set(.from("burnside"));
    try host.settle();
    try std.testing.expect((try app.browse.streets.get()).len != 0);
    try app.browse.query.set(.from(""));
    try host.settle();
    try app.browse.query.set(.from("po"));
    try host.turn();
    try std.testing.expect(try app.browse.searching.get());
    try std.testing.expectEqual(0, (try app.browse.streets.get()).len);
    try std.testing.expectEqual(0, (try app.browse.matching.get()).count());
    try host.settle();
    try std.testing.expect((try app.browse.matching.get()).count() != 0);
    // Typing on keeps the earlier stage's answer in place until the new one lands.
    try app.browse.query.set(.from("pow"));
    try host.settle();
    const pow = (try app.browse.matching.get()).count();
    try app.browse.query.set(.from("po"));
    try host.turn();
    try std.testing.expect(try app.browse.searching.get());
    try std.testing.expectEqual(pow, (try app.browse.matching.get()).count());
    try host.settle();
}
