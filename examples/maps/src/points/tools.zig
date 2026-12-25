//! Its own file so every change to a dropped pin is made here: others ask with `keep`, `release` and `putBack`.
//!
//! What the user does to a point of the map by hand: the menu opened there,
//! pins dropped on it, and the line measured along it.
//!
//! Everything here is state and rules. The widgets that show it are in
//! `tools_ui.zig`, and the marks on the map are drawn by `marks.zig`.
//!
//! Three rules run through it:
//!   * A menu, a pin and a measured point are where the user put them. An
//!     address looked up for that point describes it and never moves it.
//!   * An address that arrives late is for the pin as it was when asked. A
//!     pin since moved, renamed or removed is not touched by it.
//!   * Dropping, measuring, copying and centring need no connection.

const std = @import("std");
const g = @import("reactive_graph");
const s = @import("reactive_stores");
const ws = @import("world_services");
const state = @import("../state.zig");
const mapdata = @import("../portland/mapdata.zig");
const prefs = @import("../prefs.zig");
const trip = @import("../trips/trip.zig");
const world_mod = @import("../places/world.zig");
const guides_mod = @import("../guides/guides.zig");

const App = state.App;
const Str = world_mod.Str;
const Place = world_mod.Place;

pub const max_pins = 64;
pub const max_points = 32;

/// A pin the user dropped. Its name and note are the user's; its address is
/// what the world says is there.
pub const Dropped = struct {
    /// This pin's own number: given once, kept on disk with a saved pin, never given again.
    id: u32,
    lat: f64,
    lon: f64,
    name: Str(80) = .{},
    note: Str(200) = .{},
    address: Str(160) = .{},
    /// Kept between runs. An unsaved pin lasts until the app closes.
    saved: bool = false,
    /// Came in with an imported guide and has not been touched since: not
    /// saved by hand, renamed, noted or moved. Such a pin is here only for
    /// its guide and leaves with it; any of those makes it the user's own.
    brought: bool = false,

    /// What to call it: the user's name, else what it is. Never the name of
    /// whatever stands nearest: a pin on the riverbank is not the café beside it.
    pub fn title(pin: *const Dropped) []const u8 {
        if (pin.name.len != 0) return pin.name.text();
        return "Dropped Pin";
    }
};

pub const Pins = struct {
    list: s.Vec(Dropped, max_pins) = .{},
    /// The number the next pin gets. Kept on disk, so the number of a pin that is gone is never given again.
    next_id: u32 = 1,

    pub const store_options = .{
        .list = .{ .key = .id },
        .next_id = .{ .patch = keepHighest },
    };

    /// Adds a pin that came in with a guide, under a number of its own. It is
    /// here for that guide only, until the user makes it their own.
    pub fn bring(book: *Pins, pin: *const Dropped) !u32 {
        var fresh = pin.*;
        fresh.id = book.next_id;
        fresh.saved = true;
        fresh.brought = true;
        try book.list.append(fresh);
        book.next_id += 1;
        return fresh.id;
    }

    fn keepHighest(mine: *u32, incoming: u32) void {
        mine.* = @max(mine.*, incoming);
    }
};

/// What the menu was opened on.
pub const Target = union(enum) {
    ground,
    dropped: u32,
    /// A place of the world with a mark on the map.
    place: Place,
    portland: mapdata.PlaceIndex,
    /// A point of the line being measured.
    point: u8,
};

pub const Menu = struct {
    serial: u32,
    pane: u8,
    /// The point it was opened at. Every item acts on this, whatever arrives later.
    lat: f64,
    lon: f64,
    /// The same point in the map view, in view pixels, for placing the menu.
    x: f32,
    y: f32,
    target: Target,
};

pub const Command = enum {
    open_details,
    remove_pin,
    remove_point,
    directions_from,
    directions_to,
    drop_pin,
    whats_here,
    search_nearby,
    measure,
    clear_measure,
    end_measure,
    copy_coordinates,
    center,
    set_home,
    set_work,
};

pub const Item = struct {
    command: Command,
    label: [:0]const u8,
    /// Items of one group sit together, with a line between groups.
    group: u8,
    /// Why it cannot be used now. Empty when it can.
    reason: [:0]const u8 = "",

    pub fn enabled(item: Item) bool {
        return item.reason.len == 0;
    }
};

pub const max_items = 14;
const needs_connection = "Needs a connection. Offline Only is on.";

/// The menu for what was clicked: the items that suit it, in order.
pub fn items(target: Target, offline: bool, measuring: bool, out: *[max_items]Item) []const Item {
    var n: usize = 0;
    const off: [:0]const u8 = if (offline) needs_connection else "";
    switch (target) {
        .ground => {},
        .dropped => {
            out[n] = .{ .command = .open_details, .label = "Show Pin Details", .group = 0 };
            out[n + 1] = .{ .command = .remove_pin, .label = "Remove Pin", .group = 0 };
            n += 2;
        },
        .place, .portland => {
            out[n] = .{ .command = .open_details, .label = "Show Details", .group = 0 };
            n += 1;
        },
        .point => {
            out[n] = .{ .command = .remove_point, .label = "Remove This Point", .group = 0 };
            n += 1;
        },
    }
    // Naming an end of a trip asks nobody. The trip panel says what it can route, and how.
    out[n] = .{ .command = .directions_from, .label = "Directions From Here", .group = 1 };
    out[n + 1] = .{ .command = .directions_to, .label = "Directions To Here", .group = 1 };
    n += 2;
    if (target != .dropped) {
        out[n] = .{ .command = .drop_pin, .label = "Drop Pin", .group = 2 };
        n += 1;
    }
    out[n] = .{ .command = .whats_here, .label = "What\u{2019}s Here?", .group = 2, .reason = off };
    out[n + 1] = .{ .command = .search_nearby, .label = "Search Nearby\u{2026}", .group = 2, .reason = off };
    n += 2;
    if (target != .point) {
        out[n] = .{ .command = .measure, .label = if (measuring) "Add Measuring Point Here" else "Measure Distance", .group = 3 };
        n += 1;
    }
    if (measuring) {
        out[n] = .{ .command = .clear_measure, .label = "Clear Measurement", .group = 3 };
        out[n + 1] = .{ .command = .end_measure, .label = "Stop Measuring", .group = 3 };
        n += 2;
    }
    out[n] = .{ .command = .copy_coordinates, .label = "Copy Coordinates", .group = 4 };
    out[n + 1] = .{ .command = .center, .label = "Center Map Here", .group = 4 };
    n += 2;
    if (target != .point) {
        out[n] = .{ .command = .set_home, .label = "Set as Home", .group = 5 };
        out[n + 1] = .{ .command = .set_work, .label = "Set as Work", .group = 5 };
        n += 2;
    }
    return out[0..n];
}

/// What is known about a point that was asked about.
pub const Here = union(enum) {
    /// Nothing is being asked.
    none,
    offline,
    loading,
    ready: Str(160),
    /// The services know of nothing there.
    nothing,
    unavailable,
};

/// The line being measured.
pub const Measure = struct {
    on: bool = false,
    len: u8 = 0,
    points: [max_points]ws.LatLon = undefined,

    pub fn list(m: *const Measure) []const ws.LatLon {
        return m.points[0..m.len];
    }

    /// The length of the leg that ends at point `i` (1 or more), in metres.
    pub fn leg(m: *const Measure, i: usize) f64 {
        return between(m.points[i - 1], m.points[i]);
    }

    pub fn total(m: *const Measure) f64 {
        var sum: f64 = 0;
        for (1..@max(1, m.len)) |i| sum += m.leg(i);
        return sum;
    }
};

/// The shortest way over the globe between two points, in metres.
pub fn between(a: ws.LatLon, b: ws.LatLon) f64 {
    return world_mod.metres(a.lat, a.lon, b.lat, b.lon);
}

