//! What the window shows of the world's places: the search results under the
//! box, and the card for one place.
//!
//! Handlers write inputs on `world.World`; every label, row and button here is
//! set by an effect that reads what `World` derived. The rows are plain buttons
//! that never take the keyboard on a click, so typing goes on in the box while
//! the arrow keys move a highlight through them.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const state = @import("../state.zig");
const guides_ui = @import("../guides/guides_ui.zig");
const guides_mod = @import("../guides/guides.zig");
const ui = @import("../ui.zig");
const prefs = @import("../prefs.zig");
const world = @import("world.zig");
const App = state.App;

fn button(class: [*:0]const u8) *c.GtkWidget {
    const w = ui.widget(c.gtk_button_new());
    ui.addClass(w, class);
    // The search box keeps the keyboard when a row is clicked.
    c.gtk_widget_set_focus_on_click(w, 0);
    return w;
}

fn line(class: ?[*:0]const u8) *c.GtkWidget {
    const w = ui.label("", class);
    c.gtk_label_set_ellipsize(@ptrCast(w), c.PANGO_ELLIPSIZE_END);
    c.gtk_label_set_max_width_chars(@ptrCast(w), 10);
    c.gtk_widget_set_halign(w, c.GTK_ALIGN_FILL);
    c.gtk_widget_set_hexpand(w, 1);
    return w;
}

/// A label that wraps inside whatever width it is given and never asks for
/// more: the card keeps one width whatever text arrives.
fn wrapped(w: *c.GtkWidget) void {
    c.gtk_label_set_wrap(@ptrCast(w), 1);
    c.gtk_label_set_wrap_mode(@ptrCast(w), c.PANGO_WRAP_WORD_CHAR);
    c.gtk_label_set_max_width_chars(@ptrCast(w), 10);
    c.gtk_widget_set_halign(w, c.GTK_ALIGN_FILL);
    c.gtk_widget_set_hexpand(w, 1);
}

fn indexOf(widget: anytype) usize {
    return @intFromPtr(c.g_object_get_data(@ptrCast(widget), "zk-index")) - 1;
}

fn setIndex(widget: *c.GtkWidget, index: usize) void {
    c.g_object_set_data(@ptrCast(widget), "zk-index", @ptrFromInt(index + 1));
}

