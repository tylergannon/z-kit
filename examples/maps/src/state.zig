//! Everything the Maps window knows, as reactive values. No GTK in here.
//!
//! Event handlers call the small `App`/`Pane` methods, which only write signals.
//! Every view reads these through its own effects; no view reaches into another.
const std = @import("std");
const g = @import("reactive_graph");
const geo = @import("geo.zig");
const mapdata = @import("mapdata.zig");
const Map = mapdata.Map;
const PlaceSet = mapdata.PlaceSet;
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

/// A request to bring a café into view. `serial` makes repeats of the same café count.
pub const Goto = struct { place: u8 = 0, serial: u32 = 0 };

pub const pane_count = 2;

/// One map view's own reactive state. Lives in that view's owner and dies with it.
pub const Pane = struct {
    app: *App,
    index: u8,
    owner: g.Owner,
    camera: g.RwSignal(Camera),
    size: g.RwSignal(geo.Size),
    /// World position under the pointer, when the pointer is over this view.
    cursor: g.RwSignal(?geo.Point),
    dragging: g.RwSignal(bool),
    viewport: g.Memo(geo.Rect),

    pub fn init(pane: *Pane, app: *App, index: u8, camera: Camera) !void {
        const owner = try app.owner.child();
        errdefer owner.deinit();
        pane.* = .{
            .app = app,
            .index = index,
            .owner = owner,
            .camera = try .new(owner, camera),
            .size = try .new(owner, .{}),
            .cursor = try .new(owner, null),
            .dragging = try .new(owner, false),
            .viewport = undefined,
        };
        pane.viewport = try .new(owner, pane, computeViewport);
        try app.panes[index].set(pane);
    }

    /// Unpublishes the pane, then disposes everything created under its owner.
    pub fn deinit(pane: *Pane) void {
        const app = pane.app;
        app.panes[pane.index].set(null) catch {};
        if ((app.active_pane.getUntracked() catch 0) == pane.index) app.active_pane.set(0) catch {};
        pane.owner.deinit();
    }

    fn computeViewport(pane: *Pane) anyerror!geo.Rect {
        return (try pane.camera.get()).viewport(try pane.size.get());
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
    selected: g.RwSignal(?u8),
    hovered: g.RwSignal(?u8),
    saved: g.RwSignal(PlaceSet),
    list_mode: g.RwSignal(ListMode),
    show_readout: g.RwSignal(bool),
    show_overview: g.RwSignal(bool),
    show_compare: g.RwSignal(bool),
    /// Which pane the sidebar follows and "show on map" moves: the one last touched.
    active_pane: g.RwSignal(u8),
    panes: [pane_count]g.RwSignal(?*Pane),
    goto: g.RwSignal(Goto),

    /// Cafés matching the search text.
    matching: g.Memo(PlaceSet),
    /// Matching cafés inside the active pane's viewport.
    in_view: g.Memo(PlaceSet),
    /// What the sidebar lists: cafés in view while browsing, every match while searching.
    listed: g.Memo(PlaceSet),

    pub const home: Camera = .{ .x = -330, .y = 60, .zoom = 1.25 };

    /// `app` must stay at this address: memos keep a pointer to it.
    pub fn init(app: *App, rt: *g.Runtime, map: *const Map) !void {
        const owner = try g.Owner.new(rt);
        errdefer owner.deinit();
        app.* = .{
            .map = map,
            .owner = owner,
            .query = try .new(owner, .{}),
            .selected = try .new(owner, null),
            .hovered = try .new(owner, null),
            .saved = try .new(owner, .empty),
            .list_mode = try .new(owner, .in_view),
            .show_readout = try .new(owner, true),
            .show_overview = try .new(owner, true),
            .show_compare = try .new(owner, false),
            .active_pane = try .new(owner, 0),
            .panes = .{ try .new(owner, null), try .new(owner, null) },
            .goto = try .new(owner, .{}),
            .matching = undefined,
            .in_view = undefined,
            .listed = undefined,
        };
        app.matching = try .new(owner, app, computeMatching);
        app.in_view = try .new(owner, app, computeInView);
        app.listed = try .new(owner, app, computeListed);
    }

    pub fn deinit(app: *App) void {
        app.owner.deinit();
    }

    fn computeMatching(app: *App) anyerror!PlaceSet {
        const query = try app.query.get();
        var set: PlaceSet = .empty;
        for (app.map.places, 0..) |place, i| {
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
        return switch (try app.list_mode.get()) {
            // Browsing lists what the map shows; a search lists every match, wherever it is.
            .in_view => if ((try app.query.get()).len == 0) try app.in_view.get() else try app.matching.get(),
            .saved => (try app.saved.get()).intersectWith(try app.matching.get()),
        };
    }

    // ---- what event handlers are allowed to do: write inputs ----

    pub fn select(app: *App, place: ?u8) !void {
        if (try app.selected.getUntracked() != place) try app.selected.set(place);
    }

    pub fn hover(app: *App, place: ?u8) !void {
        if (try app.hovered.getUntracked() != place) try app.hovered.set(place);
    }

    /// Selects a café and asks the active pane to bring it into view.
    pub fn showOnMap(app: *App, place: u8) !void {
        try app.select(place);
        const last = try app.goto.getUntracked();
        try app.goto.set(.{ .place = place, .serial = last.serial +% 1 });
    }

    pub fn toggleSaved(app: *App, place: u8) !void {
        var guard = try app.saved.write();
        defer guard.deinit();
        guard.value.toggle(place);
    }

    pub fn activate(app: *App, pane: u8) !void {
        if (try app.active_pane.getUntracked() != pane) try app.active_pane.set(pane);
    }

    pub fn placeByOsmId(app: *const App, id: u64) ?u8 {
        for (app.map.places, 0..) |place, i| if (place.osm_id == id) return @intCast(i);
        return null;
    }
};

fn matches(place: mapdata.Place, needle: []const u8) bool {
    if (needle.len == 0) return true;
    inline for (.{ "name", "street", "cuisine", "brand" }) |field| {
        if (std.ascii.findIgnoreCase(@field(place, field), needle) != null) return true;
    }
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
    main.deinit();
}