/// The point a fraction `f` of the way along the shortest way from `a` to `b`.
/// The line on the map is drawn through these, so it bends as the globe does
/// and crosses the date line the short way.
pub fn along(a: ws.LatLon, b: ws.LatLon, f: f64) ws.LatLon {
    const rad = std.math.degreesToRadians;
    const lat1 = rad(a.lat);
    const lon1 = rad(a.lon);
    const lat2 = rad(b.lat);
    const lon2 = rad(b.lon);
    const d = between(a, b) / 6_371_008.8;
    if (d < 1e-9) return a;
    const sin_d = @sin(d);
    // Opposite ends of the globe: every way round is as short. Go by longitude.
    if (@abs(sin_d) < 1e-9) return .{ .lat = a.lat + (b.lat - a.lat) * f, .lon = a.lon + (b.lon - a.lon) * f };
    const p = @sin((1 - f) * d) / sin_d;
    const q = @sin(f * d) / sin_d;
    const x = p * @cos(lat1) * @cos(lon1) + q * @cos(lat2) * @cos(lon2);
    const y = p * @cos(lat1) * @sin(lon1) + q * @cos(lat2) * @sin(lon2);
    const z = p * @sin(lat1) + q * @sin(lat2);
    return .{
        .lat = std.math.radiansToDegrees(std.math.atan2(z, @sqrt(x * x + y * y))),
        .lon = std.math.radiansToDegrees(std.math.atan2(y, x)),
    };
}

/// A measured length for people: metres or feet when short, kilometres or
/// miles when long, with the thousands set apart ("15,613 km").
pub fn lengthText(buf: []u8, metres: f64, units: prefs.Units) []const u8 {
    const Unit = struct { value: f64, name: []const u8, places: u8 };
    const unit: Unit = switch (units) {
        .km => if (metres < 1000)
            .{ .value = metres, .name = "m", .places = 0 }
        else if (metres < 100_000)
            .{ .value = metres / 1000, .name = "km", .places = 1 }
        else
            .{ .value = metres / 1000, .name = "km", .places = 0 },
        .mi => blk: {
            const feet = metres / 0.3048;
            const miles = metres / 1609.344;
            break :blk if (feet < 1000)
                .{ .value = feet, .name = "ft", .places = 0 }
            else if (miles < 100)
                .{ .value = miles, .name = "mi", .places = 1 }
            else
                .{ .value = miles, .name = "mi", .places = 0 };
        },
    };
    if (unit.places == 1) return std.fmt.bufPrint(buf, "{d:.1} {s}", .{ unit.value, unit.name }) catch "";
    const whole: u64 = @intFromFloat(@round(@max(0, unit.value)));
    var digits: [24]u8 = undefined;
    const plain = std.fmt.bufPrint(&digits, "{d}", .{whole}) catch return "";
    var n: usize = 0;
    for (plain, 0..) |digit, i| {
        if (i != 0 and (plain.len - i) % 3 == 0) {
            if (n == buf.len) return "";
            buf[n] = ',';
            n += 1;
        }
        if (n == buf.len) return "";
        buf[n] = digit;
        n += 1;
    }
    return std.fmt.bufPrint(buf[n..], " {s}", .{unit.name}) catch return "";
}

/// The same, as one slice: `lengthText` writes the number and the unit one after the other.
pub fn length(buf: []u8, metres: f64, units: prefs.Units) []const u8 {
    const tail = lengthText(buf, metres, units);
    if (tail.len == 0) return "";
    // One decimal place: the whole text is `tail`. Otherwise `tail` is the unit after the digits.
    const start = @intFromPtr(tail.ptr) - @intFromPtr(buf.ptr);
    return buf[0 .. start + tail.len];
}

/// A short word after something was done, with Undo where it can be undone.
pub const Toast = struct {
    kind: Kind,
    serial: u32,

    pub const Kind = enum { pin_removed, pin_restored, search_near, pins_full, points_full, copied, pin_stays };
};

pub const PinCard = struct {
    id: u32,
    /// The map it was opened from.
    pane: u8,
    /// The next click on the map puts the pin there.
    moving: bool = false,
    /// Remove was pressed on a pin that is Home, Work or in a guide: the card
    /// says what goes with it, and the next press removes it.
    confirm: bool = false,
};

/// The pin last removed, and everything that pointed at it.
pub const Removed = struct { pin: Dropped, stash: guides_mod.Stash };

const PinAsked = struct { ticket: ?u64, id: u32, lat: f64, lon: f64 };
const MenuAsked = struct {
    ticket: ?u64,
    serial: u32,
    /// "What's Here?" was chosen before the answer came: it goes to this card.
    visit: ?u32 = null,
};