/// The part of the sidebar under the search box.
pub const Panel = struct {
    app: *App,
    /// The search box, so a recent search can be put back in it.
    entry: *c.GtkWidget,
    root: *c.GtkWidget,
    status: *c.GtkWidget,
    status_text: *c.GtkWidget,
    retry: *c.GtkWidget,
    results: *c.GtkWidget,
    /// Says the rows below were read off the downloaded maps. There only then.
    local_note: *c.GtkWidget,
    rows: [world.max_results]Row = undefined,
    tools: *c.GtkWidget,
    here: *c.GtkWidget,
    all: *c.GtkWidget,
    recents: *c.GtkWidget,
    recent_rows: [world.max_recents]Recent = undefined,
    saved: *c.GtkWidget,
    saved_list: *c.GtkWidget,
    /// The row wearing the keyboard highlight.
    lit: ?*c.GtkWidget = null,

    const Row = struct { button: *c.GtkWidget, name: *c.GtkWidget, sub: *c.GtkWidget, dist: *c.GtkWidget };
    const Recent = struct { box: *c.GtkWidget, button: *c.GtkWidget, text: *c.GtkWidget };

    pub fn build(self: *Panel, app: *App, entry: *c.GtkWidget) void {
        self.* = .{
            .app = app,
            .entry = entry,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .status = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8),
            .status_text = ui.label("", "world-status"),
            .retry = button("world-tool"),
            .results = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .local_note = ui.box(c.GTK_ORIENTATION_VERTICAL, 1),
            .tools = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6),
            .here = button("world-tool"),
            .all = button("world-tool"),
            .recents = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .saved = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .saved_list = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
        };
        ui.addClass(self.root, "world");
        // Rows stretch to the sidebar's width; they never ask the sidebar to grow.
        c.gtk_widget_set_hexpand(self.root, 0);

        wrapped(self.status_text);
        ui.addClass(self.status, "world-status-row");
        ui.append(self.status, self.status_text);
        c.gtk_button_set_label(@ptrCast(self.retry), "Retry");
        c.gtk_widget_set_valign(self.retry, c.GTK_ALIGN_CENTER);
        ui.connect(self.retry, "clicked", onAsk, self);
        ui.append(self.status, self.retry);
        ui.append(self.root, self.status);

        // Above the rows when they are read off the downloaded maps: where they come from, and what that cannot know.
        ui.addClass(self.local_note, "local-note");
        ui.append(self.local_note, ui.label("From downloaded maps", "local-note-title"));
        const limits = ui.label(world.local_notice, "dim");
        wrapped(limits);
        ui.append(self.local_note, limits);
        c.gtk_widget_set_visible(self.local_note, 0);
        ui.append(self.root, self.local_note);

        ui.a11yName(self.results, "Places around the world");
        for (&self.rows, 0..) |*row, i| {
            row.* = .{ .button = button("world-row"), .name = line("row-name"), .sub = line("dim"), .dist = ui.label("", "row-dist") };
            const inside = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 9);
            const dot = ui.label("", "row-dot");
            c.gtk_label_set_markup(@ptrCast(dot), "<span foreground=\"#e5484d\">\u{25CF}</span>");
            c.gtk_widget_set_valign(dot, c.GTK_ALIGN_START);
            ui.append(inside, dot);
            const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 1);
            c.gtk_widget_set_hexpand(text, 1);
            ui.append(text, row.name);
            ui.append(text, row.sub);
            ui.append(inside, text);
            c.gtk_widget_set_valign(row.dist, c.GTK_ALIGN_CENTER);
            ui.append(inside, row.dist);
            c.gtk_button_set_child(@ptrCast(row.button), inside);
            setIndex(row.button, i);
            ui.connect(row.button, "clicked", onRow, self);
            c.gtk_widget_set_visible(row.button, 0);
            ui.append(self.results, row.button);
        }
        ui.append(self.root, self.results);

        ui.addClass(self.tools, "world-tools");
        c.gtk_button_set_label(@ptrCast(self.here), "Search This Area");
        c.gtk_widget_set_tooltip_text(self.here, "Search again for the part of the world the map shows now");
        ui.connect(self.here, "clicked", onAskHere, self);
        ui.append(self.tools, self.here);
        c.gtk_button_set_label(@ptrCast(self.all), "Show All on Map");
        c.gtk_widget_set_tooltip_text(self.all, "Fit every result into the map, clear of the panels");
        ui.connect(self.all, "clicked", onAll, self);
        ui.append(self.tools, self.all);
        ui.append(self.root, self.tools);

        const recents_head = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        const recents_title = ui.label("RECENT SEARCHES", "section");
        c.gtk_widget_set_hexpand(recents_title, 1);
        ui.append(recents_head, recents_title);
        const clear = button("world-tool");
        c.gtk_button_set_label(@ptrCast(clear), "Clear All");
        ui.connect(clear, "clicked", onForgetAll, self);
        ui.append(recents_head, clear);
        ui.addClass(recents_head, "world-head");
        ui.append(self.recents, recents_head);
        for (&self.recent_rows, 0..) |*row, i| {
            row.* = .{ .box = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 0), .button = button("world-row"), .text = line("row-name") };
            const inside = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 9);
            ui.append(inside, ui.label("\u{21BA}", "dim"));
            ui.append(inside, row.text);
            c.gtk_button_set_child(@ptrCast(row.button), inside);
            c.gtk_widget_set_hexpand(row.button, 1);
            setIndex(row.button, i);
            ui.connect(row.button, "clicked", onRecent, self);
            ui.append(row.box, row.button);
            const remove = button("world-remove");
            c.gtk_button_set_label(@ptrCast(remove), "\u{2715}");
            c.gtk_widget_set_tooltip_text(remove, "Remove this search from the list");
            ui.a11yName(remove, "Remove this recent search");
            c.gtk_widget_set_valign(remove, c.GTK_ALIGN_CENTER);
            setIndex(remove, i);
            ui.connect(remove, "clicked", onForget, self);
            ui.append(row.box, remove);
            ui.append(self.recents, row.box);
        }
        c.gtk_widget_set_visible(self.recents, 0);
        ui.append(self.root, self.recents);

        // Saved places around the world, on the Saved tab. As many as were
        // saved, so the list scrolls by itself and never pushes the rest out.
        const saved_title = ui.label("SAVED AROUND THE WORLD", "section");
        ui.addClass(saved_title, "world-head");
        ui.append(self.saved, saved_title);
        const scroller = ui.widget(c.gtk_scrolled_window_new());
        c.gtk_scrolled_window_set_policy(@ptrCast(scroller), c.GTK_POLICY_NEVER, c.GTK_POLICY_AUTOMATIC);
        c.gtk_scrolled_window_set_propagate_natural_height(@ptrCast(scroller), 1);
        c.gtk_scrolled_window_set_max_content_height(@ptrCast(scroller), 230);
        c.gtk_scrolled_window_set_child(@ptrCast(scroller), self.saved_list);
        ui.append(self.saved, scroller);
        c.gtk_widget_set_visible(self.saved, 0);
        // The sidebar places this under its Saved tab, where it belongs; it is not part of the search list.
        ui.addClass(self.saved, "world");
        c.gtk_widget_set_hexpand(self.saved, 0);
    }

    pub fn watch(self: *Panel) !void {
        const owner = self.app.owner;
        _ = try g.RenderEffect.new(owner, self, showStatus);
        _ = try g.RenderEffect.new(owner, self, showRows);
        _ = try g.RenderEffect.new(owner, self, showTools);
        _ = try g.RenderEffect.new(owner, self, showRecents);
        _ = try g.RenderEffect.new(owner, self, showSaved);
        _ = try g.RenderEffect.new(owner, self, showCursor);
    }

    fn of(data: ?*anyopaque) *Panel {
        return @ptrCast(@alignCast(data.?));
    }

    // ---- effects ----

    /// One plain line for every state that is not a list of results, so the
    /// space under the box is never an empty block.
    fn showStatus(self: *Panel) anyerror!void {
        const w = &self.app.world;
        const status = try w.status.get();
        const text = try w.text.get();
        var can_retry = false;
        // Whether the downloaded maps were asked, not the search service.
        const local = if (try w.asked.get()) |asked| asked.local else try self.app.prefs.offline_only.get();
        switch (status) {
            .idle, .coordinates, .ok => {},
            .waiting => ui.setText(self.status_text, if (local) "Searching the downloaded maps\u{2026}" else "Searching the world\u{2026}"),
            .empty => if (local)
                ui.setTextFmt(self.status_text, "No name with \u{201C}{s}\u{201D} on the downloaded maps. " ++ world.local_notice, .{text.text()})
            else if (if (try w.asked.get()) |asked| asked.within != null else false)
                ui.setTextFmt(self.status_text, "Nothing for \u{201C}{s}\u{201D} was found in or near this part of the map. Move or zoom out and search again.", .{text.text()})
            else
                ui.setTextFmt(self.status_text, "No place in the world found for \u{201C}{s}\u{201D}. Check the spelling, or add a city or country.", .{text.text()}),
            .offline => ui.setText(self.status_text, "Searching the world needs a connection, and Offline Only is on. Portland places and coordinates still work. Download an area in Offline Areas to search the names on its map."),
            .limited => {
                ui.setText(self.status_text, "The search service asked for a pause. Try again in half a minute.");
                can_retry = true;
            },
            .slow => {
                ui.setText(self.status_text, "The world search took too long to answer.");
                can_retry = true;
            },
            .unsent => {
                if (local)
                    ui.setTextFmt(self.status_text, "The downloaded maps have not been searched for \u{201C}{s}\u{201D} yet. Press Retry to search.", .{text.text()})
                else
                    ui.setTextFmt(self.status_text, "The world has not been searched for \u{201C}{s}\u{201D} yet. Press Retry to search.", .{text.text()});
                can_retry = true;
            },
            .failed => {
                ui.setText(self.status_text, if (local) "The downloaded maps could not be read." else "The world search could not be reached.");
                can_retry = true;
            },
        }
        c.gtk_widget_set_visible(self.status, @intFromBool(status != .idle and status != .coordinates and status != .ok));
        c.gtk_widget_set_visible(self.retry, @intFromBool(can_retry));
    }

    fn showRows(self: *Panel) anyerror!void {
        const w = &self.app.world;
        const found = try w.rows.get();
        const units = try self.app.prefs.units.get();
        // Distances are from the middle of the map when the question was sent,
        // so they do not tick over while the map moves under a standing list.
        const from = if (try w.asked.get()) |asked| asked.at else null;
        for (&self.rows, 0..) |row, i| {
            c.gtk_widget_set_visible(row.button, @intFromBool(i < found.len));
            if (i >= found.len) continue;
            const place = &found.items[i];
            ui.setText(row.name, place.name.text());
            var name_z: [161]u8 = undefined;
            c.gtk_widget_set_tooltip_text(row.button, place.name.z(&name_z));
            var buf: [200]u8 = undefined;
            const sep: []const u8 = if (place.kind.len != 0 and place.where.len != 0) " \u{00B7} " else "";
            // The two nearest parts of where it is: the rest is on the card, and a row has no room for it.
            var where_buf: [200]u8 = undefined;
            ui.setText(row.sub, std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ place.kind.text(), sep, world.rowWhere(&found, i, &where_buf) }) catch "");
            c.gtk_widget_set_visible(row.dist, @intFromBool(from != null));
            if (from) |at| ui.setText(row.dist, prefs.distanceText(&buf, world.metres(at.lat, at.lon, place.lat, place.lon), units));
        }
        c.gtk_widget_set_visible(self.results, @intFromBool(found.len != 0));
        // Said above the rows whenever they come from the downloaded maps, so nobody takes them for the world's answer.
        c.gtk_widget_set_visible(self.local_note, @intFromBool(found.len != 0 and found.local));
    }

    fn showTools(self: *Panel) anyerror!void {
        const w = &self.app.world;
        const moved = try w.moved.get();
        const many = (try w.rows.get()).len > 1;
        c.gtk_widget_set_visible(self.here, @intFromBool(moved));
        c.gtk_widget_set_visible(self.all, @intFromBool(many));
        c.gtk_widget_set_visible(self.tools, @intFromBool(moved or many));
    }

    fn showRecents(self: *Panel) anyerror!void {
        const w = &self.app.world;
        const on = try w.listing.get() == .recents;
        c.gtk_widget_set_visible(self.recents, @intFromBool(on));
        if (!on) return;
        var guard = try w.book.field(.recents).read();
        defer guard.deinit();
        const texts = guard.value.slice();
        for (&self.recent_rows, 0..) |row, i| {
            c.gtk_widget_set_visible(row.box, @intFromBool(i < texts.len));
            if (i < texts.len) ui.setText(row.text, texts[i].text());
        }
    }

    /// One row per saved place. They change when a place is saved or taken
    /// out, which is seldom, so the rows are simply made again.
    fn showSaved(self: *Panel) anyerror!void {
        const w = &self.app.world;
        const on = try self.app.browse.list_mode.get() == .saved;
        var guard = try w.book.field(.saved).read();
        defer guard.deinit();
        const places = guard.value.slice();
        // The highlight never points at a row about to go.
        while (c.gtk_widget_get_first_child(self.saved_list)) |child| c.gtk_box_remove(@ptrCast(self.saved_list), child);
        // Saved pins are listed with them: both are places of the user's own choosing.
        var pins = try self.app.tools.pins.read();
        defer pins.deinit();
        var kept: usize = 0;
        for (pins.value.list.slice()) |*pin| kept += @intFromBool(pin.saved);
        // A place kept only for a guide, Home or Work is not one of the Saved.
        for (places) |*entry| kept += @intFromBool(entry.starred);
        c.gtk_widget_set_visible(self.saved, @intFromBool(on and kept != 0));
        if (!on) return;
        for (pins.value.list.slice()) |*pin| {
            if (!pin.saved) continue;
            const row = button("world-row");
            const inside = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 9);
            const dot = ui.label("\u{25CF}", "world-pin-dot");
            c.gtk_widget_set_valign(dot, c.GTK_ALIGN_START);
            ui.append(inside, dot);
            const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 1);
            c.gtk_widget_set_hexpand(text, 1);
            const name = line("row-name");
            ui.setText(name, pin.title());
            ui.append(text, name);
            var buf: [260]u8 = undefined;
            const sub = line("dim");
            // The note first: it is what the user wrote to know the pin by.
            const about: []const u8 = if (pin.note.len != 0) pin.note.text() else if (pin.name.len != 0 and pin.address.len != 0) pin.address.text() else "";
            const sep: []const u8 = if (about.len != 0) " \u{00B7} " else "";
            ui.setText(sub, std.fmt.bufPrint(&buf, "Pin{s}{s}", .{ sep, about }) catch "Pin");
            ui.append(text, sub);
            ui.append(inside, text);
            c.gtk_button_set_child(@ptrCast(row), inside);
            setIndex(row, pin.id);
            ui.connect(row, "clicked", onSavedPin, self);
            ui.append(self.saved_list, row);
        }
        for (places, 0..) |*entry, i| {
            if (!entry.starred) continue;
            const row = button("world-row");
            const inside = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 9);
            const star = ui.label("\u{2605}", "world-star");
            c.gtk_widget_set_valign(star, c.GTK_ALIGN_START);
            ui.append(inside, star);
            const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 1);
            c.gtk_widget_set_hexpand(text, 1);
            const name = line("row-name");
            ui.setText(name, entry.place.name.text());
            ui.append(text, name);
            var buf: [200]u8 = undefined;
            const sep: []const u8 = if (entry.place.kind.len != 0 and entry.place.where.len != 0) " \u{00B7} " else "";
            const sub = line("dim");
            ui.setText(sub, std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ entry.place.kind.text(), sep, entry.place.where.text() }) catch "");
            ui.append(text, sub);
            ui.append(inside, text);
            c.gtk_button_set_child(@ptrCast(row), inside);
            setIndex(row, i);
            ui.connect(row, "clicked", onSaved, self);
            ui.append(self.saved_list, row);
        }
    }

    fn showCursor(self: *Panel) anyerror!void {
        const w = &self.app.world;
        const at = try w.cursor.get();
        const listing = try w.listing.get();
        const next: ?*c.GtkWidget = if (at) |i| switch (listing) {
            .none => null,
            .results => if (i < self.rows.len) self.rows[i].button else null,
            .recents => if (i < self.recent_rows.len) self.recent_rows[i].button else null,
        } else null;
        if (self.lit) |old| c.gtk_widget_remove_css_class(old, "cursor");
        if (next) |row| c.gtk_widget_add_css_class(row, "cursor");
        self.lit = next;
    }

    // ---- handlers ----

    fn onSavedPin(button_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const id: u32 = @intCast(indexOf(button_));
        const t = &self.app.tools;
        const pin = (t.pinById(id) catch null) orelse return;
        ui.report(t.openPin(id));
        ui.report(self.app.camera.jumpTo(pin.lat, pin.lon, 16));
    }

    /// Enter with the highlight on a row. False when there is no highlight.
    pub fn activate(self: *Panel) bool {
        const w = &self.app.world;
        const at = (w.cursor.getUntracked() catch null) orelse return false;
        switch (w.listing.getUntracked() catch .none) {
            .none => return false,
            .results => ui.report(w.choose(at)),
            .recents => self.again(at),
        }
        return true;
    }

    /// Puts a recent search back in the box and sends it.
    fn again(self: *Panel, index: usize) void {
        const w = &self.app.world;
        const book = w.book.getUntracked() catch return;
        if (index >= book.recents.len) return;
        const text = book.recents.slice()[index];
        var text_z: [121]u8 = undefined;
        c.gtk_editable_set_text(@ptrCast(self.entry), text.z(&text_z));
        c.gtk_editable_set_position(@ptrCast(self.entry), -1);
        ui.report(w.typed(text.text()));
        ui.report(w.ask());
    }

    fn onAskHere(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.world.askHere());
    }

    fn onAsk(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.world.askAgain());
    }

    fn onAll(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.world.frameAll());
    }

    fn onRow(row: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.world.choose(indexOf(row)));
    }

    fn onRecent(row: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        of(data).again(indexOf(row));
    }

    fn onForget(row: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.world.forget(indexOf(row)));
    }

    fn onForgetAll(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.world.forgetAll());
    }

    fn onSaved(row: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const w = &of(data).app.world;
        const book = w.book.getUntracked() catch return;
        const index = indexOf(row);
        if (index < book.saved.len) ui.report(w.visit(book.saved.slice()[index].place));
    }
};

