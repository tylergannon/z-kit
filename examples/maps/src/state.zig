//! Everything the Maps window knows, as reactive values. No GTK in here.
//!
//! Event handlers call the small `App`/`Pane` methods, which only write signals.
//! Every view reads these through its own effects; no view reaches into another.
const std = @import("std");
const g = @import("reactive_graph");
const geo = @import("geo.zig");
const mapdata = @import("mapdata.zig");
const trip = @import("trip.zig");
const pins = @import("pins.zig");
const Map = mapdata.Map;
const hours = @import("hours.zig");
const PlaceSet = mapdata.PlaceSet;
const PlaceIndex = mapdata.PlaceIndex;
const Category = mapdata.Category;
const CategorySet = mapdata.CategorySet;
const Camera = geo.Camera;

pub const Query = struct {
    bytes: [64]u8 = @splat(0),
    len: u8 = 0,

    pub fn from(raw: []const u8) Query {
        var q: Query = .{};
        const trimmed = std.mem.trim(u8, raw, " \t");
        q.len = @intCast(@min(trimmed.len, q.bytes.len));
        _ = std.ascii.lowerString(q.bytes[0..q.len], trimmed[0..q.len]);
        return q;
    }

    pub fn text(q: *const Query) []const u8 {
        return q.bytes[0..q.len];
    }
};

pub const ListMode = enum { in_view, saved };

pub const pane_count = 2;

/// One map view's own reactive state. Lives in that view's owner and dies with it.
pub const Pane = struct {
    app: *App,
    index: u8,
    owner: g.Owner,
    camera: g.RwSignal(Camera),
    size: g.RwSignal(geo.Size),
    /// Where the pointer is inside this view, in view pixels; null when it is elsewhere.
    /// The world position and the pin under it are derived, so they stay right when
    /// the map moves under a still pointer.
    pointer: g.RwSignal(?geo.Point),
    dragging: g.RwSignal(bool),
    viewport: g.Memo(geo.Rect),
    /// The place pin under the pointer, if any.
    pin_hover: g.Memo(?PlaceIndex),

    pub fn init(pane: *Pane, app: *App, index: u8, camera: Camera) !void {
        const owner = try app.owner.child();
        errdefer owner.deinit();
        pane.* = .{
            .app = app,
            .index = index,
            .owner = owner,
            .camera = try .new(owner, camera),
            .size = try .new(owner, .{}),
            .pointer = try .new(owner, null),
            .dragging = try .new(owner, false),
            .viewport = undefined,
            .pin_hover = undefined,
        };
        pane.viewport = try .new(owner, pane, computeViewport);
        pane.pin_hover = try .new(owner, pane, computePinHover);
        // A set can publish and still return an error left by some earlier effect.
        // The caller then frees this pane, so the slot must not keep its address.
        app.panes[index].set(pane) catch |err| {
            pane.unpublish();
            return err;
        };
    }

    /// Takes this pane's address out of the app. What matters is the fact, not
    /// what `set` returned: the slot must be empty before the pane is freed.
    fn unpublish(pane: *Pane) void {
        const slot = pane.app.panes[pane.index];
        slot.set(null) catch |err| std.log.warn("unpublishing map pane {d}: {t}", .{ pane.index, err });
        const left = slot.getUntracked() catch |err| std.debug.panic("map pane {d} slot unreadable: {t}", .{ pane.index, err });
        if (left != null) std.debug.panic("map pane {d} is still published", .{pane.index});
    }

    /// Unpublishes the pane, then disposes everything created under its owner.
    pub fn deinit(pane: *Pane) void {
        const app = pane.app;
        pane.unpublish();
        if ((app.active_pane.getUntracked() catch 0) == pane.index) app.active_pane.set(0) catch {};
        pane.owner.deinit();
    }

    fn computeViewport(pane: *Pane) anyerror!geo.Rect {
        return (try pane.camera.get()).viewport(try pane.size.get());
    }

    fn computePinHover(pane: *Pane) anyerror!?PlaceIndex {
        const pointer = try pane.pointer.get() orelse return null;
        if (try pane.dragging.get()) return null;
        const app = pane.app;
        const layout: pins.Layout = .compute(.{
            .map = app.map,
            .cam = try pane.camera.get(),
            .size = try pane.size.get(),
            .shown = try app.matching.get(),
            .focused = try app.focused.get(),
            .selected = try app.selected.get(),
            .saved = try app.saved.get(),
            .in_trip = (try app.trips.sequence.get()).places(),
        });
        return layout.hit(pointer);
    }

    /// The nearest camera this pane may show: inside the mapped area at its current size.
    pub fn limit(pane: *Pane, camera: Camera) !Camera {
        return camera.clamped(pane.app.map.bounds, try pane.size.getUntracked());
    }

    pub fn moveTo(pane: *Pane, camera: Camera) !void {
        const next = try pane.limit(camera);
        if (!std.meta.eql(next, try pane.camera.getUntracked())) try pane.camera.set(next);
    }

    /// A new size can leave the old camera showing blank land, so both change together.
    pub fn resize(pane: *Pane, size: geo.Size) !void {
        try pane.size.set(size);
        try pane.moveTo(try pane.camera.getUntracked());
    }
};