pub const Tools = struct {
    app: *App,
    pins: s.Store(Pins) = undefined,
    menu: g.RwSignal(?Menu) = undefined,
    menu_serial: u32 = 0,
    card: g.RwSignal(?PinCard) = undefined,
    measure: g.RwSignal(Measure) = undefined,
    toast: g.RwSignal(?Toast) = undefined,
    toasts: u32 = 0,
    /// The pin last removed, for Undo.
    removed: g.RwSignal(?Removed) = undefined,

    /// What is at the menu's point, and what is at a pin. Two questions, so a
    /// menu opened elsewhere does not call back the address a pin is waiting for.
    menu_where: g.Action(world_mod.WhereInput, world_mod.Where) = undefined,
    menu_ticket: ?g.Action(world_mod.WhereInput, world_mod.Where).Ticket = null,
    menu_asked: g.RwSignal(?MenuAsked) = undefined,
    pin_where: g.Action(world_mod.WhereInput, world_mod.Where) = undefined,
    pin_ticket: ?g.Action(world_mod.WhereInput, world_mod.Where).Ticket = null,
    pin_asked: g.RwSignal(?PinAsked) = undefined,

    /// What the menu's heading says is at its point.
    here: g.Memo(Here) = undefined,
    /// What the open pin's card says is at the pin.
    pin_here: g.Memo(Here) = undefined,

    pub fn init(tools: *Tools, app: *App, owner: g.Owner, worker: *g.Worker) !void {
        tools.* = .{ .app = app };
        tools.pins = try .new(owner, .{});
        tools.menu = try .new(owner, null);
        tools.card = try .new(owner, null);
        tools.measure = try .new(owner, .{});
        tools.toast = try .new(owner, null);
        tools.removed = try .new(owner, null);
        tools.menu_where = try .new(owner, worker, world_mod.whereAt);
        tools.menu_asked = try .new(owner, null);
        tools.pin_where = try .new(owner, worker, world_mod.whereAt);
        tools.pin_asked = try .new(owner, null);
        tools.here = try .new(owner, tools, computeHere);
        tools.pin_here = try .new(owner, tools, computePinHere);
        _ = try g.ImmediateEffect.new(owner, tools, offlineChanged);
        _ = try g.watch(owner, tools, arrivedPin, keepAddress, false);
        _ = try g.watch(owner, tools, arrivedMenu, tellCard, false);
        _ = try g.watch(owner, tools, orphaned, closeOrphans, true);
    }

    pub fn deinit(tools: *Tools) void {
        if (tools.menu_ticket) |ticket| ticket.abort() catch {};
        if (tools.pin_ticket) |ticket| ticket.abort() catch {};
        tools.menu_ticket = null;
        tools.pin_ticket = null;
    }

    fn offline(tools: *Tools) !bool {
        return tools.app.prefs.offline_only.getUntracked();
    }

    pub fn tell(tools: *Tools, kind: Toast.Kind) !void {
        tools.toasts +%= 1;
        try tools.toast.set(.{ .kind = kind, .serial = tools.toasts });
    }

    pub fn hush(tools: *Tools) !void {
        if (try tools.toast.getUntracked() != null) try tools.toast.set(null);
    }

    // ---- the menu ----

    /// Opens the menu at a point of a map. It is whole at once: what is there
    /// is asked for and fills the heading in when it comes.
    pub fn openMenu(tools: *Tools, pane: u8, at: ws.LatLon, x: f32, y: f32, target: Target) !void {
        try tools.dropMenuQuestion();
        tools.menu_serial +%= 1;
        try tools.app.activate(pane);
        try tools.menu.set(.{ .serial = tools.menu_serial, .pane = pane, .lat = at.lat, .lon = at.lon, .x = x, .y = y, .target = target });
        const backend = tools.app.world.backend orelse return;
        if (try tools.offline()) return;
        tools.menu_ticket = tools.menu_where.dispatchLatest(.{ .backend = backend, .lat = at.lat, .lon = at.lon }) catch |err| switch (err) {
            error.Disposed => return err,
            else => null,
        };
        try tools.menu_asked.set(.{ .ticket = if (tools.menu_ticket) |ticket| ticket.id else null, .serial = tools.menu_serial });
    }

    fn dropMenuQuestion(tools: *Tools) !void {
        if (tools.menu_ticket) |ticket| {
            tools.menu_ticket = null;
            try ticket.abort();
        }
        if (try tools.menu_asked.getUntracked() != null) try tools.menu_asked.set(null);
    }

    /// Esc, a click elsewhere, or the menu's map closing. Nothing on the map changes.
    pub fn closeMenu(tools: *Tools) !void {
        if (try tools.menu.getUntracked() == null) return;
        try tools.menu.set(null);
        // "What's Here?" still waiting keeps its question; anything else lets it go.
        const asked = try tools.menu_asked.getUntracked();
        if (asked == null or asked.?.visit == null) try tools.dropMenuQuestion();
    }

    fn computeHere(tools: *Tools) anyerror!Here {
        const menu = try tools.menu.get() orelse return .none;
        if (try tools.app.prefs.offline_only.get()) return .offline;
        const asked = try tools.menu_asked.get() orelse return .unavailable;
        if (asked.serial != menu.serial) return .unavailable;
        return tools.answer(&tools.menu_where, asked.ticket);
    }

    /// What an asked question has come to, for the ticket that carries it.
    fn answer(_: *Tools, action: *g.Action(world_mod.WhereInput, world_mod.Where), carried: ?u64) !Here {
        const ticket = carried orelse return .unavailable;
        if (try action.pending()) return .loading;
        if (try action.publishedId() != ticket) return .unavailable;
        var guard = try (try action.value()).read();
        defer guard.deinit();
        const outcome = guard.value.* orelse return .unavailable;
        return switch (outcome) {
            .ok => |found| if (found.found) .{ .ready = describe(&found.place) } else .nothing,
            .err => .unavailable,
        };
    }

    /// Does what a menu item says, to the point the menu was opened at.
    /// Copying to the clipboard and putting the keyboard in the search box are
    /// the window's to do; it calls this as well.
    pub fn act(tools: *Tools, command: Command) !void {
        const menu = try tools.menu.getUntracked() orelse return;
        const app = tools.app;
        const at: ws.LatLon = .{ .lat = menu.lat, .lon = menu.lon };
        // Read before the menu closes and its question is let go.
        const known = try tools.here.getUntracked();
        var visit: ?u32 = null;
        switch (command) {
            .open_details => switch (menu.target) {
                .dropped => |id| try tools.openPin(id),
                .place => |place| try app.world.open(place),
                .portland => |place| try app.select(place),
                .ground, .point => {},
            },
            .remove_pin => switch (menu.target) {
                .dropped => |id| try tools.askRemove(id),
                else => {},
            },
            .remove_point => switch (menu.target) {
                .point => |index| try tools.removePoint(index),
                else => {},
            },
            .directions_from, .directions_to => {
                const end: trip.Trips.End = if (command == .directions_from) .start else .end;
                switch (menu.target) {
                    // A bundled place stays itself, with its door and its hours.
                    .portland => |place| {
                        const id = app.trips.addPlace(place, end) catch |err| switch (err) {
                            error.TripFull => return app.trips.setShown(true),
                            else => return err,
                        };
                        try app.trips.setShown(true);
                        try app.trips.inspect(id);
                    },
                    .place => |place| try app.directions(end, place.lat, place.lon, place.name.text()),
                    .dropped => |id| {
                        const pin = try tools.pinById(id) orelse return;
                        try app.directions(end, pin.lat, pin.lon, pin.title());
                    },
                    // Bare ground is its own coordinates: the shop nearest to it is not where this visit is.
                    .ground, .point => try app.directions(end, at.lat, at.lon, ""),
                }
            },
            .drop_pin => _ = try tools.drop(at),
            .whats_here => {
                // The card is for the point clicked. What stands there names it.
                var place = Place.fromCoordinates(at.lat, at.lon);
                if (try tools.foundAtMenu()) |found| place = at_point(found, at);
                try app.world.open(place);
                if (known == .loading) visit = (try app.world.card.getUntracked()).?.visit;
            },
            .search_nearby => {
                const level = if (try app.panes[menu.pane].getUntracked()) |pane| app.map.world.level((try pane.camera.getUntracked()).zoom) else 15;
                try app.camera.jumpTo(at.lat, at.lon, @floatCast(@max(level, 14)));
                try tools.tell(.search_near);
            },
            .measure => try tools.addPoint(at),
            .clear_measure => try tools.clearMeasure(),
            .end_measure => try tools.endMeasure(),
            .copy_coordinates => try tools.tell(.copied),
            .center => {
                const level = if (try app.panes[menu.pane].getUntracked()) |pane| app.map.world.level((try pane.camera.getUntracked()).zoom) else 15;
                try app.camera.jumpTo(at.lat, at.lon, @floatCast(level));
            },
            .set_home, .set_work => {
                const subject: guides_mod.Subject = switch (menu.target) {
                    .dropped => |id| .{ .pin = id },
                    .place => |place| .{ .place = place },
                    .portland => |place| .{ .place = world_mod.World.fromBundled(app.map, place) },
                    // Bare ground is its own coordinates, as it is for a trip.
                    .ground, .point => .{ .place = .fromCoordinates(at.lat, at.lon) },
                };
                _ = try app.guides.set(if (command == .set_home) .home else .work, subject);
            },
        }
        if (visit) |waiting| {
            var asked = try tools.menu_asked.getUntracked() orelse return tools.closeMenu();
            asked.visit = waiting;
            try tools.menu_asked.set(asked);
        }
        try tools.closeMenu();
    }

    /// The place found at the menu's point, when the answer is in.
    fn foundAtMenu(tools: *Tools) !?Place {
        const asked = try tools.menu_asked.getUntracked() orelse return null;
        const ticket = asked.ticket orelse return null;
        if (try tools.menu_where.publishedId() != ticket) return null;
        var guard = try (try tools.menu_where.value()).readUntracked();
        defer guard.deinit();
        const outcome = guard.value.* orelse return null;
        return switch (outcome) {
            .ok => |found| if (found.found) found.place else null,
            .err => null,
        };
    }

    fn arrivedMenu(tools: *Tools) anyerror!usize {
        return (try tools.menu_where.version()).get();
    }

    /// The answer "What's Here?" was waiting for: the card opened for that
    /// point learns what stands there, if it is still that card.
    fn tellCard(tools: *Tools, _: usize, _: ?usize) anyerror!void {
        const asked = try tools.menu_asked.getUntracked() orelse return;
        const visit = asked.visit orelse return;
        if (try tools.menu_where.pending()) return;
        const found = try tools.foundAtMenu();
        tools.menu_ticket = null;
        try tools.menu_asked.set(null);
        const card = try tools.app.world.card.getUntracked() orelse return;
        if (card.visit != visit) return;
        if (found) |place| try tools.app.world.adopt(visit, at_point(place, .{ .lat = card.place.lat, .lon = card.place.lon }));
    }

    // ---- pins ----

    fn find(book: *const Pins, id: u32) ?usize {
        for (book.list.slice(), 0..) |pin, i| if (pin.id == id) return i;
        return null;
    }

    pub fn pinById(tools: *Tools, id: u32) !?Dropped {
        const book = try tools.pins.getUntracked();
        return if (find(&book, id)) |i| book.list.slice()[i] else null;
    }

    /// Drops a pin exactly there and opens its card. Null when no more fit.
    pub fn drop(tools: *Tools, at: ws.LatLon) !?u32 {
        var book = try tools.pins.getUntracked();
        if (book.list.len == max_pins) {
            try tools.tell(.pins_full);
            return null;
        }
        const id = book.next_id;
        book.next_id += 1;
        try book.list.append(.{ .id = id, .lat = at.lat, .lon = at.lon });
        try tools.pins.patch(book);
        try tools.openPin(id);
        return id;
    }

    /// Changes one pin. `change` gets a pointer to it.
    fn edit(tools: *Tools, id: u32, ctx: anytype, comptime change: fn (@TypeOf(ctx), *Dropped) void) !bool {
        var book = try tools.pins.getUntracked();
        const i = find(&book, id) orelse return false;
        change(ctx, &book.list.items()[i]);
        try tools.pins.patch(book);
        return true;
    }

    pub fn rename(tools: *Tools, id: u32, name: []const u8) !void {
        _ = try tools.edit(id, std.mem.trim(u8, name, " \t\r\n"), struct {
            fn change(text: []const u8, p: *Dropped) void {
                p.name.set(text);
                p.brought = false;
            }
        }.change);
    }

    pub fn setNote(tools: *Tools, id: u32, note: []const u8) !void {
        _ = try tools.edit(id, std.mem.trim(u8, note, " \t\r\n"), struct {
            fn change(text: []const u8, p: *Dropped) void {
                p.note.set(text);
                p.brought = false;
            }
        }.change);
    }

    pub fn setSaved(tools: *Tools, id: u32, saved: bool) !void {
        // A pin that is Home, Work or in a guide is kept for them: it cannot quietly stop being saved.
        if (!saved and try tools.app.guides.pointedAt(.{ .kind = .pin, .id = id })) return tools.tell(.pin_stays);
        _ = try tools.edit(id, saved, struct {
            fn change(on: bool, p: *Dropped) void {
                p.saved = on;
                p.brought = false;
            }
        }.change);
    }

    // What points at a pin (a guide, Home, Work) asks for it here and never
    // writes a pin itself. The same three as for a place, in `world.zig`.

    /// Keeps a pin between runs because something is about to point at it.
    pub fn keep(tools: *Tools, id: u32) !void {
        try tools.setSaved(id, true);
    }

    /// Something stopped pointing at this pin. If nothing else does and it only
    /// came with a guide, it goes, and its card with it. The user's own stays.
    pub fn release(tools: *Tools, id: u32) !void {
        var book = try tools.pins.getUntracked();
        const i = find(&book, id) orelse return;
        if (!book.list.slice()[i].brought or try tools.app.guides.pointedAt(.{ .kind = .pin, .id = id })) return;
        _ = try book.list.orderedRemove(i);
        if (try tools.card.getUntracked()) |card| if (card.id == id) try tools.closeCard();
        try tools.pins.patch(book);
    }

    /// Puts back a pin that `release` let go, as it was and under its own
    /// number. False when there is no room.
    pub fn putBack(tools: *Tools, was: Dropped) !bool {
        var book = try tools.pins.getUntracked();
        if (book.list.len == max_pins) return false;
        book.next_id = @max(book.next_id, was.id + 1);
        try book.list.append(was);
        try tools.pins.patch(book);
        return true;
    }

    /// Puts the pin somewhere else. Its old address was for the old spot.
    pub fn move(tools: *Tools, id: u32, to: ws.LatLon) !void {
        const moved = try tools.edit(id, to, struct {
            fn change(at: ws.LatLon, p: *Dropped) void {
                p.lat = at.lat;
                p.lon = at.lon;
                p.address = .{};
                p.brought = false;
            }
        }.change);
        if (!moved) return;
        if (try tools.card.getUntracked()) |card| if (card.id == id) {
            if (card.moving) try tools.card.set(.{ .id = id, .pane = card.pane });
            try tools.askAddress(id);
        };
    }

    /// "Move": the next click on the map is where the pin goes.
    pub fn setMoving(tools: *Tools, on: bool) !void {
        var card = try tools.card.getUntracked() orelse return;
        if (card.moving == on) return;
        card.moving = on;
        try tools.card.set(card);
    }

    /// Remove, as a button or a menu asks for it. A pin that is Home, Work or
    /// in a guide is not taken out of them on one press: its card opens and
    /// says what would go with it, and the second press removes it.
    pub fn askRemove(tools: *Tools, id: u32) !void {
        if (try tools.app.guides.pointedAt(.{ .kind = .pin, .id = id })) {
            const card = try tools.card.getUntracked();
            const confirmed = if (card) |open| open.id == id and open.confirm else false;
            if (!confirmed) {
                if (card == null or card.?.id != id) try tools.openPin(id);
                var open = try tools.card.getUntracked() orelse return;
                open.confirm = true;
                open.moving = false;
                return tools.card.set(open);
            }
        }
        try tools.remove(id);
    }

    /// Takes a pin away, and with it its place in Home, Work and every guide.
    pub fn remove(tools: *Tools, id: u32) !void {
        var book = try tools.pins.getUntracked();
        const i = find(&book, id) orelse return;
        const gone = try book.list.orderedRemove(i);
        if (try tools.card.getUntracked()) |card| if (card.id == id) try tools.closeCard();
        // One change to see: never a guide pointing at a pin that is not there.
        try tools.app.rt.batch(.{ tools, &book, &gone }, struct {
            fn run(ctx: anytype) !void {
                const kit, const next, const pin = ctx;
                const stash = try kit.app.guides.detach(.{ .kind = .pin, .id = pin.id });
                try kit.pins.patch(next.*);
                try kit.removed.set(.{ .pin = pin.*, .stash = stash });
            }
        }.run);
        try tools.tell(.pin_removed);
    }

    /// Puts back the pin last removed, as it was, where it was in each guide.
    pub fn undo(tools: *Tools) !void {
        const back = try tools.removed.getUntracked() orelse return;
        var book = try tools.pins.getUntracked();
        if (book.list.len == max_pins) return tools.tell(.pins_full);
        try book.list.append(back.pin);
        try tools.app.rt.batch(.{ tools, &book, &back }, struct {
            fn run(ctx: anytype) !void {
                const kit, const next, const was = ctx;
                try kit.pins.patch(next.*);
                try kit.app.guides.reattach(&was.stash);
                try kit.removed.set(null);
            }
        }.run);
        try tools.tell(.pin_restored);
    }

    /// Opens a pin's card. One card is open at a time, whatever it is for.
    pub fn openPin(tools: *Tools, id: u32) !void {
        if (try tools.pinById(id) == null) return;
        try tools.app.select(null);
        try tools.app.world.close();
        try tools.dropPinQuestion();
        try tools.card.set(.{ .id = id, .pane = try tools.app.active_pane.getUntracked() });
        try tools.askAddress(id);
    }

    pub fn closeCard(tools: *Tools) !void {
        try tools.dropPinQuestion();
        if (try tools.card.getUntracked() != null) try tools.card.set(null);
    }

    fn dropPinQuestion(tools: *Tools) !void {
        if (tools.pin_ticket) |ticket| {
            tools.pin_ticket = null;
            try ticket.abort();
        }
        if (try tools.pin_asked.getUntracked() != null) try tools.pin_asked.set(null);
    }

    /// Asks what is at the pin, unless that is known or cannot be asked.
    fn askAddress(tools: *Tools, id: u32) !void {
        try tools.dropPinQuestion();
        const p = try tools.pinById(id) orelse return;
        if (p.address.len != 0) return;
        const backend = tools.app.world.backend orelse return;
        if (try tools.offline()) return;
        tools.pin_ticket = tools.pin_where.dispatchLatest(.{ .backend = backend, .lat = p.lat, .lon = p.lon }) catch |err| switch (err) {
            error.Disposed => return err,
            else => null,
        };
        try tools.pin_asked.set(.{ .ticket = if (tools.pin_ticket) |ticket| ticket.id else null, .id = id, .lat = p.lat, .lon = p.lon });
    }

    /// Retry on the pin's card.
    pub fn retryAddress(tools: *Tools) !void {
        const card = try tools.card.getUntracked() orelse return;
        try tools.askAddress(card.id);
    }

    fn computePinHere(tools: *Tools) anyerror!Here {
        const card = try tools.card.get() orelse return .none;
        var guard = try tools.pins.read();
        defer guard.deinit();
        const i = find(guard.value, card.id) orelse return .none;
        const p = &guard.value.list.slice()[i];
        if (p.address.len != 0) return .{ .ready = p.address };
        if (try tools.app.prefs.offline_only.get()) return .offline;
        const asked = try tools.pin_asked.get() orelse return .unavailable;
        if (asked.id != p.id or asked.lat != p.lat or asked.lon != p.lon) return .unavailable;
        return tools.answer(&tools.pin_where, asked.ticket);
    }

    fn arrivedPin(tools: *Tools) anyerror!usize {
        return (try tools.pin_where.version()).get();
    }

    /// An address that came for a pin is kept with it: only if the pin is
    /// still there, still where it was when asked, and has no address yet.
    /// The pin's name and note are the user's and are never touched.
    fn keepAddress(tools: *Tools, _: usize, _: ?usize) anyerror!void {
        const asked = try tools.pin_asked.getUntracked() orelse return;
        const ticket = asked.ticket orelse return;
        if (try tools.pin_where.publishedId() != ticket) return;
        var text: Str(160) = .{};
        {
            var guard = try (try tools.pin_where.value()).readUntracked();
            defer guard.deinit();
            const outcome = guard.value.* orelse return;
            switch (outcome) {
                .ok => |found| if (found.found) {
                    text = describe(&found.place);
                },
                .err => {},
            }
        }
        if (text.len == 0) return;
        var book = try tools.pins.getUntracked();
        const i = find(&book, asked.id) orelse return;
        const p = &book.list.items()[i];
        if (p.lat != asked.lat or p.lon != asked.lon or p.address.len != 0) return;
        p.address = text;
        try tools.pins.patch(book);
    }

    // ---- measuring ----

    /// Adds a point to the line, starting one if none is being measured.
    pub fn addPoint(tools: *Tools, at: ws.LatLon) !void {
        var m = try tools.measure.getUntracked();
        if (!m.on) {
            m = .{ .on = true };
            // Cards and measuring do not share clicks: measuring has them.
            try tools.app.select(null);
            try tools.app.world.close();
            try tools.closeCard();
        }
        if (m.len == max_points) return tools.tell(.points_full);
        m.points[m.len] = at;
        m.len += 1;
        try tools.measure.set(m);
    }

    /// Starts measuring with no point yet.
    pub fn startMeasure(tools: *Tools) !void {
        var m = try tools.measure.getUntracked();
        if (m.on) return;
        m = .{ .on = true };
        try tools.app.select(null);
        try tools.app.world.close();
        try tools.closeCard();
        try tools.measure.set(m);
    }

    pub fn movePoint(tools: *Tools, index: usize, to: ws.LatLon) !void {
        var m = try tools.measure.getUntracked();
        if (!m.on or index >= m.len) return;
        m.points[index] = to;
        try tools.measure.set(m);
    }

    pub fn removePoint(tools: *Tools, index: usize) !void {
        var m = try tools.measure.getUntracked();
        if (!m.on or index >= m.len) return;
        std.mem.copyForwards(ws.LatLon, m.points[index .. m.len - 1], m.points[index + 1 .. m.len]);
        m.len -= 1;
        try tools.measure.set(m);
    }

    /// Takes the last point back.
    pub fn undoPoint(tools: *Tools) !void {
        const m = try tools.measure.getUntracked();
        if (m.len != 0) try tools.removePoint(m.len - 1);
    }

    /// Takes every point away; measuring goes on.
    pub fn clearMeasure(tools: *Tools) !void {
        const m = try tools.measure.getUntracked();
        if (m.on and m.len != 0) try tools.measure.set(.{ .on = true });
    }

    /// Esc, or Done: the line goes and clicks mean what they did before.
    pub fn endMeasure(tools: *Tools) !void {
        if ((try tools.measure.getUntracked()).on) try tools.measure.set(.{});
    }

    // ---- what stops all of it ----

    /// Offline Only: nothing here is left asking by the time the switch is set.
    fn offlineChanged(tools: *Tools) anyerror!void {
        if (!try tools.app.prefs.offline_only.get()) return;
        try tools.dropMenuQuestion();
        try tools.dropPinQuestion();
    }

    /// The map a menu or a pin's card was opened from has closed.
    fn orphaned(tools: *Tools) anyerror!u8 {
        var gone: u8 = 0;
        if (try tools.menu.get()) |menu| {
            if (try tools.app.panes[menu.pane].get() == null) gone |= 1;
        }
        if (try tools.card.get()) |card| {
            if (try tools.app.panes[card.pane].get() == null) gone |= 2;
        }
        // What's Here was asked for a card. That card closed or gave way to another: nobody is waiting.
        if (try tools.menu_asked.get()) |asked| if (asked.visit) |visit| {
            const waiting = try tools.app.world.card.get();
            if (waiting == null or waiting.?.visit != visit) gone |= 4;
        };
        return gone;
    }

    fn closeOrphans(tools: *Tools, gone: u8, _: ?u8) anyerror!void {
        if (gone & 1 != 0) {
            try tools.menu.set(null);
            try tools.dropMenuQuestion();
        }
        if (gone & 2 != 0) try tools.closeCard();
        if (gone & 4 != 0) try tools.dropMenuQuestion();
    }

    /// All the pins at once, each with the number it has: those kept from the
    /// last run, or those here with the ones an imported guide brought.
    pub fn restore(tools: *Tools, kept: Pins) !void {
        try tools.pins.patch(kept);
    }
};