/// The card for a place anywhere in the world. It opens complete from what is
/// already known; what the place's own record adds arrives below the buttons,
/// so nothing under the pointer moves.
pub const Card = struct {
    pub const width = 300;
    const View = @import("places/WorldCard.zui");
    const Embedded = @import("../zui_embed.zig").Embedded;
    const Vec = @import("reactive_stores").Vec;

    app: *App,
    window: *c.GtkWidget,
    root: *c.GtkWidget,
    embedded: Embedded = .{},
    owner: ?g.Owner = null,
    keeper: guides_ui.Keeper = undefined,
    note_timer: c.guint = 0,

    fn subject(ctx: *anyopaque) anyerror!guides_mod.Subject {
        const self: *Card = @ptrCast(@alignCast(ctx));
        const card = try self.app.world.card.get() orelse return .none;
        return .{ .place = card.place };
    }

    pub fn build(self: *Card, app: *App, window: *c.GtkWidget) void {
        self.* = .{
            .app = app,
            .window = window,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
        };
        // The shell moves this frame between maps, adding under-title on the
        // comparison map. Constrain its width even for very long place names.
        ui.addClass(self.root, "card");
        ui.addClass(self.root, "details");
        ui.addClass(self.root, "world-card");
        c.gtk_widget_set_halign(self.root, c.GTK_ALIGN_START);
        c.gtk_widget_set_valign(self.root, c.GTK_ALIGN_START);
        c.gtk_widget_set_size_request(self.root, width + 24, -1);
        c.gtk_widget_set_visible(self.root, 0);
    }

    pub fn watch(self: *Card) !void {
        const owner = try self.app.owner.child();
        errdefer owner.deinit();
        const content = try self.embedded.open(self.app, View, try self.props(owner));
        errdefer self.embedded.close();

        ui.append(self.root, content);
        // These top-level nodes are permanent. Keep the shared guide menu
        // outside all dynamic ranges. Tier 1 lacks equal columns, character
        // limits and natural scroll height, so set those once at the GTK edge.
        c.gtk_box_set_spacing(@ptrCast(content), 3);
        var child = c.gtk_widget_get_first_child(content);
        while (child) |widget| : (child = c.gtk_widget_get_next_sibling(widget)) {
            if (c.gtk_widget_has_css_class(widget, "guide-picker") != 0) {
                self.keeper.build(self.app, self, subject);
                ui.append(widget, self.keeper.root);
                try self.keeper.watch(owner);
            } else if (c.gtk_widget_has_css_class(widget, "world-actions") != 0) {
                c.gtk_box_set_homogeneous(@ptrCast(widget), 1);
            } else if (c.gtk_widget_has_css_class(widget, "world-heading") != 0) {
                c.gtk_label_set_max_width_chars(@ptrCast(c.gtk_widget_get_first_child(widget)), 10);
            } else if (c.gtk_widget_has_css_class(widget, "kind") != 0) {
                c.gtk_label_set_max_width_chars(@ptrCast(widget), 20);
            } else if (c.gtk_widget_has_css_class(widget, "world-facts") != 0) {
                c.gtk_scrolled_window_set_propagate_natural_height(@ptrCast(widget), 1);
            }
        }
        _ = try g.RenderEffect.new(owner, self, show);
        self.owner = owner;
    }

    pub fn deinit(self: *Card) void {
        if (self.note_timer != 0) _ = c.g_source_remove(self.note_timer);
        self.note_timer = 0;
        if (self.owner) |owner| {
            self.releaseFocus();
            owner.deinit();
        }
        self.owner = null;
        self.embedded.close();
    }

    // Clear the paned window's focus chain before a focused branch disappears.
    fn releaseFocus(self: *Card) void {
        const focus = c.gtk_window_get_focus(@ptrCast(self.window)) orelse return;
        if (c.gtk_widget_is_ancestor(focus, self.root) != 0)
            c.gtk_window_set_focus(@ptrCast(self.window), null);
    }

    fn show(self: *Card) anyerror!void {
        c.gtk_widget_set_visible(self.root, @intFromBool(try self.app.world.card.get() != null));
    }

    fn props(self: *Card, owner: g.Owner) !View.Props {
        return .{
            .place = try .new(owner, self, placeInfo),
            .details = try .new(owner, self, detailsInfo),
            .saved = self.app.world.card_saved,
            .save_text = try .new(owner, self, saveText),
            .note = try .new(owner, self, note),
            .on_action = try .init(owner, Target{ .card = self }, act),
        };
    }

    fn text(value: anytype) Vec(u8, value.bytes.len) {
        return .{ .buffer = value.bytes, .len = value.len };
    }

    fn placeInfo(self: *Card) anyerror!View.Place {
        const card = try self.app.world.card.get();
        const place: world.Place = if (card) |opened| opened.place else .{};
        const near = world.nearestParts(place.where.text(), 2);
        var location = place.address;
        if (location.len == 0 and near.len != place.where.len) location.set(place.where.text());
        return .{
            .name = text(place.name),
            .kind = text(place.kind),
            .near = .{ .buffer = place.where.bytes, .len = near.len },
            .location = text(location),
            .lat = place.lat,
            .lon = place.lon,
            .coordinates_only = place.osm == null and place.address.len == 0 and std.mem.eql(u8, place.kind.text(), "Coordinates"),
            .has_address = place.address.len != 0,
        };
    }

    fn detailsInfo(self: *Card) anyerror!View.Details {
        const w = &self.app.world;
        const facts = try w.facts.get();
        const known: world.Facts = if (facts == .ready) facts.ready else .{};
        return .{
            .status = switch (facts) {
                .loading => .loading,
                .unavailable => .unavailable,
                .ready => .ready,
                .none => status: {
                    const card = try w.card.get() orelse break :status .map_only;
                    if (card.place.osm == null)
                        break :status if (std.mem.eql(u8, card.place.kind.text(), "Coordinates")) .coordinates else .map_only;
                    if (try self.app.prefs.offline_only.get()) break :status .offline;
                    break :status if (w.backend == null) .no_service else .ready;
                },
            },
            .website = text(known.website),
            .hours = text(known.hours),
            .phone = text(known.phone),
            .cuisine = text(known.cuisine),
            .wheelchair = text(known.wheelchair),
            .address = text(known.address),
        };
    }

    fn saveText(self: *Card) anyerror!View.Save {
        const saving = try self.app.saving.now.get();
        const in_file = held: {
            const card = try self.app.world.card.get() orelse break :held false;
            const id = try self.app.world.keptAs(card.place.id()) orelse break :held false;
            break :held id < (try self.app.saving.in_file.get()).places;
        };
        return .{
            .label = std.mem.span(saving.savedLabel(in_file)),
            .tip = std.mem.span(saving.tip(in_file, "Remove from your saved places")),
        };
    }

    fn note(self: *Card) anyerror!View.Note {
        return switch (try self.app.world.note.get()) {
            inline else => |value| @field(View.Note, @tagName(value)),
        };
    }

    const Target = struct { card: *Card };

    fn act(target: Target, action: View.Action) anyerror!void {
        const self = target.card;
        const w = &self.app.world;
        const card = try w.card.getUntracked() orelse return;
        const place = &card.place;
        switch (action) {
            .close => ui.report(w.close()),
            .save => {
                const kept = w.toggleSaved() catch |err| return ui.report(err);
                if (!kept) self.say(.book_full, 6000);
            },
            .retry => {
                self.releaseFocus();
                ui.report(w.retryDetails());
            },
            .to, .from => ui.report(self.app.directions(if (action == .to) .end else .start, place.lat, place.lon, place.name.text())),
            .copy_coords => {
                var buf: [64]u8 = undefined;
                const coords = try std.fmt.bufPrintSentinel(&buf, "{d:.5}, {d:.5}", .{ place.lat, place.lon }, 0);
                self.copy(coords.ptr, .copied_coordinates);
            },
            .copy_address, .website => {
                const facts = try w.facts.getUntracked();
                const known: world.Facts = if (facts == .ready) facts.ready else .{};
                if (action == .copy_address) {
                    const address = if (place.address.len != 0) &place.address else &known.address;
                    var buf: [161]u8 = undefined;
                    if (address.len != 0) self.copy(address.z(&buf), .copied_address);
                } else if (known.website.len != 0) {
                    var buf: [201]u8 = undefined;
                    self.openWebsite(known.website.z(&buf));
                }
            },
        }
    }

    fn copy(self: *Card, value: [*:0]const u8, message: world.Note) void {
        c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(self.window), value);
        self.say(message, 1600);
    }

    fn openWebsite(self: *Card, uri: [*:0]const u8) void {
        const launcher = c.gtk_uri_launcher_new(uri);
        defer c.g_object_unref(launcher);
        c.gtk_uri_launcher_launch(launcher, @ptrCast(self.window), null, null, null);
    }

    fn say(self: *Card, message: world.Note, ms: c.guint) void {
        ui.report(self.app.world.note.set(message));
        if (self.note_timer != 0) _ = c.g_source_remove(self.note_timer);
        self.note_timer = c.g_timeout_add(ms, onNoteDone, self);
    }

    fn onNoteDone(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Card = @ptrCast(@alignCast(data.?));
        self.note_timer = 0;
        ui.report(self.app.world.note.set(.none));
        return 0;
    }
};
