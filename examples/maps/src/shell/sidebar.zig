//! Connects the sidebar's typed view to the map's browse and search state.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const zui = @import("zui_rt");
const native = @import("z_kit").native;
const sidebar = @import("shell/Sidebar.zui");
const PlaceRow = @import("shell/PlaceRow.zui");
const WorldRow = @import("shell/WorldRow.zui");
const guides_ui = @import("../guides/guides_ui.zig");
const hours = @import("../portland/hours.zig");
const jump = @import("../places/jump.zig");
const mapdata = @import("../portland/mapdata.zig");
const place_card = @import("../portland/place_card.zig");
const render = @import("../portland/render.zig");
const browse = @import("../portland/browse.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const world = @import("../places/world.zig");
const prefs = @import("../prefs.zig");
const place_search = @import("../portland/search.zig");
const point_tools = @import("../points/tools.zig");
const Bridge = @import("../bridge.zig").Bridge;
const embed = @import("../zui_embed.zig");
const App = state.App;
const Category = mapdata.Category;
const PlaceIndex = mapdata.PlaceIndex;

fn categories(comptime prefix: [:0]const u8) [Category.count][:0]const u8 {
    var names: [Category.count][:0]const u8 = undefined;
    for (std.enums.values(Category), 0..) |category, i| names[i] = prefix ++ @tagName(category);
    return names;
}

const badges = categories("sidebar-badge-");
const dots = categories("sidebar-dot-");
const chips = blk: {
    var result: [Category.count]sidebar.Chip = undefined;
    for (std.enums.values(Category), 0..) |category, i| result[i] = .{
        .id = @intCast(i),
        .name = category.label(),
        .badge = badges[i],
        .tip = "Show only " ++ category.label() ++ " (pick several to combine)",
    };
    break :blk result;
};

pub const Sidebar = struct {
    pub const width = 312;
    pub const CloseCard = struct {
        ctx: *anyopaque,
        call: *const fn (*anyopaque) bool,
    };

    app: *App,
    close_card: CloseCard,
    root: *c.GtkWidget,
    arena: std.heap.ArenaAllocator,
    embedded: embed.Embedded = .{},
    owner: ?g.Owner = null,
    search_text: g.RwSignal(sidebar.Text) = undefined,
    rows: []PlaceRow.Place = &.{},
    alphabetical: []PlaceIndex = &.{},
    row_visibility: []g.RwSignal(bool) = &.{},
    shown: mapdata.PlaceSet = .empty,
    hours_rows: []PlaceRow.Status = &.{},
    jump_rows: [jump.max_hits]sidebar.Line = undefined,
    street_rows: [place_search.max_streets]sidebar.Line = undefined,
    recent_rows: [world.max_recents]sidebar.Line = undefined,
    result_rows: [world.max_results]WorldRow.Entry = undefined,
    saved_rows: [world.max_saved + point_tools.max_pins]WorldRow.Entry = undefined,
    guides: guides_ui.Panel = undefined,
    street_timer: c.guint = 0,

    pub fn build(self: *Sidebar, gpa: std.mem.Allocator, app: *App, close_card: CloseCard) !void {
        self.* = .{
            .app = app,
            .close_card = close_card,
            .arena = .init(gpa),
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
        };
        self.guides = .{ .app = app, .root = self.root, .doc = &self.embedded.doc };
        ui.addClass(self.root, "sidebar");
        c.gtk_widget_set_size_request(self.root, width, -1);
    }

    pub fn watch(self: *Sidebar) !void {
        const owner = try self.app.owner.child();
        self.owner = owner;
        errdefer self.stop();
        try self.preparePlaces(owner);
        self.search_text = try .new(owner, @splat(0));
        const model = &self.app.browse;
        const w = &self.app.world;
        const surfaces = self.surfaceBindings();
        const root = try self.embedded.openWithSurfaces(owner, Bridge.fromWorker(self.app.worker), sidebar, .{
            .spots = try guides_ui.Spots.props(owner, self.app),
            .guides = try self.guides.props(owner),
            .search = self.search_text.split()[0],
            .chips = &chips,
            .header = try .new(owner, self.app, header),
            .summary = try .new(owner, self.app, summary),
            .order = try .new(owner, self, order),
            .places = self.rows,
            .statuses = try .newWithCompare(owner, self, showHours, neverEqual([]const PlaceRow.Status)),
            .origin = try .new(owner, self.app, origin),
            .selected = model.selected.split()[0],
            .hovered = try .new(owner, model.hovered, hoverId),
            .hover_place = try .init(owner, .{self}, hoverPlace),
            .saved = model.saved.split()[0],
            .jumps = try .newWithCompare(owner, self, jumps, neverEqual([]const sidebar.Line)),
            .streets = try .newWithCompare(owner, self, streets, neverEqual([]const sidebar.Line)),
            .recent_rows = try .newWithCompare(owner, self, recentRows, neverEqual([]const sidebar.Line)),
            .world_status = try .new(owner, self.app, worldStatus),
            .world_rows = try .newWithCompare(owner, self, worldRows, neverEqual([]const WorldRow.Entry)),
            .world_saved = try .newWithCompare(owner, self, worldSaved, neverEqual([]const WorldRow.Entry)),
            .world_cursor = w.cursor.split()[0],
            .action = try zui.Callback(sidebar.Action).init(owner, .{self}, act),
            .open_place = try zui.Callback(u16).init(owner, .{self}, openPlace),
            .open_world = try zui.Callback(WorldRow.Target).init(owner, .{self}, openWorld),
        }, &surfaces);
        ui.append(self.root, root);
        _ = try g.RenderEffect.new(owner, self, showMembership);
        _ = try g.watch(owner, self, filterOf, scrollToTop, false);
        _ = try g.watch(owner, self, selectedRow, revealSelection, true);
        try self.guides.watch(self.embedded.owner);
    }

    pub fn stop(self: *Sidebar) void {
        if (self.street_timer != 0) _ = c.g_source_remove(self.street_timer);
        self.street_timer = 0;
        self.guides.deinit();
        self.embedded.close();
        if (self.owner) |owner| owner.deinit();
        self.owner = null;
    }

    pub fn deinit(self: *Sidebar, _: std.mem.Allocator) void {
        self.stop();
        self.arena.deinit();
    }

    pub fn focusSearch(self: *Sidebar) void {
        if (self.embedded.host == null) return;
        ui.report(self.reveal("sidebar-search", .focus));
        ui.report(self.embedded.doc.commitPending());
    }

    pub fn clearSearch(self: *Sidebar) void {
        ui.report(self.setSearch(""));
    }

    fn setSearch(self: *Sidebar, raw: []const u8) !void {
        try self.search_text.set(copyText(sidebar.Text, raw));
        try self.typed(raw);
    }

    fn typed(self: *Sidebar, raw: []const u8) !void {
        try self.app.browse.query.set(.from(raw));
        try self.app.world.typed(raw);
    }

    fn reveal(self: *Sidebar, id: []const u8, command: native.sdk.Command) !void {
        const doc = &self.embedded.doc;
        if (doc.getElementById(id)) |node| try doc.perform(node, command);
    }

    const Filter = struct { query: browse.Query, categories: mapdata.CategorySet, mode: browse.ListMode };

    fn filterOf(self: *Sidebar) !Filter {
        const model = &self.app.browse;
        return .{ .query = try model.query.get(), .categories = try model.categories.get(), .mode = try model.list_mode.get() };
    }

    fn scrollToTop(self: *Sidebar, _: Filter, _: ?Filter) !void {
        try self.reveal("sidebar-list-top", .scroll_into_view);
    }

    fn selectedRow(self: *Sidebar) !?PlaceIndex {
        const model = &self.app.browse;
        const index = try model.selected.get() orelse return null;
        return if ((try model.listed.get()).isSet(index)) index else null;
    }

    fn revealSelection(self: *Sidebar, current: ?PlaceIndex, _: ?(?PlaceIndex)) !void {
        if (current) |index| try self.reveal(self.rows[index].node_id, .scroll_into_view);
    }

    fn preparePlaces(self: *Sidebar, owner: g.Owner) !void {
        const a = self.arena.allocator();
        const places = self.app.map.places;
        self.rows = try a.alloc(PlaceRow.Place, places.len);
        self.alphabetical = try a.alloc(PlaceIndex, places.len);
        self.hours_rows = try a.alloc(PlaceRow.Status, places.len);
        self.row_visibility = try a.alloc(g.RwSignal(bool), places.len);
        self.shown = try self.app.browse.listed.getUntracked();
        for (places, self.rows, self.alphabetical, self.row_visibility, 0..) |place, *row, *alphabetical, *visible, i| {
            visible.* = try .new(owner, self.shown.isSet(i));
            alphabetical.* = @intCast(i);
            var kind: [200]u8 = undefined;
            row.* = .{
                .id = @intCast(i),
                .node_id = try std.fmt.allocPrint(a, "sidebar-place-{d}", .{i}),
                .name = if (place.branch.len == 0) place.name else try std.fmt.allocPrint(a, "{s} \u{2014} {s}", .{ place.name, place.branch }),
                .kind = try a.dupe(u8, place_card.kindLine(&kind, place, false)),
                .street = place.street,
                .dot = dots[@backingInt(place.category)],
                .at = .{ .x = place.at.x, .y = place.at.y },
                .visible = visible.split()[0],
            };
        }
        std.mem.sort(PlaceIndex, self.alphabetical, places, struct {
            fn less(all: []const mapdata.Place, x: PlaceIndex, y: PlaceIndex) bool {
                return std.ascii.lessThanIgnoreCase(all[x].name, all[y].name);
            }
        }.less);
    }

    fn order(self: *Sidebar) !sidebar.Order {
        const model = &self.app.browse;
        var result: sidebar.Order = .{ .len = @intCast(self.alphabetical.len) };
        @memcpy(result.entries[0..result.len], self.alphabetical);
        if (try model.anchor.get()) |anchor| {
            const Sort = struct {
                rows: []const PlaceRow.Place,
                from: PlaceRow.Point,
                fn less(ctx: @This(), a: PlaceIndex, b: PlaceIndex) bool {
                    return ctx.distance(a) < ctx.distance(b);
                }
                fn distance(ctx: @This(), id: PlaceIndex) f32 {
                    const point = ctx.rows[id].at;
                    const x = point.x - ctx.from.x;
                    const y = point.y - ctx.from.y;
                    return x * x + y * y;
                }
            };
            std.mem.sort(PlaceIndex, result.entries[0..result.len], Sort{ .rows = self.rows, .from = self.rows[anchor].at }, Sort.less);
        }
        return result;
    }

    /// Match the retained GTK list: panning toggles only the membership delta.
    /// The keyed order changes only when the distance anchor changes.
    fn showMembership(self: *Sidebar) !void {
        const model = &self.app.browse;
        const listed = try model.listed.get();
        const visible = try self.placeListVisible();
        // The list and its ancestors can hide while the pointer is over a retained row.
        if (try model.row_hover.getUntracked()) |id| {
            if (!visible or !listed.isSet(id)) try model.hoverRow(null);
        }
        var delta = listed.xorWith(self.shown).iterator(.{});
        while (delta.next()) |id| try self.row_visibility[id].set(listed.isSet(id));
        self.shown = listed;
    }

    fn placeListVisible(self: *Sidebar) !bool {
        return try self.app.layout.sidebarOn() and try self.app.browse.list_mode.get() != .guides;
    }

    fn hoverId(hovered: g.Memo(?PlaceIndex)) !?PlaceIndex {
        return hovered.get();
    }

    fn hoverPlace(ctx: struct { *Sidebar }, event: PlaceRow.Hover) !void {
        const self = ctx[0];
        const model = &self.app.browse;
        switch (event) {
            .enter => |id| {
                if (try self.placeListVisible() and (try model.listed.getUntracked()).isSet(id)) try model.hoverRow(id);
            },
            .leave => |id| {
                // A deferred leave or a retired row may follow a new row's enter.
                if (try model.row_hover.getUntracked() == id) try model.hoverRow(null);
            },
        }
    }

    fn origin(app: *App) !?PlaceRow.Origin {
        const index = try app.browse.anchor.get() orelse return null;
        const at = app.map.places[index].at;
        return .{ .id = index, .at = .{ .x = at.x, .y = at.y } };
    }

    fn showHours(self: *Sidebar) ![]const PlaceRow.Status {
        const now = try self.app.browse.now.get();
        for (self.app.map.places, self.hours_rows) |place, *row| {
            var buf: [64]u8 = undefined;
            const status = if (now) |moment| hours.describe(&buf, place.hours, moment) else null;
            row.* = if (status) |line| .{ .text = copyText([64:0]u8, line.text), .open = line.open } else .{};
        }
        return self.hours_rows;
    }

    fn header(app: *App) !sidebar.Header {
        const model = &app.browse;
        const selected = try model.categories.get();
        var mask: u8 = 0;
        for (std.enums.values(Category)) |category| {
            if (selected.contains(category)) mask |= @as(u8, 1) << @as(u3, @intCast(@backingInt(category)));
        }
        return .{
            .mode = switch (try model.list_mode.get()) {
                inline else => |mode| @field(sidebar.Mode, @tagName(mode)),
            },
            .chips = mask,
            .typing = (try model.query.get()).len != 0,
        };
    }

    fn jumps(self: *Sidebar) ![]const sidebar.Line {
        var text: [64]u8 = undefined;
        var storage: [jump.max_hits]jump.Hit = undefined;
        const hits = try jumpHits(self.app, &text, &storage, true);
        for (hits, self.jump_rows[0..hits.len], 0..) |hit, *row, i| {
            row.* = .{ .id = i, .name = copyText(sidebar.Text, hit.title), .note = copyText(sidebar.Text, hit.note) };
        }
        return self.jump_rows[0..hits.len];
    }

    fn jumpHits(app: *App, buf: *[64]u8, rows: *[jump.max_hits]jump.Hit, tracked: bool) ![]const jump.Hit {
        const query = if (tracked) try app.browse.query.get() else try app.browse.query.getUntracked();
        const status = if (tracked) try app.world.status.get() else try app.world.status.getUntracked();
        if (status == .ok and jump.coordinates(std.mem.trim(u8, query.text(), " \t")) == null) return &.{};
        return jump.find(query.text(), buf, rows);
    }

    fn streets(self: *Sidebar) ![]const sidebar.Line {
        const model = &self.app.browse;
        if (try model.list_mode.get() != .in_view) return &.{};
        const found = try model.streets.get();
        for (found.slice(), self.street_rows[0..found.len]) |street, *row| {
            row.* = .{ .id = street.line, .name = copyText(sidebar.Text, self.app.map.lines[street.line].name) };
        }
        return self.street_rows[0..found.len];
    }

    fn goJump(self: *Sidebar, index: usize) !bool {
        var buf: [64]u8 = undefined;
        var storage: [jump.max_hits]jump.Hit = undefined;
        const hits = try jumpHits(self.app, &buf, &storage, false);
        if (index >= hits.len) return false;
        const hit = hits[index];
        const query = try self.app.browse.query.getUntracked();
        if (jump.coordinates(std.mem.trim(u8, query.text(), " \t")) != null) {
            try self.app.world.visit(.fromCoordinates(hit.at.lat, hit.at.lon));
        } else try self.app.camera.jumpTo(hit.at.lat, hit.at.lon, hit.level);
        try self.setSearch("");
        return true;
    }

    fn again(self: *Sidebar, index: usize) !void {
        const book = try self.app.world.book.getUntracked();
        if (index >= book.recents.len) return;
        try self.setSearch(book.recents.slice()[index].text());
        try self.app.world.ask();
    }

    fn searchKey(self: *Sidebar, event: native.Event) !void {
        const w = &self.app.world;
        switch (event.data.keydown.key) {
            .up, .down => |key| {
                if (try w.listing.getUntracked() == .none) return;
                event.preventDefault();
                try w.step(if (key == .down) 1 else -1);
            },
            .escape => {
                if (self.close_card.call(self.close_card.ctx)) {
                    event.preventDefault();
                    return;
                }
                const field = self.embedded.doc.getElementById("sidebar-search") orelse return;
                const value = (try self.embedded.doc.getAttribute(field, .value)) orelse "";
                if (value.len == 0) return;
                event.preventDefault();
                try self.setSearch("");
            },
            .enter => {
                event.preventDefault();
                if (try w.cursor.getUntracked()) |index| switch (try w.listing.getUntracked()) {
                    .results => return w.choose(index),
                    .recents => return self.again(index),
                    .none => {},
                };
                if (!try self.goJump(0)) try w.ask();
            },
            else => {},
        }
    }

    fn act(ctx: struct { *Sidebar }, action: sidebar.Action) !void {
        const self = ctx[0];
        const app = self.app;
        const w = &app.world;
        switch (action) {
            .input => |raw| try self.typed(raw),
            .key => |event| try self.searchKey(event),
            .focus => |focused| try w.focused.set(focused),
            .chip => |chip| try app.browse.setCategory(@fromBackingInt(@intCast(chip.id)), chip.checked),
            .mode => |mode| try app.browse.list_mode.set(switch (mode) {
                inline else => |tag| @field(browse.ListMode, @tagName(tag)),
            }),
            .jump => |index| _ = try self.goJump(index),
            .street => |line| {
                const found = try app.browse.streets.getUntracked();
                for (found.slice()) |street| if (street.line == line) {
                    try app.showStreet(street);
                    if (self.street_timer != 0) _ = c.g_source_remove(self.street_timer);
                    self.street_timer = c.g_timeout_add(6000, onStreetShown, self);
                    break;
                };
            },
            .retry => try w.askAgain(),
            .search_here => try w.askHere(),
            .frame_all => try w.frameAll(),
            .recent => |index| try self.again(index),
            .forget => |index| try w.forget(index),
            .forget_all => try w.forgetAll(),
        }
    }

    fn openPlace(ctx: struct { *Sidebar }, index: PlaceIndex) !void {
        try ctx[0].app.showOnMap(index);
    }

    fn openWorld(ctx: struct { *Sidebar }, target: WorldRow.Target) !void {
        const app = ctx[0].app;
        switch (target) {
            .result => |index| try app.world.choose(index),
            .saved => |id| {
                var saved = try app.world.book.field(.saved).readUntracked();
                const place = for (saved.value.slice()) |entry| {
                    if (entry.id == id) break entry.place;
                } else null;
                saved.deinit();
                if (place) |value| try app.world.visit(value);
            },
            .pin => |id| {
                const pin = try app.tools.pinById(id) orelse return;
                try app.tools.openPin(id);
                try app.camera.jumpTo(pin.lat, pin.lon, 16);
            },
        }
    }

    fn onStreetShown(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Sidebar = @ptrCast(@alignCast(data.?));
        self.street_timer = 0;
        ui.report(self.app.browse.marked_street.set(null));
        return 0;
    }

    fn summary(app: *App) !sidebar.Summary {
        const n = (try app.browse.listed.get()).count();
        const mode = try app.browse.list_mode.get();
        const query = try app.browse.query.get();
        const noun: []const u8 = if (n == 1) "place" else "places";
        const searching = mode != .saved and try app.browse.searching.get();
        // Saved places around the world are listed above, by the world panel.
        var elsewhere: usize = 0;
        if (mode == .saved) {
            // Only the starred ones: a place kept for a guide alone is not under Saved.
            var book = try app.world.book.field(.saved).read();
            defer book.deinit();
            for (book.value.slice()) |*entry| elsewhere += @intFromBool(entry.starred);
        }
        if (mode == .saved) {
            var pins = try app.tools.pins.read();
            defer pins.deinit();
            for (pins.value.list.slice()) |*pin| elsewhere += @intFromBool(pin.saved);
        }
        const world_status = try app.world.status.get();
        var result: sidebar.Summary = .{
            .listed = @intCast(n),
            .empty = false,
            .searching = searching,
        };
        if (try app.browse.anchor.get()) |index| {
            format(&result.sort, "Nearest first · straight line from {s}", .{app.map.places[index].name});
        } else result.sort = copyText(sidebar.Text, "A to Z");
        if (mode == .saved) {
            if (elsewhere != 0) format(&result.count, "{d} saved in Portland", .{n}) else format(&result.count, "{d} saved {s}", .{ n, noun });
        } else if (query.len != 0) {
            const here = (try app.browse.in_view.get()).count();
            // While the answer is on its way the old list stays, marked as such.
            // Portland's own places, listed while the map shows somewhere else, say where they are.
            if (searching) result.count = copyText(sidebar.Text, "Searching\u{2026}") else if (try app.world.away.get()) format(&result.count, "In downtown Portland \u{00B7} {d} {s}", .{ n, if (n == 1) "result" else "results" }) else format(&result.count, "{d} {s} \u{00B7} {d} on the map", .{ n, if (n == 1) "result" else "results", here });
        } else {
            const here = (try app.browse.in_view.get()).count();
            if (here > n) {
                format(&result.count, "Top {d} of {d} places on the map", .{ n, here });
            } else format(&result.count, "{d} {s} on the map", .{ n, noun });
        }
        // With places of the world listed above, an empty Portland list needs no page of its own.
        // The same when the world panel is already saying how the search went.
        const world_listed = elsewhere != 0 or switch (world_status) {
            .ok, .waiting, .unsent, .empty, .limited, .slow, .failed => true,
            .idle, .coordinates, .offline => false,
        };
        result.empty = n == 0 and !world_listed;
        if (!result.empty) return result;
        if (searching) {
            result.title = copyText(sidebar.Text, "Searching\u{2026}");
            result.hint = copyText(sidebar.Text, "");
        } else if (mode != .saved and try app.browse.search_failed.get()) {
            result.title = copyText(sidebar.Text, "The search did not finish");
            result.hint = copyText(sidebar.Text, "Change the text to search again.");
        } else if (mode != .saved and (try app.browse.streets.get()).len != 0) {
            format(&result.title, "No places match \u{201C}{s}\u{201D}", .{query.text()});
            result.hint = copyText(sidebar.Text, "Streets with that name are listed above.");
        } else if ((try app.browse.matching.get()).count() == 0) {
            var jump_buf: [64]u8 = undefined;
            var jump_hits: [jump.max_hits]jump.Hit = undefined;
            const cities = jump.find(query.text(), &jump_buf, &jump_hits);
            if (cities.len != 0) {
                result.title = copyText(sidebar.Text, "No places with that name");
                format(&result.hint, "Press Enter to go to {s}.", .{cities[0].title});
            } else if (query.len != 0) {
                format(&result.title, "Nothing matches \u{201C}{s}\u{201D}", .{query.text()});
                result.hint = copyText(sidebar.Text, "Try a name, a street, or a word like \u{201C}pizza\u{201D} or \u{201C}outdoor\u{201D}.");
            } else {
                result.title = copyText(sidebar.Text, "No places in these categories");
                result.hint = copyText(sidebar.Text, "Switch a category off to see more.");
            }
        } else if (mode == .saved) {
            result.title = copyText(sidebar.Text, if (query.len != 0) "No saved places match" else "No saved places yet");
            result.hint = copyText(sidebar.Text, if (query.len != 0) "Clear the search to see everything you saved." else "Open a place and choose Save to keep it here.");
        } else {
            // Listed places come from the map that ships with the app, which is downtown Portland.
            const pane = try app.panes[try app.active_pane.get()].get() orelse try app.panes[0].get();
            const near = if (pane) |view| (try view.camera.get()).viewport(try view.size.get()).overlaps(app.map.bounds) else true;
            const close = if (pane) |view| state.Pane.pinsVisible(app.map.world, try view.camera.get()) else true;
            if (near and close) {
                result.title = copyText(sidebar.Text, "Nothing here in this part of the map");
                result.hint = copyText(sidebar.Text, "Zoom out or move the map to see more.");
            } else if (near) {
                result.title = copyText(sidebar.Text, "Zoom in on Portland to list places");
                result.hint = copyText(sidebar.Text, "Places to browse and save are in downtown Portland. They are listed once their pins are on the map.");
            } else {
                result.title = copyText(sidebar.Text, "Search for a place anywhere");
                result.hint = copyText(sidebar.Text, "Type a name, an address or coordinates above. Directions work anywhere: right-click the map, or open a place. Browsing by category and opening hours are for downtown Portland for now.");
            }
        }
        return result;
    }

    fn worldStatus(app: *App) !sidebar.WorldStatus {
        const w = &app.world;
        const status = try w.status.get();
        const text = try w.text.get();
        const asked = try w.asked.get();
        const rows = try w.rows.get();
        const local = if (asked) |a| a.local else try app.prefs.offline_only.get();
        var out: sidebar.WorldStatus = .{
            .local = rows.len != 0 and rows.local,
            .moved = try w.moved.get(),
            .many = rows.len > 1,
            .recents = try w.listing.get() == .recents,
            .busy = status == .waiting,
            .retry = switch (status) {
                .limited, .slow, .unsent, .failed => true,
                else => false,
            },
        };
        const line = switch (status) {
            .idle, .coordinates, .ok => "",
            .waiting => if (local) "Searching the downloaded maps…" else "Searching the world…",
            .offline => "Searching the world needs a connection, and Offline Only is on. Portland places and coordinates still work. Download an area in Offline Areas to search the names on its map.",
            .limited => "The search service asked for a pause. Try again in half a minute.",
            .slow => "The world search took too long to answer.",
            .failed => if (local) "The downloaded maps could not be read." else "The world search could not be reached.",
            .unsent => {
                if (local) format(&out.text, "The downloaded maps have not been searched for \u{201C}{s}\u{201D} yet. Press Retry to search.", .{text.text()}) else format(&out.text, "The world has not been searched for \u{201C}{s}\u{201D} yet. Press Retry to search.", .{text.text()});
                return out;
            },
            .empty => {
                if (local) {
                    format(&out.text, "No name with \u{201C}{s}\u{201D} on the downloaded maps. " ++ world.local_notice, .{text.text()});
                } else if (if (asked) |a| a.within != null else false) {
                    format(&out.text, "Nothing for \u{201C}{s}\u{201D} was found in or near this part of the map. Move or zoom out and search again.", .{text.text()});
                } else format(&out.text, "No place in the world found for \u{201C}{s}\u{201D}. Check the spelling, or add a city or country.", .{text.text()});
                return out;
            },
        };
        out.text = copyText([512:0]u8, line);
        return out;
    }

    fn worldRows(self: *Sidebar) ![]const WorldRow.Entry {
        const w = &self.app.world;
        const found = try w.rows.get();
        const units = try self.app.prefs.units.get();
        const from = if (try w.asked.get()) |asked| asked.at else null;
        for (self.result_rows[0..found.len], 0..) |*row, i| {
            const place = &found.items[i];
            var where: [200]u8 = undefined;
            row.* = .{
                .key = i,
                .target = .{ .result = i },
                .title = copyText([161:0]u8, place.name.text()),
            };
            const sep = if (place.kind.len != 0 and place.where.len != 0) " · " else "";
            format(&row.subtitle, "{s}{s}{s}", .{ place.kind.text(), sep, world.rowWhere(&found, i, &where) });
            if (from) |at| {
                var buf: [48]u8 = undefined;
                row.distance = copyText([48:0]u8, prefs.distanceText(&buf, world.metres(at.lat, at.lon, place.lat, place.lon), units));
            }
        }
        return self.result_rows[0..found.len];
    }

    fn recentRows(self: *Sidebar) ![]const sidebar.Line {
        var guard = try self.app.world.book.field(.recents).read();
        defer guard.deinit();
        const recents = guard.value.slice();
        for (recents, self.recent_rows[0..recents.len], 0..) |value, *row, i| {
            row.* = .{ .id = i, .name = copyText(sidebar.Text, value.text()) };
        }
        return self.recent_rows[0..recents.len];
    }

    fn worldSaved(self: *Sidebar) ![]const WorldRow.Entry {
        if (try self.app.browse.list_mode.get() != .saved) return &.{};
        var pins = try self.app.tools.pins.read();
        defer pins.deinit();
        var places = try self.app.world.book.field(.saved).read();
        defer places.deinit();
        var len: usize = 0;
        for (pins.value.list.slice()) |*pin| {
            if (!pin.saved) continue;
            const row = &self.saved_rows[len];
            len += 1;
            row.* = .{ .key = @as(u64, pin.id) << 1, .target = .{ .pin = pin.id }, .title = copyText([161:0]u8, pin.title()) };
            const about = if (pin.note.len != 0) pin.note.text() else if (pin.name.len != 0) pin.address.text() else "";
            format(&row.subtitle, "Pin{s}{s}", .{ if (about.len != 0) " · " else "", about });
        }
        for (places.value.slice()) |*entry| {
            if (!entry.starred) continue;
            const row = &self.saved_rows[len];
            len += 1;
            row.* = .{
                .key = @as(u64, entry.id) << 1 | 1,
                .target = .{ .saved = entry.id },
                .title = copyText([161:0]u8, entry.place.name.text()),
            };
            const sep = if (entry.place.kind.len != 0 and entry.place.where.len != 0) " · " else "";
            format(&row.subtitle, "{s}{s}{s}", .{ entry.place.kind.text(), sep, entry.place.where.text() });
        }
        return self.saved_rows[0..len];
    }

    fn surfaceBindings(self: *Sidebar) [4 + 2 * Category.count]embed.SurfaceBinding {
        var result: [1 + 2 * Category.count]embed.SurfaceBinding = undefined;
        result[0] = .{ .kind = "sidebar-world-dot", .surface = .{ .create = createBadge, .context = @ptrFromInt(2 * Category.count + 1) } };
        for (badges, dots, 0..) |badge, dot, i| {
            result[1 + i * 2] = .{ .kind = badge, .surface = .{ .create = createBadge, .context = @ptrFromInt(i + 1) } };
            result[2 + i * 2] = .{ .kind = dot, .surface = .{ .create = createBadge, .context = @ptrFromInt(Category.count + i + 1) } };
        }
        return self.guides.surfaces() ++ result;
    }

    fn createBadge(raw: ?*anyopaque, _: native.sdk.Ref, _: [*:0]const u8, _: *?*anyopaque) callconv(.c) ?*c.GtkWidget {
        const area = c.gtk_drawing_area_new();
        c.gtk_drawing_area_set_draw_func(@ptrCast(area), drawBadge, raw, null);
        return area;
    }

    fn drawBadge(_: [*c]c.GtkDrawingArea, cr: ?*c.cairo_t, width_px: c_int, height_px: c_int, raw: ?*anyopaque) callconv(.c) void {
        const index = @intFromPtr(raw) - 1;
        const category: Category = @fromBackingInt(@intCast(index % Category.count));
        const x: f64 = @as(f64, @floatFromInt(width_px)) / 2;
        const y: f64 = @as(f64, @floatFromInt(height_px)) / 2;
        if (index < Category.count) {
            render.drawBadge(cr.?, category, x, y, @min(8, @min(x, y)));
        } else {
            if (index == 2 * Category.count) {
                c.cairo_set_source_rgb(cr, 229.0 / 255.0, 72.0 / 255.0, 77.0 / 255.0);
            } else {
                const rgb = render.categoryStyle(category).fill;
                c.cairo_set_source_rgb(cr, rgb.r, rgb.g, rgb.b);
            }
            c.cairo_arc(cr, x, @min(y, 7), 3.5, 0, 2 * std.math.pi);
            c.cairo_fill(cr);
        }
    }
};

// World rows and hours reuse component-owned buffers. Memo invalidation comes
// from model reads, so their addresses alone cannot establish equality.
fn neverEqual(comptime T: type) fn (T, T) bool {
    return struct {
        fn eql(_: T, _: T) bool {
            return false;
        }
    }.eql;
}

fn copyText(comptime T: type, value: []const u8) T {
    var out: T = @splat(0);
    var len = @min(value.len, out.len);
    while (len > 0 and len < value.len and (value[len] & 0xc0) == 0x80) len -= 1;
    @memcpy(out[0..len], value[0..len]);
    return out;
}

fn format(out: anytype, comptime pattern: []const u8, args: anytype) void {
    _ = std.fmt.bufPrintSentinel(out[0..], pattern, args, 0) catch {
        out[0] = 0;
    };
}

test "disposing a place row clears its hover without a pointer leave" {
    const testing = std.testing;
    const gpa = testing.allocator;
    var map = try mapdata.Map.load(gpa, mapdata.Map.embedded);
    defer map.deinit();
    var route: @import("../trips/route.zig").Box = .{};
    defer route.deinit();
    var host: @import("../testing.zig").Host = undefined;
    host.init();
    defer host.deinit();
    var app: App = undefined;
    try app.init(&host.rt, &map, &host.worker, &route, .{});
    defer app.deinit();

    var view: Sidebar = .{ .app = &app, .arena = .init(gpa), .root = undefined, .close_card = undefined };
    defer view.arena.deinit();
    var doc = native.Document.init(gpa);
    defer doc.deinit();
    const list = try doc.createElement(.list);
    try doc.mount(list);
    const owner = try app.owner.child();
    defer owner.deinit();
    try view.preparePlaces(owner);
    const row_owner = try owner.child();
    const model = &app.browse;
    try PlaceRow.mount(row_owner, &doc, list, null, .{
        .place = view.rows[0],
        .origin = try .new(owner, &app, Sidebar.origin),
        .statuses = try .new(owner, &view, Sidebar.showHours),
        .selected = model.selected.split()[0],
        .hovered = try .new(owner, model.hovered, Sidebar.hoverId),
        .hover = try .init(owner, .{&view}, Sidebar.hoverPlace),
        .saved = model.saved.split()[0],
        .activate = try .init(owner, .{&view}, Sidebar.openPlace),
    });
    try model.hoverRow(1);
    try Sidebar.hoverPlace(.{&view}, .{ .leave = 0 });
    try testing.expectEqual(@as(?PlaceIndex, 1), try model.row_hover.getUntracked());
    try model.hoverRow(0);
    row_owner.deinit();
    try testing.expectEqual(@as(?PlaceIndex, null), try model.row_hover.getUntracked());
}