pub const App = struct {
    map: *const Map,
    owner: g.Owner,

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
    show_readout: g.RwSignal(bool),
    show_overview: g.RwSignal(bool),
    show_compare: g.RwSignal(bool),
    /// Which pane the sidebar follows and "show on map" moves: the one last touched.
    active_pane: g.RwSignal(u8),
    panes: [pane_count]g.RwSignal(?*Pane),
    /// The place most recently asked to be brought into view. Each write is a new request.
    goto: g.RwSignal(?PlaceIndex),

    /// The trip being planned, its panel switch and its directions.
    trips: trip.Trips,

    /// A search or a category chip is narrowing the map.
    focused: g.Memo(bool),
    /// The place to highlight everywhere: the hovered row, else the pin under the pointer.
    hovered: g.Memo(?PlaceIndex),
    /// Where "nearest first" is measured from.
    anchor: g.Memo(?PlaceIndex),
    /// Places matching the search text and the category chips.
    matching: g.Memo(PlaceSet),
    /// Matching places inside the active pane's viewport.
    in_view: g.Memo(PlaceSet),
    /// What the sidebar lists: places in view while browsing (the best-known
    /// `list_cap` when there are more), every match while searching.
    listed: g.Memo(PlaceSet),

    /// Rows the sidebar shows at most while browsing; `in_view` has the full count.
    pub const list_cap = 80;

    pub const home: Camera = .{ .x = -330, .y = 60, .zoom = 1.25 };

    /// `app` must stay at this address: memos keep a pointer to it.
    pub fn init(app: *App, rt: *g.Runtime, map: *const Map) !void {
        const owner = try g.Owner.new(rt);
        errdefer owner.deinit();
        app.* = .{
            .map = map,
            .owner = owner,
            .query = try .new(owner, .{}),
            .categories = try .new(owner, .empty),
            .now = try .new(owner, null),
            .notice = try .new(owner, .none),
            .focused = undefined,
            .selected = try .new(owner, null),
            .row_hover = try .new(owner, null),
            .saved = try .new(owner, .empty),
            .list_mode = try .new(owner, .in_view),
            .show_readout = try .new(owner, true),
            .show_overview = try .new(owner, true),
            .show_compare = try .new(owner, false),
            .active_pane = try .new(owner, 0),
            .panes = .{ try .new(owner, null), try .new(owner, null) },
            .goto = try .new(owner, null),
            .trips = undefined,
            .hovered = undefined,
            .anchor = undefined,
            .matching = undefined,
            .in_view = undefined,
            .listed = undefined,
        };
        app.focused = try .new(owner, app, computeFocused);
        app.hovered = try .new(owner, app, computeHovered);
        app.matching = try .new(owner, app, computeMatching);
        app.in_view = try .new(owner, app, computeInView);
        app.listed = try .new(owner, app, computeListed);
        try app.trips.init(rt.allocator, owner, map);
        app.anchor = try .new(owner, app, computeAnchor);
    }

    pub fn deinit(app: *App) void {
        app.trips.deinit();
        app.owner.deinit();
    }

    /// While a trip is being planned the list is ranked from its last visit, so
    /// opening one candidate after another does not reshuffle it. Otherwise from the open place.
    fn computeAnchor(app: *App) anyerror!?PlaceIndex {
        if (try app.trips.show.get()) {
            const seq = try app.trips.sequence.get();
            var i: usize = seq.len;
            while (i != 0) {
                i -= 1;
                if (seq.place[i]) |place| return place;
            }
        }
        return app.selected.get();
    }

    fn computeHovered(app: *App) anyerror!?PlaceIndex {
        if (try app.row_hover.get()) |place| return place;
        for (app.panes) |slot| {
            const pane = try slot.get() orelse continue;
            if (try pane.pin_hover.get()) |place| return place;
        }
        return null;
    }

    fn computeFocused(app: *App) anyerror!bool {
        return (try app.query.get()).len != 0 or (try app.categories.get()).count() != 0;
    }

    fn computeMatching(app: *App) anyerror!PlaceSet {
        const query = try app.query.get();
        const categories = try app.categories.get();
        // Typed words look in every category; the chips only narrow browsing.
        const any_category = categories.count() == 0 or query.len != 0;
        var set: PlaceSet = .empty;
        for (app.map.places, 0..) |place, i| {
            if (!any_category and !categories.contains(place.category)) continue;
            if (matches(place, query.text())) set.set(i);
        }
        return set;
    }

    fn computeInView(app: *App) anyerror!PlaceSet {
        var set: PlaceSet = .empty;
        const active = try app.active_pane.get();
        const pane = try app.panes[active].get() orelse try app.panes[0].get() orelse return set;
        const rect = try pane.viewport.get();
        const matching = try app.matching.get();
        for (app.map.places, 0..) |place, i| {
            if (matching.isSet(i) and rect.contains(place.at)) set.set(i);
        }
        return set;
    }

    fn computeListed(app: *App) anyerror!PlaceSet {
        if (try app.list_mode.get() == .saved) {
            // Everything you saved, whatever the category chips say; only the search narrows it.
            var set = try app.saved.get();
            const query = try app.query.get();
            if (query.len == 0) return set;
            var saved = set.iterator(.{});
            while (saved.next()) |i| {
                if (i >= app.map.places.len or !matches(app.map.places[i], query.text())) set.unset(i);
            }
            return set;
        }
        // A search lists every match, wherever it is.
        if ((try app.query.get()).len != 0) return try app.matching.get();
        const in_view = try app.in_view.get();
        if (in_view.count() <= list_cap) return in_view;
        // Too many to scan in a list: keep the best-known, a whole rank at a time.
        var set: PlaceSet = .empty;
        var left: usize = list_cap;
        for (0..4) |rank| {
            for (app.map.places, 0..) |place, i| {
                if (left == 0) return set;
                if (place.rank == rank and in_view.isSet(i)) {
                    set.set(i);
                    left -= 1;
                }
            }
        }
        return set;
    }

    // ---- what event handlers are allowed to do: write inputs ----

    pub fn select(app: *App, place: ?PlaceIndex) !void {
        if (try app.selected.getUntracked() != place) try app.selected.set(place);
    }

    pub fn hoverRow(app: *App, place: ?PlaceIndex) !void {
        if (try app.row_hover.getUntracked() != place) try app.row_hover.set(place);
    }

    /// Selects a place and asks the active pane to bring it into view.
    pub fn showOnMap(app: *App, place: PlaceIndex) !void {
        try app.select(place);
        try app.goto.set(place);
    }

    pub fn toggleSaved(app: *App, place: PlaceIndex) !void {
        var guard = try app.saved.write();
        defer guard.deinit();
        guard.value.toggle(place);
        try guard.commit();
    }

    pub fn activate(app: *App, pane: u8) !void {
        if (try app.active_pane.getUntracked() != pane) try app.active_pane.set(pane);
    }

    pub fn toggleCategory(app: *App, category: Category) !void {
        var guard = try app.categories.write();
        defer guard.deinit();
        guard.value.toggle(category);
        try guard.commit();
    }

    /// Adds a visit to the trip, opens the trip panel and points the inspector at it.
    pub fn addToTrip(app: *App, place: PlaceIndex) !void {
        const id = try app.trips.addStop(place);
        try app.trips.setShown(true);
        try app.trips.inspect(id);
    }

    pub fn setCategory(app: *App, category: Category, on: bool) !void {
        if ((try app.categories.getUntracked()).contains(category) != on) try app.toggleCategory(category);
    }
};