/// The words for what was found at a point: its name and where that is.
pub fn describe(place: *const Place) Str(160) {
    var out: Str(160) = .{};
    var buf: [400]u8 = undefined;
    const rest: []const u8 = if (place.address.len != 0) place.address.text() else place.where.text();
    // A street's name is already in its address.
    const named = place.name.len != 0 and std.mem.indexOf(u8, rest, place.name.text()) == null;
    const sep: []const u8 = if (named and rest.len != 0) ", " else "";
    out.set(std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ if (named) place.name.text() else "", sep, rest }) catch rest);
    return out;
}

/// What was found, set at the point that was clicked: the card is for that point.
fn at_point(found: Place, at: ws.LatLon) Place {
    var place = found;
    place.lat = at.lat;
    place.lon = at.lon;
    place.level = @max(place.level, 16);
    return place;
}

// ---------------------------------------------------------------------------

const t = std.testing;

test "a measured length reads in metres or feet when short and sets thousands apart" {
    var buf: [32]u8 = undefined;
    try t.expectEqualStrings("86 m", length(&buf, 86.2, .km));
    try t.expectEqualStrings("2.4 km", length(&buf, 2449, .km));
    try t.expectEqualStrings("15,613 km", length(&buf, 15_613_400, .km));
    try t.expectEqualStrings("283 ft", length(&buf, 86.2, .mi));
    try t.expectEqualStrings("13.8 mi", length(&buf, 22_240, .mi));
    try t.expectEqualStrings("9,701 mi", length(&buf, 15_613_000, .mi));
    try t.expectEqualStrings("0 m", length(&buf, 0, .km));
    try t.expectEqualStrings("1,000 km", length(&buf, 999_900, .km));
}

