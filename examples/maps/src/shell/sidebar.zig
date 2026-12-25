//! Owns the sidebar: search, category chips, tabs and the list of Portland's places.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const guides_ui = @import("../guides/guides_ui.zig");
const hours = @import("../portland/hours.zig");
const jump = @import("../places/jump.zig");
const mapdata = @import("../portland/mapdata.zig");
const place_card = @import("../portland/place_card.zig");
const render = @import("../portland/render.zig");
const search = @import("../portland/search.zig");
const browse = @import("../portland/browse.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const world_ui = @import("../places/world_ui.zig");
const App = state.App;
const Category = mapdata.Category;
const PlaceIndex = mapdata.PlaceIndex;

/// The search box, category chips, tabs and lists beside the map.
pub const Sidebar = struct {
    pub const width = 312;
    app: *App,
    /// Closes the card on show; false when none was open. The window's business, not the sidebar's.
    close_card: CloseCard,
    /// Reports whether the search box has the keyboard. Cut off in `stop`.
    focus: ?*c.GtkEventController = null,
    /// Places around the world that the search text names, and the recent searches.
    world: world_ui.Panel = undefined,
    root: *c.GtkWidget,
    search: *c.GtkWidget,
    chips: [Category.count]Chip,
    chip_grid: *c.GtkWidget,
    in_view: *c.GtkWidget,
    saved: *c.GtkWidget,
    count: *c.GtkWidget,
    sort_note: *c.GtkWidget,
    /// Cities and typed coordinates the search text names, right under the box.
    /// Choosing one flies the map there, anywhere on the planet.
    jumps: *c.GtkWidget,
    jump_rows: [jump.max_hits]JumpRow = undefined,
    jump_hits: [jump.max_hits]jump.Hit = undefined,
    jump_count: usize = 0,
    jump_buf: [64]u8 = undefined,
    /// Streets the search found, above the places. Choosing one moves the map there.
    streets: *c.GtkWidget,
    street_rows: [search.max_streets]*c.GtkWidget = undefined,
    street_at: [search.max_streets]search.Street = undefined,
    /// Clears the street highlight a few seconds after a street was chosen.
    street_timer: c.guint = 0,
    list: *c.GtkWidget,
    scroller: *c.GtkWidget,
    /// Home and Work, above everything.
    spots: guides_ui.Spots = undefined,
    /// The third tab, and what it shows in place of the lists.
    guides_tab: *c.GtkWidget,
    guides: guides_ui.Panel = undefined,
    /// Everything the first two tabs list, so the third can take its place.
    lists: *c.GtkWidget,
    empty: *c.GtkWidget,
    empty_title: *c.GtkWidget,
    empty_hint: *c.GtkWidget,
    /// One row per place, indexed by place.
    rows: []Row,
    /// Each place's position in the list order now in force; rows sort by it.
    /// A to Z normally, nearest first while a place is selected.
    order: []f32,
    /// Each place's rank in A to Z order.
    alphabetical: []f32,
    /// What the widgets currently show, so an effect only touches rows that change.
    rows_shown: mapdata.PlaceSet = .empty,
    row_hovered: ?PlaceIndex = null,
    /// Row waiting to be scrolled into view once GTK has laid the list out again.
    reveal_row: ?*c.GtkWidget = null,
    reveal_tick: c.guint = 0,
    reveal_wait: u8 = 0,

    pub const CloseCard = struct {
        ctx: *anyopaque,
        call: *const fn (*anyopaque) bool,
    };
    const Row = struct { sidebar: *Sidebar, place: PlaceIndex, row: *c.GtkWidget, star: *c.GtkWidget, status: *c.GtkWidget, dist: *c.GtkWidget };
    const Chip = struct { sidebar: *Sidebar, category: Category, button: *c.GtkWidget };
    const JumpRow = struct { button: *c.GtkWidget, title: *c.GtkWidget, note: *c.GtkWidget };

    pub fn build(self: *Sidebar, gpa: std.mem.Allocator, app: *App, close_card: CloseCard) !void {
        const rows = try gpa.alloc(Row, app.map.places.len);
        errdefer gpa.free(rows);
        const order = try gpa.alloc(f32, app.map.places.len);
        errdefer gpa.free(order);
        const alphabetical = try gpa.alloc(f32, app.map.places.len);
        errdefer gpa.free(alphabetical);
        const by_name = try gpa.alloc(PlaceIndex, app.map.places.len);
        defer gpa.free(by_name);
        self.* = .{
            .app = app,
            .close_card = close_card,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .search = ui.widget(c.gtk_search_entry_new()),
            .chips = undefined,
            .chip_grid = undefined,
            .in_view = ui.widget(c.gtk_toggle_button_new_with_label("On the map")),
            .saved = ui.widget(c.gtk_toggle_button_new_with_label("Saved")),
            .guides_tab = ui.widget(c.gtk_toggle_button_new_with_label("Guides")),
            .lists = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .count = ui.label("", "count"),
            .sort_note = ui.label("", "sort-note"),
            .streets = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .jumps = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .list = ui.widget(c.gtk_list_box_new()),
            .scroller = ui.widget(c.gtk_scrolled_window_new()),
            .empty = ui.box(c.GTK_ORIENTATION_VERTICAL, 6),
            .empty_title = ui.label("", "empty-title"),
            .empty_hint = ui.label("", null),
            .rows = rows,
            .order = order,
            .alphabetical = alphabetical,
        };
        ui.addClass(self.root, "sidebar");
        c.gtk_widget_set_size_request(self.root, width, -1);

        self.spots.build(app);
        ui.append(self.root, self.spots.root);

        c.gtk_search_entry_set_placeholder_text(@ptrCast(self.search), "Search places, cities or coordinates");
        c.gtk_search_entry_set_search_delay(@ptrCast(self.search), 0);
        ui.a11yName(self.search, "Search places");
        ui.connect(self.search, "search-changed", onSearch, self);
        ui.connect(self.search, "stop-search", onStopSearch, self);
        ui.connect(self.search, "activate", onSearchEnter, self);
        // Arrow keys walk the rows under the box, and Esc closes a card before
        // it clears the text. Seen here first, before the box acts on them.
        const keys = c.gtk_event_controller_key_new();
        c.gtk_event_controller_set_propagation_phase(keys, c.GTK_PHASE_CAPTURE);
        ui.connect(keys, "key-pressed", onSearchKey, self);
        c.gtk_widget_add_controller(self.search, keys);
        const focus = c.gtk_event_controller_focus_new();
        self.focus = focus;
        ui.connect(focus, "enter", onSearchFocus, self);
        ui.connect(focus, "leave", onSearchBlur, self);
        c.gtk_widget_add_controller(self.search, focus);
        ui.append(self.root, self.search);
        ui.addClass(self.jumps, "jump-row");
        for (&self.jump_rows, 0..) |*row, i| {
            row.* = .{ .button = ui.widget(c.gtk_button_new()), .title = ui.label("", "jump-title"), .note = ui.label("", "dim") };
            const line = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 9);
            const arrow = ui.label("\u{279C}", "dim");
            ui.append(line, arrow);
            const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 1);
            ui.append(text, row.title);
            ui.append(text, row.note);
            ui.append(line, text);
            c.gtk_button_set_child(@ptrCast(row.button), line);
            c.g_object_set_data(@ptrCast(row.button), "zk-jump", @ptrFromInt(i + 1));
            ui.connect(row.button, "clicked", onJump, self);
            ui.append(self.jumps, row.button);
        }
        c.gtk_widget_set_visible(self.jumps, 0);
        ui.append(self.root, self.jumps);
        self.world.build(app, self.search);
        ui.append(self.root, self.world.root);

        // Category chips, four to a line. Each shows the badge its pins wear on the map.
        const grid = ui.widget(c.gtk_grid_new());
        ui.addClass(grid, "chips");
        self.chip_grid = grid;
        c.gtk_grid_set_column_homogeneous(@ptrCast(grid), 1);
        c.gtk_grid_set_column_spacing(@ptrCast(grid), 5);
        c.gtk_grid_set_row_spacing(@ptrCast(grid), 5);
        for (&self.chips, 0..) |*chip, i| {
            const category: Category = @fromBackingInt(@intCast(i));
            chip.* = .{ .sidebar = self, .category = category, .button = ui.widget(c.gtk_toggle_button_new()) };
            const inside = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 4);
            c.gtk_widget_set_halign(inside, c.GTK_ALIGN_CENTER);
            const badge = ui.widget(c.gtk_drawing_area_new());
            c.gtk_widget_set_size_request(badge, 16, 16);
            c.gtk_widget_set_valign(badge, c.GTK_ALIGN_CENTER);
            c.gtk_drawing_area_set_draw_func(@ptrCast(badge), onDrawChip, chip, null);
            ui.append(inside, badge);
            ui.append(inside, ui.label(category.label(), null));
            c.gtk_button_set_child(@ptrCast(chip.button), inside);
            ui.addClass(chip.button, "category");
            var tip: [64]u8 = undefined;
            const text = std.mem.printSentinel(&tip, "Show only {s} (pick several to combine)", .{category.label()}, 0) catch unreachable;
            c.gtk_widget_set_tooltip_text(chip.button, text.ptr);
            ui.a11yName(chip.button, category.label());
            ui.connect(chip.button, "toggled", onChip, chip);
            c.gtk_grid_attach(@ptrCast(grid), chip.button, @intCast(i % 4), @intCast(i / 4), 1, 1);
        }
        ui.append(self.root, grid);

        const modes = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 0);
        ui.addClass(modes, "linked");
        ui.addClass(modes, "mode-switch");
        c.gtk_box_set_homogeneous(@ptrCast(modes), 1);
        c.gtk_toggle_button_set_group(@ptrCast(self.saved), @ptrCast(self.in_view));
        c.gtk_toggle_button_set_group(@ptrCast(self.guides_tab), @ptrCast(self.in_view));
        c.gtk_widget_set_tooltip_text(self.in_view, "Places inside the map view");
        c.gtk_widget_set_tooltip_text(self.saved, "Places you saved");
        c.gtk_widget_set_tooltip_text(self.guides_tab, "Lists of places you made, each with your notes");
        ui.connect(self.in_view, "toggled", onMode, self);
        ui.connect(self.saved, "toggled", onMode, self);
        ui.connect(self.guides_tab, "toggled", onMode, self);
        ui.append(modes, self.in_view);
        ui.append(modes, self.saved);
        ui.append(modes, self.guides_tab);
        ui.append(self.root, modes);
        self.guides.build(app);
        ui.append(self.root, self.guides.root);
        c.gtk_widget_set_vexpand(self.lists, 1);
        ui.append(self.root, self.lists);
        ui.append(self.lists, self.world.saved);
        ui.append(self.lists, self.count);
        // Takes the sidebar's width and cuts a long name short; it never widens the sidebar.
        c.gtk_label_set_ellipsize(@ptrCast(self.sort_note), c.PANGO_ELLIPSIZE_END);
        c.gtk_label_set_max_width_chars(@ptrCast(self.sort_note), 10);
        c.gtk_widget_set_halign(self.sort_note, c.GTK_ALIGN_FILL);
        c.gtk_widget_set_tooltip_text(self.sort_note, "How the list is ordered. Distances are straight lines, not walking routes.");
        ui.append(self.lists, self.sort_note);

        ui.addClass(self.streets, "streets");
        ui.append(self.streets, ui.label("STREETS", "section"));
        for (&self.street_rows, 0..) |*slot, i| {
            const button = ui.widget(c.gtk_button_new());
            ui.addClass(button, "street");
            const text = ui.label("", "row-name");
            c.gtk_label_set_ellipsize(@ptrCast(text), c.PANGO_ELLIPSIZE_END);
            c.gtk_label_set_max_width_chars(@ptrCast(text), 10);
            c.gtk_label_set_xalign(@ptrCast(text), 0);
            c.gtk_widget_set_halign(text, c.GTK_ALIGN_FILL);
            c.gtk_button_set_child(@ptrCast(button), text);
            c.gtk_widget_set_tooltip_text(button, "Show this street on the map");
            c.g_object_set_data(@ptrCast(button), "zk-street", @ptrFromInt(i + 1));
            ui.connect(button, "clicked", onStreet, self);
            ui.append(self.streets, button);
            slot.* = button;
        }
        c.gtk_widget_set_visible(self.streets, 0);
        ui.append(self.lists, self.streets);

        ui.addClass(self.list, "place-list");
        c.gtk_list_box_set_selection_mode(@ptrCast(self.list), c.GTK_SELECTION_SINGLE);
        c.gtk_list_box_set_activate_on_single_click(@ptrCast(self.list), 1);
        ui.a11yName(self.list, "Places");
        ui.connect(self.list, "row-activated", onRowActivated, self);

        for (by_name, 0..) |*slot, i| slot.* = @intCast(i);
        std.mem.sort(PlaceIndex, by_name, app.map, struct {
            fn before(map: *const mapdata.Map, x: PlaceIndex, y: PlaceIndex) bool {
                return std.ascii.lessThanIgnoreCase(map.places[x].name, map.places[y].name);
            }
        }.before);
        for (by_name, 0..) |index, position| self.alphabetical[index] = @floatFromInt(position);
        @memcpy(self.order, self.alphabetical);
        c.gtk_list_box_set_sort_func(@ptrCast(self.list), onSortRows, self, null);
        for (by_name) |index| {
            const place = app.map.places[index];
            const row = &self.rows[index];
            // Rows start hidden; `showList` shows the ones that belong.
            row.* = .{
                .sidebar = self,
                .place = index,
                .row = ui.widget(c.gtk_list_box_row_new()),
                .star = ui.label("\u{2605}", "star"),
                .status = ui.label("", "row-status"),
                .dist = ui.label("", "row-dist"),
            };
            c.g_object_set_data(@ptrCast(row.row), "zk-place", @ptrFromInt(@as(usize, index) + 1));
            c.gtk_widget_set_visible(row.row, 0);
            const line = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 9);
            const dot = ui.label("", "row-dot");
            var markup: [64]u8 = undefined;
            const span = std.mem.printSentinel(&markup, "<span foreground=\"{s}\">\u{25CF}</span>", .{render.categoryHex(place.category)}, 0) catch unreachable;
            c.gtk_label_set_markup(@ptrCast(dot), span.ptr);
            c.gtk_widget_set_valign(dot, c.GTK_ALIGN_START);
            ui.append(line, dot);
            const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 2);
            c.gtk_widget_set_hexpand(text, 1);
            const title = ui.label("", "row-name");
            if (place.branch.len != 0) ui.setTextFmt(title, "{s} \u{2014} {s}", .{ place.name, place.branch }) else ui.setText(title, place.name);
            c.gtk_label_set_ellipsize(@ptrCast(title), c.PANGO_ELLIPSIZE_END);
            ui.append(text, title);
            var buf: [200]u8 = undefined;
            const what = ui.label("", "dim");
            ui.setText(what, place_card.kindLine(&buf, place, false));
            c.gtk_label_set_ellipsize(@ptrCast(what), c.PANGO_ELLIPSIZE_END);
            ui.append(text, what);
            if (place.street.len != 0) {
                const street = ui.label("", "dim");
                ui.setText(street, place.street);
                c.gtk_label_set_ellipsize(@ptrCast(street), c.PANGO_ELLIPSIZE_END);
                ui.append(text, street);
            }
            c.gtk_widget_set_visible(row.status, 0);
            ui.append(text, row.status);
            ui.append(line, text);
            const side = ui.box(c.GTK_ORIENTATION_VERTICAL, 2);
            c.gtk_widget_set_valign(side, c.GTK_ALIGN_CENTER);
            c.gtk_widget_set_halign(row.dist, c.GTK_ALIGN_END);
            c.gtk_widget_set_visible(row.dist, 0);
            ui.append(side, row.dist);
            c.gtk_widget_set_halign(row.star, c.GTK_ALIGN_END);
            c.gtk_widget_set_tooltip_text(row.star, "Saved");
            c.gtk_widget_set_visible(row.star, 0);
            ui.append(side, row.star);
            ui.append(line, side);
            c.gtk_list_box_row_set_child(@ptrCast(row.row), line);
            const motion = c.gtk_event_controller_motion_new();
            ui.connect(motion, "enter", onRowEnter, row);
            ui.connect(motion, "leave", onRowLeave, row);
            c.gtk_widget_add_controller(row.row, motion);
            c.gtk_list_box_append(@ptrCast(self.list), row.row);
        }
        c.gtk_scrolled_window_set_policy(@ptrCast(self.scroller), c.GTK_POLICY_NEVER, c.GTK_POLICY_AUTOMATIC);
        c.gtk_scrolled_window_set_child(@ptrCast(self.scroller), self.list);
        c.gtk_widget_set_vexpand(self.scroller, 1);
        ui.append(self.lists, self.scroller);

        ui.addClass(self.empty, "empty");
        // Wrap inside the sidebar instead of widening it.
        for ([_]*c.GtkWidget{ self.empty_title, self.empty_hint }) |text| {
            c.gtk_label_set_wrap(@ptrCast(text), 1);
            c.gtk_label_set_max_width_chars(@ptrCast(text), 26);
        }
        ui.append(self.empty, self.empty_title);
        ui.append(self.empty, self.empty_hint);
        c.gtk_widget_set_vexpand(self.empty, 1);
        ui.append(self.lists, self.empty);
    }

    pub fn deinit(self: *Sidebar, gpa: std.mem.Allocator) void {
        // A pending reveal needs no cleanup: GTK drops a tick callback with its widget.
        if (self.street_timer != 0) _ = c.g_source_remove(self.street_timer);
        self.street_timer = 0;
        gpa.free(self.rows);
        gpa.free(self.order);
        gpa.free(self.alphabetical);
    }

    /// The window is about to go: its last "focus left" must not write a signal
    /// that has been disposed by then. Call before the app is closed.
    pub fn stop(self: *Sidebar) void {
        if (self.focus) |focus| _ = c.g_signal_handlers_disconnect_matched(focus, c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);
        self.focus = null;
        self.guides.deinit();
        // While the window is whole: a popover is taken off its button before the button goes.
        self.spots.deinit();
    }

    pub fn watch(self: *Sidebar) !void {
        const owner = self.app.owner;
        _ = try g.RenderEffect.new(owner, self, showList);
        _ = try g.RenderEffect.new(owner, self, showCount);
        _ = try g.RenderEffect.new(owner, self, showSelection);
        _ = try g.RenderEffect.new(owner, self, showStars);
        _ = try g.RenderEffect.new(owner, self, showMode);
        _ = try g.RenderEffect.new(owner, self, showChips);
        _ = try g.RenderEffect.new(owner, self, showHover);
        _ = try g.RenderEffect.new(owner, self, showOrder);
        _ = try g.RenderEffect.new(owner, self, showOpen);
        _ = try g.RenderEffect.new(owner, self, showStreets);
        _ = try g.RenderEffect.new(owner, self, showJumps);
        _ = try g.watch(owner, self, filterOf, scrollToTop, false);
        try self.world.watch();
        try self.spots.watch();
        try self.guides.watch();
    }

    fn placeOf(row: ?*c.GtkListBoxRow) usize {
        return @intFromPtr(c.g_object_get_data(@ptrCast(row), "zk-place")) - 1;
    }

    fn onSortRows(a: ?*c.GtkListBoxRow, b: ?*c.GtkListBoxRow, data: ?*anyopaque) callconv(.c) c_int {
        const self = of(data);
        const x = self.order[placeOf(a)];
        const y = self.order[placeOf(b)];
        return if (x < y) -1 else if (x > y) 1 else 0;
    }

    /// The order the list is in, and the line that says so. With a place open, or a
    /// trip being planned, the list runs nearest first from it and each row shows how far.
    fn showOrder(self: *Sidebar) anyerror!void {
        const places = self.app.map.places;
        var buf: [16]u8 = undefined;
        if (try self.app.browse.anchor.get()) |selected| {
            const from = places[selected].at;
            for (places, self.order, self.rows, 0..) |place, *slot, row, i| {
                const metres = std.math.hypot(place.at.x - from.x, place.at.y - from.y);
                slot.* = metres;
                c.gtk_widget_set_visible(row.dist, @intFromBool(i != selected));
                if (i != selected) ui.setText(row.dist, straightLine(&buf, metres));
            }
            ui.setTextFmt(self.sort_note, "Nearest first \u{00B7} straight line from {s}", .{places[selected].name});
        } else {
            @memcpy(self.order, self.alphabetical);
            for (self.rows) |row| c.gtk_widget_set_visible(row.dist, 0);
            ui.setText(self.sort_note, "A to Z");
        }
        c.gtk_list_box_invalidate_sort(@ptrCast(self.list));
        // The selected row may have moved with the new order.
        if (self.reveal_row) |row| self.reveal(row);
    }

    /// "Open · Closes 9 PM" on every row whose hours are fully understood.
    /// It follows the clock, not the list, so scrolling the map costs nothing here.
    fn showOpen(self: *Sidebar) anyerror!void {
        const now = try self.app.browse.now.get();
        var buf: [64]u8 = undefined;
        for (self.app.map.places, self.rows) |place, row| {
            const line = if (now) |moment| hours.describe(&buf, place.hours, moment) else null;
            c.gtk_widget_set_visible(row.status, @intFromBool(line != null));
            const status = line orelse continue;
            ui.setText(row.status, status.text);
            c.gtk_widget_remove_css_class(row.status, if (status.open) "closed" else "open");
            c.gtk_widget_add_css_class(row.status, if (status.open) "open" else "closed");
        }
    }

    const Filter = struct { query: browse.Query, categories: mapdata.CategorySet, mode: browse.ListMode };

    fn filterOf(self: *Sidebar) anyerror!Filter {
        return .{ .query = try self.app.browse.query.get(), .categories = try self.app.browse.categories.get(), .mode = try self.app.browse.list_mode.get() };
    }

    /// A changed search, chip or tab starts the list from its top again.
    fn scrollToTop(self: *Sidebar, _: Filter, _: ?Filter) anyerror!void {
        c.gtk_adjustment_set_value(c.gtk_scrolled_window_get_vadjustment(@ptrCast(self.scroller)), 0);
    }

    fn of(data: ?*anyopaque) *Sidebar {
        return @ptrCast(@alignCast(data.?));
    }

    // ---- effects ----

    fn showList(self: *Sidebar) anyerror!void {
        const listed = try self.app.browse.listed.get();
        var changed = listed.xorWith(self.rows_shown).iterator(.{});
        while (changed.next()) |i| c.gtk_widget_set_visible(self.rows[i].row, @intFromBool(listed.isSet(i)));
        self.rows_shown = listed;
    }

    fn showCount(self: *Sidebar) anyerror!void {
        const app = self.app;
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
        if (mode == .saved) {
            if (elsewhere != 0) ui.setTextFmt(self.count, "{d} saved in Portland", .{n}) else ui.setTextFmt(self.count, "{d} saved {s}", .{ n, noun });
        } else if (query.len != 0) {
            const here = (try app.browse.in_view.get()).count();
            // While the answer is on its way the old list stays, marked as such.
            // Portland's own places, listed while the map shows somewhere else, say where they are.
            if (searching) ui.setText(self.count, "Searching\u{2026}") else if (try app.world.away.get()) ui.setTextFmt(self.count, "In downtown Portland \u{00B7} {d} {s}", .{ n, if (n == 1) "result" else "results" }) else ui.setTextFmt(self.count, "{d} {s} \u{00B7} {d} on the map", .{ n, if (n == 1) "result" else "results", here });
        } else {
            const here = (try app.browse.in_view.get()).count();
            if (here > n) {
                ui.setTextFmt(self.count, "Top {d} of {d} places on the map", .{ n, here });
            } else ui.setTextFmt(self.count, "{d} {s} on the map", .{ n, noun });
        }
        c.gtk_widget_set_visible(self.scroller, @intFromBool(n != 0));
        // With places of the world listed above, an empty Portland list needs no page of its own.
        // The same when the world panel is already saying how the search went.
        const world_listed = elsewhere != 0 or switch (world_status) {
            .ok, .waiting, .unsent, .empty, .limited, .slow, .failed => true,
            .idle, .coordinates, .offline => false,
        };
        c.gtk_widget_set_visible(self.empty, @intFromBool(n == 0 and !world_listed));
        c.gtk_widget_set_visible(self.count, @intFromBool(n != 0));
        c.gtk_widget_set_visible(self.sort_note, @intFromBool(n > 1));
        if (n != 0) return;
        if (searching) {
            ui.setText(self.empty_title, "Searching\u{2026}");
            ui.setText(self.empty_hint, "");
        } else if (mode != .saved and try app.browse.search_failed.get()) {
            ui.setText(self.empty_title, "The search did not finish");
            ui.setText(self.empty_hint, "Change the text to search again.");
        } else if (mode != .saved and (try app.browse.streets.get()).len != 0) {
            ui.setTextFmt(self.empty_title, "No places match \u{201C}{s}\u{201D}", .{query.text()});
            ui.setText(self.empty_hint, "Streets with that name are listed above.");
        } else if ((try app.browse.matching.get()).count() == 0) {
            var jump_buf: [64]u8 = undefined;
            var jump_hits: [jump.max_hits]jump.Hit = undefined;
            const cities = jump.find(query.text(), &jump_buf, &jump_hits);
            if (cities.len != 0) {
                ui.setText(self.empty_title, "No places with that name");
                ui.setTextFmt(self.empty_hint, "Press Enter to go to {s}.", .{cities[0].title});
            } else if (query.len != 0) {
                ui.setTextFmt(self.empty_title, "Nothing matches \u{201C}{s}\u{201D}", .{query.text()});
                ui.setText(self.empty_hint, "Try a name, a street, or a word like \u{201C}pizza\u{201D} or \u{201C}outdoor\u{201D}.");
            } else {
                ui.setText(self.empty_title, "No places in these categories");
                ui.setText(self.empty_hint, "Switch a category off to see more.");
            }
        } else if (mode == .saved) {
            ui.setText(self.empty_title, if (query.len != 0) "No saved places match" else "No saved places yet");
            ui.setText(self.empty_hint, if (query.len != 0) "Clear the search to see everything you saved." else "Open a place and choose Save to keep it here.");
        } else {
            // Listed places come from the map that ships with the app, which is downtown Portland.
            const pane = try app.panes[try app.active_pane.get()].get() orelse try app.panes[0].get();
            const near = if (pane) |view| (try view.camera.get()).viewport(try view.size.get()).overlaps(app.map.bounds) else true;
            const close = if (pane) |view| state.Pane.pinsVisible(app.map.world, try view.camera.get()) else true;
            if (near and close) {
                ui.setText(self.empty_title, "Nothing here in this part of the map");
                ui.setText(self.empty_hint, "Zoom out or move the map to see more.");
            } else if (near) {
                ui.setText(self.empty_title, "Zoom in on Portland to list places");
                ui.setText(self.empty_hint, "Places to browse and save are in downtown Portland. They are listed once their pins are on the map.");
            } else {
                ui.setText(self.empty_title, "Search for a place anywhere");
                ui.setText(self.empty_hint, "Type a name, an address or coordinates above. Directions work anywhere: right-click the map, or open a place. Browsing by category and opening hours are for downtown Portland for now.");
            }
        }
    }

    fn showStreets(self: *Sidebar) anyerror!void {
        const found = try self.app.browse.streets.get();
        // Streets are places to look at, not places to save: only the map tab lists them.
        const shown = found.len != 0 and try self.app.browse.list_mode.get() == .in_view;
        c.gtk_widget_set_visible(self.streets, @intFromBool(shown));
        for (self.street_rows, 0..) |button, i| {
            c.gtk_widget_set_visible(button, @intFromBool(i < found.len));
            if (i >= found.len) continue;
            self.street_at[i] = found.items[i];
            ui.setText(ui.widget(c.gtk_button_get_child(@ptrCast(button))), self.app.map.lines[found.items[i].line].name);
        }
    }

    /// Cities and coordinates named by the search text. A lookup in a built-in
    /// list, so it is done here and now, with no worker and no network.
    fn showJumps(self: *Sidebar) anyerror!void {
        const query = try self.app.browse.query.get();
        var hits = jump.find(query.text(), &self.jump_buf, &self.jump_hits);
        // Once the world has answered, its rows name the same cities: one Paris, not two.
        if (try self.app.world.status.get() == .ok and jump.coordinates(std.mem.trim(u8, query.text(), " \t")) == null) hits = hits[0..0];
        self.jump_count = hits.len;
        for (&self.jump_rows, 0..) |row, i| {
            c.gtk_widget_set_visible(row.button, @intFromBool(i < hits.len));
            if (i >= hits.len) continue;
            ui.setText(row.title, hits[i].title);
            ui.setText(row.note, hits[i].note);
        }
        c.gtk_widget_set_visible(self.jumps, @intFromBool(hits.len != 0));
    }

    fn goJump(self: *Sidebar, index: usize) void {
        if (index >= self.jump_count) return;
        const hit = self.jump_hits[index];
        // Typed coordinates are a place: the map goes there and its card opens.
        if (jump.coordinates(std.mem.trim(u8, (self.app.browse.query.getUntracked() catch return).text(), " \t")) != null) {
            ui.report(self.app.world.visit(.fromCoordinates(hit.at.lat, hit.at.lon)));
        } else ui.report(self.app.camera.jumpTo(hit.at.lat, hit.at.lon, hit.level));
        // The typed city has done its work; left there it would go on offering the same jump.
        c.gtk_editable_set_text(@ptrCast(self.search), "");
    }

    fn onJump(button: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        of(data).goJump(@intFromPtr(c.g_object_get_data(@ptrCast(button), "zk-jump")) - 1);
    }

    /// Enter in the search box: the highlighted row if there is one, else the
    /// first city or the typed coordinates, else the world is asked at once.
    fn onSearchEnter(_: ?*c.GtkSearchEntry, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.world.activate()) return;
        if (self.jump_count != 0) return self.goJump(0);
        ui.report(self.app.world.ask());
    }

    fn onSearchKey(_: ?*c.GtkEventControllerKey, keyval: c.guint, _: c.guint, _: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        const w = &self.app.world;
        switch (keyval) {
            c.GDK_KEY_Down, c.GDK_KEY_Up => {
                if ((w.listing.getUntracked() catch .none) == .none) return 0;
                ui.report(w.step(if (keyval == c.GDK_KEY_Down) 1 else -1));
                return 1;
            },
            c.GDK_KEY_Escape => {
                // The same two steps wherever the keyboard is: the card, then the text.
                if (self.close_card.call(self.close_card.ctx)) return 1;
                if (std.mem.span(c.gtk_editable_get_text(@ptrCast(self.search))).len == 0) return 0;
                c.gtk_editable_set_text(@ptrCast(self.search), "");
                return 1;
            },
            else => return 0,
        }
    }

    fn onSearchFocus(_: ?*c.GtkEventControllerFocus, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.world.focused.set(true));
    }

    fn onSearchBlur(_: ?*c.GtkEventControllerFocus, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.world.focused.set(false));
    }

    fn onStreet(button: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const index = @intFromPtr(c.g_object_get_data(@ptrCast(button), "zk-street")) - 1;
        ui.report(self.app.showStreet(self.street_at[index]));
        if (self.street_timer != 0) _ = c.g_source_remove(self.street_timer);
        self.street_timer = c.g_timeout_add(6000, onStreetShown, self);
    }

    /// A timer is an input like any other: it only writes the signal.
    fn onStreetShown(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        self.street_timer = 0;
        ui.report(self.app.browse.marked_street.set(null));
        return 0;
    }

    fn showSelection(self: *Sidebar) anyerror!void {
        const list: *c.GtkListBox = @ptrCast(self.list);
        if (try self.app.browse.selected.get()) |place| {
            // Reading `listed` keeps the highlight right when the row scrolls back into the list.
            if ((try self.app.browse.listed.get()).isSet(place)) {
                const row = self.rows[place].row;
                c.gtk_list_box_select_row(list, @ptrCast(row));
                self.reveal(row);
                return;
            }
        }
        self.reveal_row = null;
        c.gtk_list_box_unselect_all(list);
    }

    /// Scrolls the list just far enough that `row` is fully visible. Rows may have
    /// just been shown, hidden or reordered, and a frame lays them out after its
    /// tick callbacks run, so this measures on the second frame from now.
    fn reveal(self: *Sidebar, row: *c.GtkWidget) void {
        self.reveal_row = row;
        self.reveal_wait = 2;
        if (self.reveal_tick == 0) self.reveal_tick = c.gtk_widget_add_tick_callback(self.list, onRevealTick, self, null);
    }

    fn onRevealTick(_: [*c]c.GtkWidget, _: ?*c.GdkFrameClock, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        self.reveal_wait -= 1;
        if (self.reveal_wait != 0) return 1;
        self.reveal_tick = 0;
        self.bringIntoView();
        return 0;
    }

    fn bringIntoView(self: *Sidebar) void {
        const row = self.reveal_row orelse return;
        var box: c.graphene_rect_t = undefined;
        if (c.gtk_widget_get_mapped(row) == 0 or c.gtk_widget_compute_bounds(row, self.list, &box) == 0) return;
        const scroll = c.gtk_scrolled_window_get_vadjustment(@ptrCast(self.scroller));
        const top = c.gtk_adjustment_get_value(scroll);
        const page = c.gtk_adjustment_get_page_size(scroll);
        const row_top: f64 = box.origin.y;
        const row_bottom: f64 = box.origin.y + box.size.height;
        if (row_top < top) c.gtk_adjustment_set_value(scroll, row_top) else if (row_bottom > top + page) c.gtk_adjustment_set_value(scroll, row_bottom - page);
    }

    fn showStars(self: *Sidebar) anyerror!void {
        const saved = try self.app.browse.saved.get();
        for (self.rows, 0..) |row, i| c.gtk_widget_set_visible(row.star, @intFromBool(saved.isSet(i)));
    }

    fn showMode(self: *Sidebar) anyerror!void {
        const mode = try self.app.browse.list_mode.get();
        c.gtk_toggle_button_set_active(@ptrCast(switch (mode) {
            .in_view => self.in_view,
            .saved => self.saved,
            .guides => self.guides_tab,
        }), 1);
        // The Guides tab shows its own page where the other two show their lists.
        c.gtk_widget_set_visible(self.lists, @intFromBool(mode != .guides));
    }

    fn showChips(self: *Sidebar) anyerror!void {
        const on = try self.app.browse.categories.get();
        for (self.chips) |chip| c.gtk_toggle_button_set_active(@ptrCast(chip.button), @intFromBool(on.contains(chip.category)));
        // Typed words search every category, so the chips step back while there are any.
        const typing = (try self.app.browse.query.get()).len != 0;
        if (typing) c.gtk_widget_add_css_class(self.chip_grid, "resting") else c.gtk_widget_remove_css_class(self.chip_grid, "resting");
        c.gtk_widget_set_tooltip_text(self.chip_grid, if (typing and on.count() != 0) "A typed search looks in every category" else null);
    }

    fn showHover(self: *Sidebar) anyerror!void {
        const hovered = try self.app.browse.hovered.get();
        if (self.row_hovered) |old| c.gtk_widget_remove_css_class(self.rows[old].row, "hovered");
        if (hovered) |new| c.gtk_widget_add_css_class(self.rows[new].row, "hovered");
        self.row_hovered = hovered;
    }

    // ---- handlers ----

    fn onSearch(entry: ?*c.GtkSearchEntry, data: ?*anyopaque) callconv(.c) void {
        const text = c.gtk_editable_get_text(@ptrCast(entry));
        ui.report(of(data).app.browse.query.set(.from(std.mem.span(text))));
        ui.report(of(data).app.world.typed(std.mem.span(text)));
    }

    fn onStopSearch(entry: ?*c.GtkSearchEntry, _: ?*anyopaque) callconv(.c) void {
        c.gtk_editable_set_text(@ptrCast(entry), "");
    }

    fn onChip(button: ?*c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        const chip: *Chip = @ptrCast(@alignCast(data.?));
        ui.report(chip.sidebar.app.browse.setCategory(chip.category, c.gtk_toggle_button_get_active(button) != 0));
    }

    /// The chip's little badge: the same colour and pictogram as that category's pins.
    fn onDrawChip(_: [*c]c.GtkDrawingArea, cr: ?*c.cairo_t, w: c_int, h: c_int, data: ?*anyopaque) callconv(.c) void {
        const chip: *Chip = @ptrCast(@alignCast(data.?));
        render.drawBadge(cr.?, chip.category, @as(f64, @floatFromInt(w)) / 2, @as(f64, @floatFromInt(h)) / 2, @as(f64, @floatFromInt(@min(w, h))) / 2);
    }

    fn onMode(button: ?*c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (c.gtk_toggle_button_get_active(button) == 0) return;
        const mode: browse.ListMode = if (ui.widget(button) == self.saved) .saved else if (ui.widget(button) == self.guides_tab) .guides else .in_view;
        if ((self.app.browse.list_mode.getUntracked() catch return) != mode) ui.report(self.app.browse.list_mode.set(mode));
    }

    fn onRowActivated(_: ?*c.GtkListBox, row: ?*c.GtkListBoxRow, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.showOnMap(@intCast(placeOf(row))));
    }

    fn onRowEnter(_: ?*c.GtkEventControllerMotion, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const row: *Row = @ptrCast(@alignCast(data.?));
        ui.report(row.sidebar.app.browse.hoverRow(row.place));
    }

    fn onRowLeave(_: ?*c.GtkEventControllerMotion, data: ?*anyopaque) callconv(.c) void {
        const row: *Row = @ptrCast(@alignCast(data.?));
        const app = row.sidebar.app;
        if ((app.browse.row_hover.getUntracked() catch null) == row.place) ui.report(app.browse.hoverRow(null));
    }
};

/// "350 m", "1.2 km"
fn straightLine(buf: []u8, metres: f32) []const u8 {
    if (metres < 995) return std.mem.print(buf, "{d} m", .{@as(u32, @intFromFloat(@round(metres / 10) * 10))}) catch "";
    return std.mem.print(buf, "{d:.1} km", .{metres / 1000}) catch "";
}