pub const Notice = enum { none, address, coordinates };

fn matches(place: mapdata.Place, needle: []const u8) bool {
    if (needle.len == 0) return true;
    inline for (.{ "name", "branch", "kind", "detail", "street" }) |field| {
        if (std.ascii.findIgnoreCase(@field(place, field), needle) != null) return true;
    }
    if (std.ascii.findIgnoreCase(place.category.label(), needle) != null) return true;
    if (place.outdoor and std.ascii.findIgnoreCase("outdoor seating patio", needle) != null) return true;
    if (place.wifi and std.ascii.findIgnoreCase("wi-fi wifi internet", needle) != null) return true;
    return false;
}

test "the sidebar follows the active pane and survives that pane closing" {
    const gpa = std.testing.allocator;
    var map = try Map.load(gpa, Map.embedded);
    defer map.deinit();
    var rt = g.Runtime.init(gpa);
    defer rt.deinit();
    var app: App = undefined;
    try app.init(&rt, &map);
    defer app.deinit();

    var main: Pane = undefined;
    try main.init(&app, 0, App.home);
    try main.size.set(.{ .w = 900, .h = 700 });
    const near = (try app.in_view.get()).count();
    try std.testing.expect(near > 0 and near < map.places.len);

    var other: Pane = undefined;
    try other.init(&app, 1, .{ .x = 0, .y = 0, .zoom = 0.2 });
    try other.size.set(.{ .w = 900, .h = 700 });
    try app.activate(1);
    try std.testing.expectEqual(map.places.len, (try app.in_view.get()).count());

    other.deinit();
    try rt.executor.runUntilIdle();
    try std.testing.expectEqual(near, (try app.in_view.get()).count());

    try app.query.set(.from("  STUMPTOWN "));
    const hits = try app.matching.get();
    try std.testing.expect(hits.count() >= 1 and hits.count() < 10);

    // Category chips narrow the same derived list, and a long list is capped.
    try app.query.set(.{});
    try app.toggleCategory(.food);
    for (map.places, 0..) |place, i| try std.testing.expectEqual(place.category == .food, (try app.matching.get()).isSet(i));
    try std.testing.expect(try app.focused.get());
    try app.toggleCategory(.food);
    try main.moveTo(.{ .x = 0, .y = 0, .zoom = 0.3 });
    try std.testing.expect((try app.in_view.get()).count() > App.list_cap);
    try std.testing.expectEqual(App.list_cap, (try app.listed.get()).count());

    // A pin stays hovered while the pointer is on it, and stops when the map slides away.
    try main.moveTo(.{ .x = App.home.x, .y = App.home.y, .zoom = 2.5 });
    const cam = try main.camera.get();
    const size = try main.size.get();
    const first = map.places[(try app.in_view.get()).findFirstSet().?];
    const pointer = cam.toScreen(size, first.at);
    try main.pointer.set(pointer);
    const under = (try app.hovered.get()).?;
    const at = cam.toScreen(size, map.places[under].at);
    try std.testing.expect(std.math.hypot(at.x - pointer.x, at.y - pointer.y) < 16);
    try main.moveTo(.{ .x = cam.x + 300, .y = cam.y, .zoom = cam.zoom });
    try std.testing.expect(try app.hovered.get() != under);
    try app.hoverRow(3);
    try std.testing.expectEqual(3, try app.hovered.get());
    main.deinit();
}