test "distances are true over the globe and across the date line" {
    const portland: ws.LatLon = .{ .lat = 45.5152, .lon = -122.6784 };
    const tokyo: ws.LatLon = .{ .lat = 35.6762, .lon = 139.6503 };
    const sydney: ws.LatLon = .{ .lat = -33.8688, .lon = 151.2093 };
    var m: Measure = .{ .on = true, .len = 3 };
    m.points[0] = portland;
    m.points[1] = tokyo;
    m.points[2] = sydney;
    try t.expectApproxEqAbs(15_613_000, m.total(), 25_000);
    try t.expectApproxEqAbs(7_790_000, m.leg(1), 25_000);
    try t.expectApproxEqAbs(22_240, between(.{ .lat = 0, .lon = 179.9 }, .{ .lat = 0, .lon = -179.9 }), 50);
    try t.expectEqual(0, (Measure{}).total());
}

test "the line bends as the globe does and crosses the date line the short way" {
    const portland: ws.LatLon = .{ .lat = 45.5152, .lon = -122.6784 };
    const tokyo: ws.LatLon = .{ .lat = 35.6762, .lon = 139.6503 };
    // Half way from Portland to Tokyo is far north of both, over the Aleutians.
    const half = along(portland, tokyo, 0.5);
    try t.expect(half.lat > 50 and half.lat < 56);
    try t.expect(@abs(half.lon) > 165);
    try t.expectApproxEqAbs(between(portland, half), between(half, tokyo), 1);
    // The ends are the ends.
    try t.expectApproxEqAbs(portland.lat, along(portland, tokyo, 0).lat, 1e-6);
    try t.expectApproxEqAbs(tokyo.lon, along(portland, tokyo, 1).lon, 1e-6);
    // Across the date line: the middle is on it, not at Greenwich.
    const mid = along(.{ .lat = 0, .lon = 179.9 }, .{ .lat = 0, .lon = -179.9 }, 0.5);
    try t.expectApproxEqAbs(180, @abs(mid.lon), 1e-6);
    // The same point twice is that point.
    try t.expectEqual(portland, along(portland, portland, 0.5));
}

test "the menu suits what was clicked, and says why an item cannot be used" {
    var buf: [max_items]Item = undefined;
    const has = struct {
        fn has(list: []const Item, command: Command) ?Item {
            for (list) |item| if (item.command == command) return item;
            return null;
        }
    }.has;
    const ground = items(.ground, false, false, &buf);
    for ([_]Command{ .directions_from, .directions_to, .drop_pin, .whats_here, .search_nearby, .measure, .copy_coordinates, .center }) |command| {
        try t.expect(has(ground, command).?.enabled());
    }
    try t.expectEqual(null, has(ground, .remove_pin));
    try t.expectEqual(null, has(ground, .open_details));
    // Groups run in order, so the lines between them fall in the same places.
    for (ground[1..], ground[0 .. ground.len - 1]) |item, before| try t.expect(item.group >= before.group);

    const on_pin = items(.{ .dropped = 3 }, false, false, &buf);
    try t.expect(has(on_pin, .remove_pin) != null and has(on_pin, .open_details) != null);
    try t.expectEqual(null, has(on_pin, .drop_pin));

    const on_place = items(.{ .portland = 0 }, false, false, &buf);
    try t.expectEqualStrings("Show Details", has(on_place, .open_details).?.label);

    const measuring = items(.ground, false, true, &buf);
    try t.expectEqualStrings("Add Measuring Point Here", has(measuring, .measure).?.label);
    try t.expect(has(measuring, .clear_measure) != null and has(measuring, .end_measure) != null);
    const on_point = items(.{ .point = 1 }, false, true, &buf);
    try t.expect(has(on_point, .remove_point) != null);
    try t.expectEqual(null, has(on_point, .measure));

    // Offline: what needs the services says so; the rest works.
    const off = items(.ground, true, false, &buf);
    // Directions too: naming an end asks nobody, and on the bundled map the route is worked out here.
    for ([_]Command{ .directions_from, .directions_to, .drop_pin, .measure, .copy_coordinates, .center }) |command| try t.expect(has(off, command).?.enabled());
    for ([_]Command{ .whats_here, .search_nearby }) |command| {
        const item = has(off, command).?;
        try t.expect(!item.enabled());
        try t.expect(item.reason.len != 0);
    }
}

const Rig = world_mod.TestRig;
const Fake = world_mod.TestFake;

test "a pin drops exactly where asked, opens its card and learns its address" {
    var rig: Rig = undefined;
    try rig.start();
    const tools = &rig.app.tools;
    const at: ws.LatLon = .{ .lat = 46.87123, .lon = -110.36456 };

    Fake.held.store(0b1, .seq_cst);
    const id = (try tools.drop(at)).?;
    const dropped = (try tools.pinById(id)).?;
    try t.expectEqual(at.lat, dropped.lat);
    try t.expectEqual(at.lon, dropped.lon);
    try t.expect(!dropped.saved);
    try t.expectEqualStrings("Dropped Pin", dropped.title());
    // The card is there at once, saying it is looking.
    try t.expectEqual(id, (try tools.card.get()).?.id);
    try rig.reached(1);
    try rig.host.turn();
    try t.expectEqual(.loading, std.meta.activeTag(try tools.pin_here.get()));
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expectEqualStrings("Near 46.87, -110.36 (call 0)", (try tools.pin_here.get()).ready.text());
    try t.expectEqualStrings("Dropped Pin", (try tools.pinById(id)).?.title());

    // A name is the user's and stays; saving keeps it.
    try tools.rename(id, "  Trailhead ");
    try tools.setNote(id, "gate closes at dusk");
    try tools.setSaved(id, true);
    const named = (try tools.pinById(id)).?;
    try t.expectEqualStrings("Trailhead", named.title());
    try t.expectEqualStrings("gate closes at dusk", named.note.text());
    try t.expect(named.saved);
    try rig.stop();
}

test "a late address never overwrites a moved pin or brings back a removed one" {
    var rig: Rig = undefined;
    try rig.start();
    const tools = &rig.app.tools;

    // Moved while its address was on the way: the answer was for the old spot.
    Fake.held.store(0b1, .seq_cst);
    const id = (try tools.drop(.{ .lat = 10, .lon = 20 })).?;
    try rig.reached(1);
    try tools.rename(id, "Mine");
    try tools.move(id, .{ .lat = 11, .lon = 21 });
    // The first question is called back; the second, for the new spot, waits its turn.
    for (0..5000) |_| {
        if (Fake.canceled.load(.seq_cst) == 1) break;
        try rig.host.turn();
        rig.host.ms(1);
    }
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    const moved = (try tools.pinById(id)).?;
    try t.expectEqual(11, moved.lat);
    try t.expectEqualStrings("Mine", moved.name.text());
    // Its address is the new spot's, asked for after the move.
    try t.expectEqualStrings("Near 11.00, 21.00 (call 1)", moved.address.text());
    try t.expectEqual(1, Fake.canceled.load(.seq_cst));

    // Removed while its address was on the way: it stays removed.
    Fake.reset();
    Fake.held.store(0b1, .seq_cst);
    const other = (try tools.drop(.{ .lat = 30, .lon = 40 })).?;
    try rig.reached(1);
    try tools.remove(other);
    try t.expectEqual(null, try tools.card.get());
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expectEqual(null, try tools.pinById(other));
    try t.expectEqual(.pin_removed, (try tools.toast.get()).?.kind);

    // Undo puts it back as it was, once.
    try tools.undo();
    const back = (try tools.pinById(other)).?;
    try t.expectEqual(30, back.lat);
    try tools.undo();
    try t.expectEqual(2, (try tools.pins.get()).list.len);
    try rig.stop();
}

test "one card at a time: a pin's card and a place's card close each other" {
    var rig: Rig = undefined;
    try rig.start();
    const tools = &rig.app.tools;
    const world = &rig.app.world;
    const id = (try tools.drop(.{ .lat = 1, .lon = 2 })).?;
    try rig.host.settle();
    try world.open(Place.fromCoordinates(3, 4));
    try t.expectEqual(null, try tools.card.get());
    try tools.openPin(id);
    try t.expectEqual(null, try world.card.get());
    try rig.app.select(0);
    try t.expectEqual(null, try tools.card.get());
    try tools.openPin(id);
    try t.expectEqual(null, try rig.app.browse.selected.get());
    try rig.host.settle();
    try rig.stop();
}

test "the menu is whole at once, acts on its own point, and its heading fills in" {
    var rig: Rig = undefined;
    try rig.start();
    const tools = &rig.app.tools;
    const at: ws.LatLon = .{ .lat = 30.26721, .lon = -97.74311 };

    Fake.held.store(0b1, .seq_cst);
    try tools.openMenu(0, at, 400, 300, .ground);
    try rig.reached(1);
    try rig.host.turn();
    try t.expectEqual(.loading, std.meta.activeTag(try tools.here.get()));
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expectEqualStrings("Near 30.27, -97.74 (call 0)", (try tools.here.get()).ready.text());

    // Drop Pin: at the point clicked, not where the address says the building is.
    try tools.act(.drop_pin);
    try t.expectEqual(null, try tools.menu.get());
    const book = try tools.pins.get();
    try t.expectEqual(at.lat, book.list.slice()[0].lat);
    try t.expectEqual(at.lon, book.list.slice()[0].lon);
    try rig.host.settle();

    // Closing the menu while it is still asking calls the question back.
    Fake.reset();
    Fake.held.store(0b1, .seq_cst);
    try tools.openMenu(0, at, 400, 300, .ground);
    try rig.reached(1);
    try tools.closeMenu();
    try rig.host.settle();
    try t.expectEqual(1, Fake.canceled.load(.seq_cst));
    try t.expectEqual(.none, std.meta.activeTag(try tools.here.get()));
    try rig.stop();
}

test "What's Here opens the point's card at once and names it when the answer comes" {
    var rig: Rig = undefined;
    try rig.start();
    const tools = &rig.app.tools;
    const world = &rig.app.world;
    const at: ws.LatLon = .{ .lat = 30.26721, .lon = -97.74311 };

    Fake.held.store(0b1, .seq_cst);
    try tools.openMenu(0, at, 400, 300, .ground);
    try rig.reached(1);
    try tools.act(.whats_here);
    const first = (try world.card.get()).?;
    try t.expectEqualStrings("Coordinates", first.place.kind.text());
    try t.expectEqual(at.lat, first.place.lat);
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    const named = (try world.card.get()).?;
    try t.expectEqualStrings("Near 30.27", named.place.name.text());
    // Still the point that was clicked.
    try t.expectEqual(at.lat, named.place.lat);
    try t.expectEqual(at.lon, named.place.lon);
    try t.expectEqual(first.visit, named.visit);

    // A card opened since is not the one the answer was for.
    Fake.reset();
    Fake.held.store(0b1, .seq_cst);
    try tools.openMenu(0, at, 400, 300, .ground);
    try rig.reached(1);
    try tools.act(.whats_here);
    try world.open(Place.fromCoordinates(1, 2));
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expectEqualStrings("Coordinates", (try world.card.get()).?.place.kind.text());
    try t.expectEqual(1, (try world.card.get()).?.place.lat);
    try rig.stop();
}

test "saved while still only a point: the save goes over to the place, one entry and one mark" {
    var rig: Rig = undefined;
    try rig.start();
    const tools = &rig.app.tools;
    const world = &rig.app.world;
    const at: ws.LatLon = .{ .lat = 30.26721, .lon = -97.74311 };

    // Through What's Here, and through a name clicked on the map.
    for ([_]bool{ false, true }) |by_name| {
        Fake.reset();
        Fake.held.store(0b1, .seq_cst);
        if (by_name) {
            var place: Place = .fromCoordinates(at.lat, at.lon);
            place.name.set("Near 30.27");
            try world.openNamed(place, false);
        } else {
            try tools.openMenu(0, at, 400, 300, .ground);
            try rig.reached(1);
            try tools.act(.whats_here);
        }
        try rig.reached(1);
        // Nothing is known to be missing while the answer is on its way, before the save and after.
        try t.expectEqual(.loading, std.meta.activeTag(try world.facts.get()));
        try t.expect(try world.toggleSaved());
        try t.expect(try world.card_saved.get());
        try t.expectEqual(.loading, std.meta.activeTag(try world.facts.get()));
        // The save's own number, taken while it is still a bare point.
        const own = (try world.book.get()).saved.slice()[0].id;
        try t.expect((try world.book.get()).saved.slice()[0].place.osm == null);
        Fake.release.store(true, .seq_cst);
        try rig.host.settle();
        const card = (try world.card.get()).?;
        try t.expect(card.place.osm != null);
        try t.expect(try world.card_saved.get());
        {
            const book = try world.book.get();
            try t.expectEqual(1, book.saved.len);
            // Found to be a known place since: which place it is has changed, which save it is has not.
            try t.expectEqual(own, book.saved.slice()[0].id);
            try t.expectEqual(card.place.id(), book.saved.slice()[0].place.id());
        }
        // The open card is the one mark; pressing Save again takes the place out.
        try t.expectEqual(1, (try world.pins.get()).len);
        try t.expect(try world.toggleSaved());
        try t.expectEqual(0, (try world.book.get()).saved.len);
        try world.close();
        try rig.host.settle();
    }

    // The place was in the book already: both stay as they are. Nothing the user
    // kept is taken away or folded into another on its own.
    Fake.reset();
    Fake.held.store(0b1, .seq_cst);
    var known: Place = .{ .lat = at.lat, .lon = at.lon, .osm = .{ .type = .way, .id = 700 } };
    known.name.set("Near 30.27");
    try world.open(known);
    try rig.reached(1);
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expect(try world.toggleSaved());
    try world.close();
    Fake.reset();
    Fake.held.store(0b1, .seq_cst);
    try tools.openMenu(0, at, 400, 300, .ground);
    try rig.reached(1);
    try tools.act(.whats_here);
    try t.expect(try world.toggleSaved());
    try t.expectEqual(2, (try world.book.get()).saved.len);
    Fake.release.store(true, .seq_cst);
    try rig.host.settle();
    try t.expectEqual(2, (try world.book.get()).saved.len);
    try t.expect(try world.card_saved.get());
    // The point's own save is still the point, with the number it was given.
    {
        const book = try world.book.get();
        try t.expect(book.saved.slice()[0].place.osm != null);
        try t.expect(book.saved.slice()[1].place.osm == null);
        try t.expect(book.saved.slice()[1].id > book.saved.slice()[0].id);
        try world.unsave(book.saved.slice()[1].place.id());
    }
    try world.close();
    try rig.host.settle();

    // A bookmark of the bare point from an earlier visit is nobody's to move:
    // looked at again and named, with nothing pressed, it stays, beside the place's own.
    for ([_]bool{ false, true }) |by_name| {
        const spot: Place = .fromCoordinates(at.lat + 1, at.lon);
        try world.open(spot);
        try t.expect(try world.toggleSaved());
        try world.close();
        try rig.host.settle();
        const before = (try world.book.get()).saved.len;
        Fake.reset();
        Fake.held.store(0b1, .seq_cst);
        if (by_name) {
            var place = spot;
            place.name.set("Near 31.27");
            try world.openNamed(place, false);
        } else {
            try tools.openMenu(0, .{ .lat = spot.lat, .lon = spot.lon }, 400, 300, .ground);
            try rig.reached(1);
            try tools.act(.whats_here);
        }
        try rig.reached(1);
        try t.expect(try world.card_saved.get());
        Fake.release.store(true, .seq_cst);
        try rig.host.settle();
        try t.expect((try world.card.get()).?.place.osm != null);
        const book = try world.book.get();
        try t.expectEqual(before, book.saved.len);
        const kept = for (book.saved.slice()) |entry| {
            if (entry.place.id() == spot.id()) break entry.place.osm == null;
        } else false;
        try t.expect(kept);
        // Cleared away for the next way in.
        try world.close();
        try world.unsave(spot.id());
        try rig.host.settle();
    }
    try rig.stop();
}

test "What's Here is called back when the card it was for closes, gives way, or loses its map" {
    var rig: Rig = undefined;
    try rig.start();
    const tools = &rig.app.tools;
    const world = &rig.app.world;
    const at: ws.LatLon = .{ .lat = 30.26721, .lon = -97.74311 };
    var compare: state.Pane = undefined;

    for ([_]enum { closed, replaced, map_closed }{ .closed, .replaced, .map_closed }) |how| {
        Fake.reset();
        Fake.held.store(0b1, .seq_cst);
        if (how == .map_closed) {
            try compare.init(&rig.app, 1, state.App.home);
            try rig.app.activate(1);
        }
        try tools.openMenu(if (how == .map_closed) 1 else 0, at, 400, 300, .ground);
        try rig.reached(1);
        try tools.act(.whats_here);
        try rig.host.turn();
        try t.expect(try tools.menu_where.pending());
        switch (how) {
            .closed => try world.close(),
            .replaced => try world.open(Place.fromCoordinates(1, 2)),
            .map_closed => compare.deinit(),
        }
        for (0..5000) |_| {
            if (Fake.canceled.load(.seq_cst) == 1) break;
            try rig.host.turn();
            rig.host.ms(1);
        }
        try t.expectEqual(1, Fake.canceled.load(.seq_cst));
        try rig.host.settle();
        try t.expect(!try tools.menu_where.pending());
        try t.expectEqual(null, try tools.menu_asked.get());
        if (how == .replaced) try t.expectEqual(1, (try world.card.get()).?.place.lat);
        try world.close();
        try rig.host.settle();
    }
    try rig.stop();
}

test "the menu sets Home and Work from bare ground, a pin and a place, and a kept pin is not removed at one press" {
    var buf: [max_items]Item = undefined;
    for ([_]Target{ .ground, .{ .dropped = 1 }, .{ .portland = 0 } }) |target| {
        const list = items(target, true, true, &buf);
        try t.expectEqual(.set_home, list[list.len - 2].command);
        try t.expectEqual(.set_work, list[list.len - 1].command);
        try t.expect(list[list.len - 1].enabled());
    }
    for (items(.{ .point = 0 }, false, true, &buf)) |item| try t.expect(item.command != .set_home and item.command != .set_work);

    var rig: Rig = undefined;
    try rig.start();
    const tools = &rig.app.tools;
    const all = &rig.app.guides;
    try rig.app.prefs.offline_only.set(true);
    // Bare ground: Home is that very point, kept without a star.
    try tools.openMenu(0, .{ .lat = 5, .lon = 6 }, 10, 10, .ground);
    try tools.act(.set_home);
    const home = (try all.at(.home)).?;
    try t.expectEqual(.save, home.kind);
    const there = (try all.shown(home)).?;
    try t.expectEqual(5, there.lat);
    try t.expectEqual(6, there.lon);
    try t.expect(!(try rig.app.world.keptById(home.id)).?.starred);
    try t.expectEqual(null, try tools.menu.getUntracked());

    // A pin: Work is the pin itself, which is saved by it.
    const pin = (try tools.drop(.{ .lat = 7, .lon = 8 })).?;
    try tools.openMenu(0, .{ .lat = 7, .lon = 8 }, 10, 10, .{ .dropped = pin });
    try tools.act(.set_work);
    try t.expect((try all.at(.work)).?.eql(.{ .kind = .pin, .id = pin }));
    try t.expect((try tools.pinById(pin)).?.saved);

    // Removing it asks first, on its card, and only the second press removes.
    try tools.openMenu(0, .{ .lat = 7, .lon = 8 }, 10, 10, .{ .dropped = pin });
    try tools.act(.remove_pin);
    try t.expect((try tools.pinById(pin)) != null);
    try t.expect((try tools.card.getUntracked()).?.confirm);
    try t.expect((try all.at(.work)) != null);
    try tools.askRemove(pin);
    try t.expectEqual(null, try tools.pinById(pin));
    try t.expectEqual(null, try all.at(.work));
    // Taken back: the pin and its place as Work together.
    try tools.undo();
    try t.expect((try all.at(.work)).?.eql(.{ .kind = .pin, .id = pin }));

    // A pin nothing points at goes at one press.
    const loose = (try tools.drop(.{ .lat = 1, .lon = 1 })).?;
    try tools.askRemove(loose);
    try t.expectEqual(null, try tools.pinById(loose));
    try rig.stop();
}

test "offline: pins, measuring and centring work, and nothing is asked" {
    var rig: Rig = undefined;
    try rig.start();
    const tools = &rig.app.tools;
    try rig.app.prefs.offline_only.set(true);
    try tools.openMenu(0, .{ .lat = 5, .lon = 6 }, 10, 10, .ground);
    try t.expectEqual(.offline, std.meta.activeTag(try tools.here.get()));
    try tools.act(.drop_pin);
    try t.expectEqual(.offline, std.meta.activeTag(try tools.pin_here.get()));
    try tools.openMenu(0, .{ .lat = 5, .lon = 6 }, 10, 10, .ground);
    try tools.act(.measure);
    try tools.openMenu(0, .{ .lat = 5, .lon = 7 }, 10, 10, .ground);
    try tools.act(.measure);
    try t.expectEqual(2, (try tools.measure.get()).len);
    try tools.openMenu(0, .{ .lat = 5, .lon = 6 }, 10, 10, .ground);
    try tools.act(.center);
    try t.expectEqual(5, (try rig.app.camera.jump.get()).?.lat);
    try rig.host.settle();
    try t.expectEqual(0, Fake.calls.load(.seq_cst));

    // Going offline calls back what was being asked.
    try rig.app.prefs.offline_only.set(false);
    Fake.held.store(0b11, .seq_cst);
    try tools.openMenu(0, .{ .lat = 8, .lon = 9 }, 10, 10, .ground);
    _ = try tools.drop(.{ .lat = 8, .lon = 9 });
    try rig.reached(2);
    try rig.app.prefs.offline_only.set(true);
    try t.expect(tools.menu_ticket == null and tools.pin_ticket == null);
    try rig.host.settle();
    try t.expectEqual(2, Fake.canceled.load(.seq_cst));
    try rig.stop();
}

test "measuring: points are added, moved, undone and cleared, and it takes the clicks from cards" {
    var rig: Rig = undefined;
    try rig.start();
    const tools = &rig.app.tools;
    try rig.app.world.open(Place.fromCoordinates(1, 2));
    try tools.addPoint(.{ .lat = 0, .lon = 179.9 });
    try t.expectEqual(null, try rig.app.world.card.get());
    try tools.addPoint(.{ .lat = 0, .lon = -179.9 });
    try tools.addPoint(.{ .lat = 1, .lon = -179.9 });
    var m = try tools.measure.get();
    try t.expect(m.on);
    try t.expectEqual(3, m.len);
    try t.expectApproxEqAbs(22_240, m.leg(1), 50);
    try tools.movePoint(2, .{ .lat = 0, .lon = -179.8 });
    try t.expectApproxEqAbs(33_360, (try tools.measure.get()).total(), 80);
    try tools.undoPoint();
    try t.expectEqual(2, (try tools.measure.get()).len);
    try tools.removePoint(0);
    m = try tools.measure.get();
    try t.expectEqual(1, m.len);
    try t.expectEqual(-179.9, m.points[0].lon);
    try tools.clearMeasure();
    m = try tools.measure.get();
    try t.expect(m.on and m.len == 0);
    try tools.endMeasure();
    try t.expect(!(try tools.measure.get()).on);
    try rig.host.settle();
    try rig.stop();
}

test "a menu and a pin's card do not outlive the map they were opened from" {
    var rig: Rig = undefined;
    try rig.start();
    const tools = &rig.app.tools;
    var compare: state.Pane = undefined;
    try compare.init(&rig.app, 1, state.App.home);
    try rig.app.activate(1);
    _ = try tools.drop(.{ .lat = 1, .lon = 2 });
    try tools.openMenu(1, .{ .lat = 1, .lon = 2 }, 10, 10, .ground);
    try rig.host.settle();
    compare.deinit();
    try rig.host.settle();
    try t.expectEqual(null, try tools.menu.get());
    try t.expectEqual(null, try tools.card.get());
    // The pin itself is on the planet, not on that map: it stays.
    try t.expectEqual(1, (try tools.pins.get()).list.len);
    try rig.stop();
}
