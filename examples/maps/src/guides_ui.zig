//! What the window shows of guides, Home and Work: the row of two at the top
//! of the sidebar, the Guides tab with its list and the page of one guide, and
//! the "Add to…" button every card carries.
//!
//! Handlers write through `guides.Guides`; every label, row and tick here is
//! set by an effect that reads the stores. A row is bound to its guide or its
//! entry by that one's own number, so it follows it through any reordering.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const state = @import("state.zig");
const ui = @import("ui.zig");
const guides = @import("guides.zig");
const world = @import("world.zig");
const App = state.App;

/// Words printed into a buffer for a C call; nothing when they do not fit.
fn zs(buf: []u8, comptime fmt: []const u8, args: anytype) [*:0]const u8 {
    const out: [:0]const u8 = std.fmt.bufPrintSentinel(buf, fmt, args, 0) catch "";
    return out.ptr;
}

/// How many bytes the words took; none when they do not fit.
fn put(buf: []u8, comptime fmt: []const u8, args: anytype) usize {
    const out = std.fmt.bufPrint(buf, fmt, args) catch return 0;
    return out.len;
}

fn idOf(widget: anytype) u32 {
    return @intCast(@intFromPtr(c.g_object_get_data(@ptrCast(@alignCast(widget)), "zk-id")));
}

fn setId(widget: *c.GtkWidget, id: u32) void {
    c.g_object_set_data(@ptrCast(widget), "zk-id", @ptrFromInt(@as(usize, id)));
}

/// A button that leaves the keyboard where it was.
fn plain(class: [*:0]const u8) *c.GtkWidget {
    const w = ui.widget(c.gtk_button_new());
    ui.addClass(w, class);
    c.gtk_widget_set_focus_on_click(w, 0);
    return w;
}

/// A line that is cut short with an ellipsis and never asks its parent to grow.
fn short(class: ?[*:0]const u8) *c.GtkWidget {
    const w = ui.label("", class);
    c.gtk_label_set_ellipsize(@ptrCast(w), c.PANGO_ELLIPSIZE_END);
    c.gtk_label_set_max_width_chars(@ptrCast(w), 6);
    c.gtk_widget_set_halign(w, c.GTK_ALIGN_FILL);
    c.gtk_widget_set_hexpand(w, 1);
    return w;
}

fn wrapped(class: ?[*:0]const u8) *c.GtkWidget {
    const w = ui.label("", class);
    c.gtk_label_set_wrap(@ptrCast(w), 1);
    c.gtk_label_set_wrap_mode(@ptrCast(w), c.PANGO_WRAP_WORD_CHAR);
    c.gtk_label_set_max_width_chars(@ptrCast(w), 10);
    c.gtk_widget_set_halign(w, c.GTK_ALIGN_FILL);
    c.gtk_widget_set_hexpand(w, 1);
    return w;
}

fn setEntryText(entry: *c.GtkWidget, text: []const u8) void {
    var buf: [256]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{text}, 0) catch return;
    c.gtk_editable_set_text(@ptrCast(entry), z.ptr);
}

/// A guide's symbol in its colour, as markup for a label.
fn badge(buf: []u8, guide: *const guides.Guide) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "<span foreground=\"{s}\">{s}</span>", .{
        guides.colours[guide.colour % guides.colours.len], guides.symbols[guide.symbol % guides.symbols.len],
    }, 0) catch "";
}

/// Home and Work, in one row at the top of the sidebar. Each is a picture and
/// a word. Set, one click shows it on the map; not set, it reads "Set Home"
/// and one click offers what to set it to.
pub const Spots = struct {
    app: *App,
    root: *c.GtkWidget,
    items: [2]Item = undefined,

    const Item = struct {
        owner: *Spots,
        spot: guides.Spot,
        main: *c.GtkWidget,
        icon: *c.GtkWidget,
        word: *c.GtkWidget,
        more: *c.GtkWidget,
        popover: *c.GtkWidget,
        use_open: *c.GtkWidget,
        use_open_text: *c.GtkWidget,
        use_middle: *c.GtkWidget,
        clear: *c.GtkWidget,
        hint: *c.GtkWidget,
    };

    pub fn build(self: *Spots, app: *App) void {
        self.* = .{ .app = app, .root = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6) };
        ui.addClass(self.root, "spots");
        // Set by hand, or the buttons inside would stretch the whole sidebar.
        c.gtk_widget_set_hexpand(self.root, 0);
        c.gtk_box_set_homogeneous(@ptrCast(self.root), 1);
        for (&self.items, [_]guides.Spot{ .home, .work }) |*item, spot| {
            item.* = .{
                .owner = self,
                .spot = spot,
                .main = plain("spot"),
                .icon = ui.widget(c.gtk_drawing_area_new()),
                .word = short(null),
                .more = plain("spot-more"),
                .popover = ui.widget(c.gtk_popover_new()),
                .use_open = plain("item"),
                .use_open_text = short(null),
                .use_middle = plain("item"),
                .clear = plain("item"),
                .hint = wrapped("dim"),
            };
            const pair = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 0);
            ui.addClass(pair, "linked");
            const inside = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
            c.gtk_widget_set_size_request(item.icon, 16, 16);
            c.gtk_widget_set_valign(item.icon, c.GTK_ALIGN_CENTER);
            c.gtk_drawing_area_set_draw_func(@ptrCast(item.icon), onDrawIcon, item, null);
            ui.append(inside, item.icon);
            c.gtk_label_set_xalign(@ptrCast(item.word), 0);
            ui.append(inside, item.word);
            c.gtk_button_set_child(@ptrCast(item.main), inside);
            c.gtk_widget_set_hexpand(item.main, 1);
            ui.connect(item.main, "clicked", onMain, item);
            ui.append(pair, item.main);
            c.gtk_button_set_label(@ptrCast(item.more), "\u{22EF}");
            ui.connect(item.more, "clicked", onMore, item);
            ui.append(pair, item.more);
            ui.append(self.root, pair);

            const menu = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
            ui.addClass(menu, "menu");
            c.gtk_widget_set_size_request(menu, 250, -1);
            c.gtk_label_set_xalign(@ptrCast(item.use_open_text), 0);
            c.gtk_button_set_child(@ptrCast(item.use_open), item.use_open_text);
            ui.connect(item.use_open, "clicked", onUseOpen, item);
            ui.append(menu, item.use_open);
            c.gtk_button_set_label(@ptrCast(item.use_middle), "Use the Middle of the Map");
            ui.connect(item.use_middle, "clicked", onUseMiddle, item);
            ui.append(menu, item.use_middle);
            ui.connect(item.clear, "clicked", onClear, item);
            ui.append(menu, item.clear);
            for ([_]*c.GtkWidget{ item.use_middle, item.clear }) |button| {
                if (c.gtk_button_get_child(@ptrCast(button))) |text| c.gtk_label_set_xalign(@ptrCast(text), 0);
            }
            ui.addClass(item.hint, "spot-hint");
            ui.append(menu, item.hint);
            c.gtk_popover_set_child(@ptrCast(item.popover), menu);
            c.gtk_widget_set_parent(item.popover, item.main);
            c.gtk_popover_set_position(@ptrCast(item.popover), c.GTK_POS_BOTTOM);
        }
    }

    pub fn watch(self: *Spots) !void {
        for (&self.items) |*item| {
            _ = try g.RenderEffect.new(self.app.owner, item, show);
            _ = try g.RenderEffect.new(self.app.owner, item, showMenu);
        }
    }

    /// Before the sidebar's widgets go.
    pub fn deinit(self: *Spots) void {
        for (&self.items) |*item| c.gtk_widget_unparent(item.popover);
    }

    fn itemOf(data: ?*anyopaque) *Item {
        return @ptrCast(@alignCast(data.?));
    }

    fn show(item: *Item) anyerror!void {
        const all = &item.owner.app.guides;
        const word = item.spot.word();
        const at = try all.at(item.spot);
        c.gtk_widget_set_visible(item.more, @intFromBool(at != null));
        if (at) |ref| {
            ui.setText(item.word, word);
            c.gtk_widget_remove_css_class(item.main, "unset");
            var tip: [260]u8 = undefined;
            const shown = try all.shown(ref);
            const name: []const u8 = if (shown) |s| s.name.text() else "";
            const text = std.fmt.bufPrintSentinel(&tip, "Show {s} on the map: {s}", .{ word, name }, 0) catch "";
            c.gtk_widget_set_tooltip_text(item.main, text.ptr);
        } else {
            ui.setTextFmt(item.word, "Set {s}", .{word});
            c.gtk_widget_add_css_class(item.main, "unset");
            c.gtk_widget_set_tooltip_text(item.main, if (item.spot == .home) "Choose the place that is Home" else "Choose the place that is Work");
        }
        var name: [32]u8 = undefined;
        ui.a11yName(item.main, zs(&name, "{s}{s}", .{ if (at == null) "Set " else "", word }));
        ui.a11yName(item.more, zs(&name, "Change or clear {s}", .{word}));
        c.gtk_widget_set_tooltip_text(item.more, zs(&name, "Change or clear {s}", .{word}));
        c.gtk_widget_queue_draw(item.icon);
    }

    fn showMenu(item: *Item) anyerror!void {
        const all = &item.owner.app.guides;
        const word = item.spot.word();
        const subject = try all.openSubject();
        const already = try all.is(item.spot, subject);
        c.gtk_widget_set_visible(item.use_open, @intFromBool(subject != .none and !already));
        if (subject != .none) {
            const name = try all.nameOf(subject);
            ui.setTextFmt(item.use_open_text, "Use \u{201C}{s}\u{201D}", .{name.text()});
        }
        const set = try all.at(item.spot) != null;
        c.gtk_widget_set_visible(item.clear, @intFromBool(set));
        var buf: [200]u8 = undefined;
        c.gtk_button_set_label(@ptrCast(item.clear), zs(&buf, "Clear {s}", .{word}));
        if (c.gtk_button_get_child(@ptrCast(item.clear))) |text| c.gtk_label_set_xalign(@ptrCast(text), 0);
        ui.setTextFmt(item.hint, "Or open any place or pin, or right-click the map, and choose Set as {s}.", .{word});
    }

    fn onMain(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const item = itemOf(data);
        const all = &item.owner.app.guides;
        const at = all.store.getUntracked() catch return;
        const ref = (if (item.spot == .home) at.home else at.work) orelse return c.gtk_popover_popup(@ptrCast(item.popover));
        ui.report(all.go(ref));
    }

    fn onMore(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        c.gtk_popover_popup(@ptrCast(itemOf(data).popover));
    }

    fn onUseOpen(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const item = itemOf(data);
        const all = &item.owner.app.guides;
        c.gtk_popover_popdown(@ptrCast(item.popover));
        const subject = all.openSubject() catch return;
        ui.report(discard(all.set(item.spot, subject)));
    }

    fn onUseMiddle(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const item = itemOf(data);
        const app = item.owner.app;
        c.gtk_popover_popdown(@ptrCast(item.popover));
        const at = (app.middle() catch return) orelse return;
        ui.report(discard(app.guides.set(item.spot, .{ .place = .fromCoordinates(at.lat, at.lon) })));
    }

    fn onClear(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const item = itemOf(data);
        c.gtk_popover_popdown(@ptrCast(item.popover));
        ui.report(item.owner.app.guides.clear(item.spot));
    }

    /// A house, or a case with a handle: drawn, so they look the same on every machine.
    fn onDrawIcon(area: [*c]c.GtkDrawingArea, cr: ?*c.cairo_t, w: c_int, h: c_int, data: ?*anyopaque) callconv(.c) void {
        const item = itemOf(data);
        var ink: c.GdkRGBA = undefined;
        c.gtk_widget_get_color(ui.widget(area), &ink);
        c.cairo_set_source_rgba(cr, ink.red, ink.green, ink.blue, ink.alpha);
        drawSpot(cr.?, item.spot, @as(f64, @floatFromInt(w)) / 2, @as(f64, @floatFromInt(h)) / 2, @as(f64, @floatFromInt(@min(w, h))) / 16);
    }
};

/// Draws Home's house or Work's case around a middle, `k` pixels to the unit, in the colour set.
pub fn drawSpot(cr: *c.cairo_t, spot: guides.Spot, x: f64, y: f64, k: f64) void {
    switch (spot) {
        .home => {
            // Roof and walls in one outline, with a door cut out by the even-odd rule.
            c.cairo_move_to(cr, x, y - 7 * k);
            c.cairo_line_to(cr, x + 7.5 * k, y - 0.5 * k);
            c.cairo_line_to(cr, x + 5.5 * k, y - 0.5 * k);
            c.cairo_line_to(cr, x + 5.5 * k, y + 6.5 * k);
            c.cairo_line_to(cr, x - 5.5 * k, y + 6.5 * k);
            c.cairo_line_to(cr, x - 5.5 * k, y - 0.5 * k);
            c.cairo_line_to(cr, x - 7.5 * k, y - 0.5 * k);
            c.cairo_close_path(cr);
            c.cairo_rectangle(cr, x - 1.5 * k, y + 2 * k, 3 * k, 4.5 * k);
        },
        .work => {
            c.cairo_rectangle(cr, x - 7 * k, y - 3 * k, 14 * k, 9.5 * k);
            // The handle: a frame above the case.
            c.cairo_rectangle(cr, x - 3.5 * k, y - 6.5 * k, 7 * k, 3.5 * k);
            c.cairo_rectangle(cr, x - 2 * k, y - 5 * k, 4 * k, 2 * k);
            // The clasp line.
            c.cairo_rectangle(cr, x - 7 * k, y + 0.5 * k, 14 * k, 1.2 * k);
        },
    }
    c.cairo_set_fill_rule(cr, c.CAIRO_FILL_RULE_EVEN_ODD);
    c.cairo_fill(cr);
}

fn discard(result: anyerror!bool) anyerror!void {
    _ = try result;
}

/// The button a card carries for keeping its place: in a guide, as Home, as
/// Work. Under it, one line says where the place is kept already.
pub const Keeper = struct {
    app: *App,
    ctx: *anyopaque,
    subject: *const fn (*anyopaque) anyerror!guides.Subject,
    root: *c.GtkWidget,
    button: *c.GtkWidget,
    line: *c.GtkWidget,
    popover: *c.GtkWidget,
    list: *c.GtkWidget,
    notice: *c.GtkWidget,

    pub fn build(self: *Keeper, app: *App, ctx: *anyopaque, subject: *const fn (*anyopaque) anyerror!guides.Subject) void {
        self.* = .{
            .app = app,
            .ctx = ctx,
            .subject = subject,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 4),
            .button = ui.widget(c.gtk_menu_button_new()),
            .line = wrapped("keeper-line"),
            .popover = ui.widget(c.gtk_popover_new()),
            .list = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .notice = wrapped("dim"),
        };
        ui.addClass(self.root, "keeper");
        c.gtk_widget_set_hexpand(self.root, 0);
        c.gtk_menu_button_set_label(@ptrCast(self.button), "Add to Guide, Home or Work");
        c.gtk_widget_set_tooltip_text(self.button, "Put this in a guide, or make it Home or Work");
        ui.addClass(self.button, "keeper-button");
        const menu = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
        ui.addClass(menu, "menu");
        c.gtk_widget_set_size_request(menu, 250, -1);
        ui.append(menu, self.list);
        ui.addClass(self.notice, "spot-hint");
        c.gtk_widget_set_visible(self.notice, 0);
        ui.append(menu, self.notice);
        c.gtk_popover_set_child(@ptrCast(self.popover), menu);
        c.gtk_menu_button_set_popover(@ptrCast(self.button), self.popover);
        ui.append(self.root, self.button);
        c.gtk_widget_set_visible(self.line, 0);
        ui.append(self.root, self.line);
    }

    pub fn watch(self: *Keeper, owner: g.Owner) !void {
        _ = try g.RenderEffect.new(owner, self, show);
    }

    fn of(data: ?*anyopaque) *Keeper {
        return @ptrCast(@alignCast(data.?));
    }

    /// The menu's rows and the line under the button. The whole library is
    /// read: any guide made, renamed or changed is a change here.
    fn show(self: *Keeper) anyerror!void {
        const all = &self.app.guides;
        const subject = try self.subject(self.ctx);
        c.gtk_widget_set_visible(self.root, @intFromBool(subject != .none));
        while (c.gtk_widget_get_first_child(self.list)) |child| c.gtk_box_remove(@ptrCast(self.list), child);
        if (subject == .none) return;
        const ref = try all.refOf(subject);
        var guard = try all.store.read();
        defer guard.deinit();
        const lib = guard.value;
        const uses: guides.Uses = if (ref) |known| lib.uses(known) else .{};

        var said: [600]u8 = undefined;
        var n: usize = 0;
        for ([_]guides.Spot{ .home, .work }) |spot| {
            const on = if (spot == .home) uses.home else uses.work;
            const row = plain("item");
            var text: [48]u8 = undefined;
            c.gtk_button_set_label(@ptrCast(row), zs(&text, "{s}{s}", .{ if (on) "\u{2713} " else "Set as ", spot.word() }));
            if (c.gtk_button_get_child(@ptrCast(row))) |label| c.gtk_label_set_xalign(@ptrCast(label), 0);
            c.gtk_widget_set_tooltip_text(row, if (on) "Click to clear" else null);
            setId(row, @backingInt(spot));
            ui.connect(row, "clicked", onSpot, self);
            ui.append(self.list, row);
            if (on) n += put(said[n..], "{s}{s}", .{ if (n != 0) " \u{00B7} " else "", spot.word() });
        }
        ui.append(self.list, ui.widget(c.gtk_separator_new(c.GTK_ORIENTATION_HORIZONTAL)));
        var in_any = false;
        for (lib.list.slice()) |*guide| {
            const on = if (ref) |known| guide.has(known) != null else false;
            const row = plain("item");
            const inside = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 7);
            const tick = ui.label(if (on) "\u{2713}" else "", "keeper-tick");
            c.gtk_widget_set_size_request(tick, 12, -1);
            ui.append(inside, tick);
            const mark = ui.label("", null);
            var markup: [96]u8 = undefined;
            c.gtk_label_set_markup(@ptrCast(mark), badge(&markup, guide).ptr);
            ui.append(inside, mark);
            const name = short(null);
            c.gtk_label_set_xalign(@ptrCast(name), 0);
            ui.setText(name, guide.name.text());
            ui.append(inside, name);
            c.gtk_button_set_child(@ptrCast(row), inside);
            c.gtk_widget_set_tooltip_text(row, if (on) "Take it out of this guide" else "Add it to this guide");
            setId(row, guide.id);
            ui.connect(row, "clicked", onGuide, self);
            ui.append(self.list, row);
            if (on) {
                n += put(said[n..], "{s}{s}", .{ if (n == 0) "In " else if (in_any) ", " else " \u{00B7} In ", guide.name.text() });
                in_any = true;
            }
        }
        const fresh = plain("item");
        c.gtk_button_set_label(@ptrCast(fresh), "New Guide with This\u{2026}");
        if (c.gtk_button_get_child(@ptrCast(fresh))) |label| c.gtk_label_set_xalign(@ptrCast(label), 0);
        ui.connect(fresh, "clicked", onNew, self);
        ui.append(self.list, fresh);

        c.gtk_widget_set_visible(self.line, @intFromBool(n != 0));
        ui.setText(self.line, said[0..n]);
        const notice = try all.notice.get();
        c.gtk_widget_set_visible(self.notice, @intFromBool(notice != .none));
        ui.setText(self.notice, noticeText(notice));
    }

    fn current(self: *Keeper) ?guides.Subject {
        // Asked from a click, where nothing is listening: the read binds nothing.
        const subject = self.subject(self.ctx) catch return null;
        return if (subject == .none) null else subject;
    }

    fn onSpot(row: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const all = &self.app.guides;
        const spot: guides.Spot = @fromBackingInt(@intCast(idOf(row)));
        const subject = self.current() orelse return;
        const on = all.is(spot, subject) catch return;
        // Done in one click: the line under the button says what it is now.
        c.gtk_menu_button_popdown(@ptrCast(self.button));
        if (on) ui.report(all.clear(spot)) else ui.report(discard(all.set(spot, subject)));
    }

    fn onGuide(row: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const subject = self.current() orelse return;
        ui.report(self.app.guides.toggle(idOf(row), subject));
    }

    fn onNew(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const subject = self.current() orelse return;
        c.gtk_menu_button_popdown(@ptrCast(self.button));
        ui.report(self.app.guides.createWith(subject));
    }
};

fn noticeText(notice: guides.Notice) []const u8 {
    return switch (notice) {
        .none => "",
        .guides_full => "There is no room for another guide. Delete one you no longer need first.",
        .guide_full => "This guide is full. Take a place out of it first.",
        .places_full => "There is no room to keep another place. Take one out of a guide or out of Saved first.",
    };
}

/// The Guides tab: the list of guides, or the page of the one that is open.
pub const Panel = struct {
    app: *App,
    root: *c.GtkWidget,
    // The list of guides.
    index: *c.GtkWidget,
    rows: *c.GtkWidget,
    empty: *c.GtkWidget,
    fresh: *c.GtkWidget,
    notice: *c.GtkWidget,
    guide_rows: [guides.max_guides]GuideRow = undefined,
    rows_owner: ?g.Owner = null,
    // The page of one guide.
    page: *c.GtkWidget,
    back: *c.GtkWidget,
    mark: *c.GtkWidget,
    name: *c.GtkWidget,
    count: *c.GtkWidget,
    offline: *c.GtkWidget,
    entries: *c.GtkWidget,
    scroller: *c.GtkWidget,
    hollow: *c.GtkWidget,
    delete: *c.GtkWidget,
    entry_rows: [guides.max_entries]EntryRow = undefined,
    entries_owner: ?g.Owner = null,
    /// The guide the page was last built for.
    paged: ?u32 = null,
    /// Delete was pressed once and waits to be pressed again.
    confirming: bool = false,
    filling: bool = false,

    const GuideRow = struct { panel: *Panel, id: u32, mark: *c.GtkWidget, name: *c.GtkWidget, count: *c.GtkWidget };
    const EntryRow = struct { panel: *Panel, guide: u32, id: u32, ref: guides.Ref, name: *c.GtkWidget, about: *c.GtkWidget, note: *c.GtkWidget };

    pub fn build(self: *Panel, app: *App) void {
        self.* = .{
            .app = app,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .index = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .rows = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .empty = wrapped("guides-empty"),
            .fresh = plain("world-tool"),
            .notice = wrapped("guides-notice"),
            .page = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .back = plain("guide-back"),
            .mark = ui.label("", "guide-mark"),
            .name = ui.widget(c.gtk_entry_new()),
            .count = short("count"),
            .offline = wrapped("guides-notice"),
            .entries = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .scroller = ui.widget(c.gtk_scrolled_window_new()),
            .hollow = wrapped("guides-empty"),
            .delete = plain("world-tool"),
        };
        ui.addClass(self.root, "guides");
        c.gtk_widget_set_vexpand(self.root, 1);
        c.gtk_widget_set_hexpand(self.root, 0);

        ui.a11yName(self.rows, "Guides");
        ui.append(self.index, self.rows);
        ui.setText(self.empty, "No guides yet. A guide is a list of places you choose, in your order, each with your own note. Make one here, or from any place or pin with \u{201C}Add to Guide, Home or Work\u{201D}.");
        ui.append(self.index, self.empty);
        c.gtk_button_set_label(@ptrCast(self.fresh), "New Guide");
        c.gtk_widget_set_halign(self.fresh, c.GTK_ALIGN_START);
        ui.connect(self.fresh, "clicked", onFresh, self);
        ui.append(self.index, self.fresh);
        ui.append(self.index, self.notice);
        ui.append(self.root, self.index);

        const head = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.addClass(head, "guide-head");
        c.gtk_button_set_label(@ptrCast(self.back), "\u{2039} Guides");
        c.gtk_widget_set_tooltip_text(self.back, "Back to the list of guides");
        ui.connect(self.back, "clicked", onBack, self);
        ui.append(head, self.back);
        ui.append(self.page, head);
        const title = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 7);
        ui.addClass(title, "guide-title");
        c.gtk_widget_set_valign(self.mark, c.GTK_ALIGN_CENTER);
        ui.append(title, self.mark);
        c.gtk_entry_set_max_length(@ptrCast(self.name), 60);
        c.gtk_editable_set_width_chars(@ptrCast(self.name), 6);
        c.gtk_widget_set_hexpand(self.name, 1);
        ui.a11yName(self.name, "Guide name");
        c.gtk_widget_set_tooltip_text(self.name, "The guide\u{2019}s name. Type to change it.");
        ui.connect(self.name, "changed", onName, self);
        const focus = c.gtk_event_controller_focus_new();
        ui.connect(focus, "leave", onNameLeft, self);
        c.gtk_widget_add_controller(self.name, focus);
        ui.append(title, self.name);
        ui.append(self.page, title);
        ui.append(self.page, self.count);
        ui.append(self.page, self.offline);
        ui.a11yName(self.entries, "Places in this guide");
        c.gtk_scrolled_window_set_policy(@ptrCast(self.scroller), c.GTK_POLICY_NEVER, c.GTK_POLICY_AUTOMATIC);
        c.gtk_scrolled_window_set_child(@ptrCast(self.scroller), self.entries);
        c.gtk_widget_set_vexpand(self.scroller, 1);
        ui.append(self.page, self.scroller);
        ui.setText(self.hollow, "Nothing in this guide yet. Open a place or a pin and choose \u{201C}Add to Guide, Home or Work\u{201D}.");
        c.gtk_widget_set_vexpand(self.hollow, 1);
        c.gtk_widget_set_valign(self.hollow, c.GTK_ALIGN_START);
        ui.append(self.page, self.hollow);
        c.gtk_widget_set_halign(self.delete, c.GTK_ALIGN_START);
        ui.connect(self.delete, "clicked", onDelete, self);
        ui.append(self.page, self.delete);
        c.gtk_widget_set_vexpand(self.page, 1);
        ui.append(self.root, self.page);
    }

    pub fn watch(self: *Panel) !void {
        const owner = self.app.owner;
        _ = try g.RenderEffect.new(owner, self, showWhich);
        _ = try g.RenderEffect.new(owner, self, showIndex);
        _ = try g.RenderEffect.new(owner, self, showPage);
        _ = try g.RenderEffect.new(owner, self, showHead);
        _ = try g.RenderEffect.new(owner, self, showNotice);
    }

    /// Before the app's signals are disposed.
    pub fn deinit(self: *Panel) void {
        if (self.rows_owner) |owner| owner.deinit();
        if (self.entries_owner) |owner| owner.deinit();
        self.rows_owner = null;
        self.entries_owner = null;
    }

    fn of(data: ?*anyopaque) *Panel {
        return @ptrCast(@alignCast(data.?));
    }

    fn list(self: *Panel) @TypeOf(self.app.guides.store.field(.list)) {
        return self.app.guides.store.field(.list);
    }

    /// The tab shows the list, or one guide. A guide that is gone is not shown.
    fn showWhich(self: *Panel) anyerror!void {
        const on = try self.app.list_mode.get() == .guides;
        c.gtk_widget_set_visible(self.root, @intFromBool(on));
        const open = try self.app.guides.open.get();
        var there = false;
        if (open) |id| {
            try self.list().trackMembership();
            there = try self.list().atKey(id).field(.id).tryGet() != null;
        }
        c.gtk_widget_set_visible(self.index, @intFromBool(!there));
        c.gtk_widget_set_visible(self.page, @intFromBool(there));
    }

    fn showNotice(self: *Panel) anyerror!void {
        const notice = try self.app.guides.notice.get();
        c.gtk_widget_set_visible(self.notice, @intFromBool(notice != .none));
        ui.setText(self.notice, noticeText(notice));
    }

    // ---- the list of guides ----

    /// One row per guide, made again only when a guide comes or goes or the
    /// order changes. What a row says is each row's own business.
    fn showIndex(self: *Panel) anyerror!void {
        try self.list().trackMembership();
        var ids: [guides.max_guides]u32 = undefined;
        var n: usize = 0;
        {
            var guard = try self.list().readUntracked();
            defer guard.deinit();
            for (guard.value.slice()) |*guide| {
                ids[n] = guide.id;
                n += 1;
            }
        }
        if (self.rows_owner) |old| old.deinit();
        self.rows_owner = null;
        while (c.gtk_widget_get_first_child(self.rows)) |child| c.gtk_box_remove(@ptrCast(self.rows), child);
        c.gtk_widget_set_visible(self.empty, @intFromBool(n == 0));
        if (n == 0) return;
        const owner = try self.app.owner.child();
        self.rows_owner = owner;
        for (ids[0..n], self.guide_rows[0..n]) |id, *row| {
            row.* = .{ .panel = self, .id = id, .mark = ui.label("", "guide-mark"), .name = short("row-name"), .count = ui.label("", "guide-count") };
            const button = plain("world-row");
            ui.addClass(button, "guide-row");
            const inside = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 9);
            c.gtk_widget_set_valign(row.mark, c.GTK_ALIGN_CENTER);
            ui.append(inside, row.mark);
            c.gtk_label_set_xalign(@ptrCast(row.name), 0);
            ui.append(inside, row.name);
            // The count keeps its place at the end however long the name is.
            c.gtk_widget_set_halign(row.count, c.GTK_ALIGN_END);
            c.gtk_widget_set_valign(row.count, c.GTK_ALIGN_CENTER);
            ui.append(inside, row.count);
            c.gtk_button_set_child(@ptrCast(button), inside);
            c.gtk_widget_set_tooltip_text(button, "Open this guide");
            setId(button, id);
            ui.connect(button, "clicked", onOpen, self);
            ui.append(self.rows, button);
            _ = try g.RenderEffect.new(owner, row, showGuideRow);
        }
    }

    fn showGuideRow(row: *GuideRow) anyerror!void {
        const one = row.panel.list().atKey(row.id);
        const name = try one.field(.name).tryGet() orelse return;
        ui.setText(row.name, name.text());
        c.gtk_widget_set_tooltip_text(row.name, null);
        var guide: guides.Guide = .{ .id = row.id };
        guide.symbol = try one.field(.symbol).tryGet() orelse return;
        guide.colour = try one.field(.colour).tryGet() orelse return;
        var markup: [96]u8 = undefined;
        c.gtk_label_set_markup(@ptrCast(row.mark), badge(&markup, &guide).ptr);
        const entries = one.field(.entries);
        try entries.trackMembership();
        var guard = entries.readUntracked() catch return;
        defer guard.deinit();
        ui.setTextFmt(row.count, "{d}", .{guard.value.len});
        var said: [48]u8 = undefined;
        ui.a11yName(row.count, zs(&said, "{d} {s}", .{ guard.value.len, if (guard.value.len == 1) "place" else "places" }));
    }

    // ---- the page of one guide ----

    fn showHead(self: *Panel) anyerror!void {
        const id = try self.app.guides.open.get() orelse return;
        const one = self.list().atKey(id);
        try self.list().trackMembership();
        const name = try one.field(.name).tryGet() orelse return;
        // While it is being typed, what is in the box is the newer of the two.
        const typed = std.mem.trim(u8, std.mem.span(c.gtk_editable_get_text(@ptrCast(self.name))), " \t");
        if (!std.mem.eql(u8, typed, name.text()) and (c.gtk_widget_has_focus(self.name) == 0 or self.paged != id or typed.len == 0 and c.gtk_widget_has_focus(self.name) == 0)) {
            self.filling = true;
            defer self.filling = false;
            setEntryText(self.name, name.text());
        }
        var guide: guides.Guide = .{ .id = id };
        guide.symbol = try one.field(.symbol).tryGet() orelse return;
        guide.colour = try one.field(.colour).tryGet() orelse return;
        var markup: [96]u8 = undefined;
        c.gtk_label_set_markup(@ptrCast(self.mark), badge(&markup, &guide).ptr);
        const offline = try self.app.prefs.offline_only.get();
        c.gtk_widget_set_visible(self.offline, @intFromBool(offline));
        ui.setText(self.offline, "Offline Only is on. The map behind a place may be blank where it was never shown before; every place and note of the guide is here all the same.");
        // A guide just made: its name is selected, ready to be typed over.
        if (try self.app.guides.naming.get() == id) {
            _ = c.gtk_widget_grab_focus(self.name);
            c.gtk_editable_select_region(@ptrCast(self.name), 0, -1);
            try self.app.guides.naming.set(null);
        }
    }

    /// One row per entry of the open guide, made again only when an entry
    /// comes or goes or the order changes. A note being typed is in a row
    /// that stays, so nothing is typed into a box that is taken away.
    fn showPage(self: *Panel) anyerror!void {
        const open = try self.app.guides.open.get();
        try self.list().trackMembership();
        if (self.entries_owner) |old| old.deinit();
        self.entries_owner = null;
        while (c.gtk_widget_get_first_child(self.entries)) |child| c.gtk_box_remove(@ptrCast(self.entries), child);
        if (self.paged != open) self.confirming = false;
        self.paged = open;
        self.showDelete();
        const id = open orelse return;
        const entries = self.list().atKey(id).field(.entries);
        if (try self.list().atKey(id).field(.id).tryGet() == null) return;
        try entries.trackMembership();
        var all: [guides.max_entries]guides.Entry = undefined;
        var n: usize = 0;
        {
            var guard = try entries.readUntracked();
            defer guard.deinit();
            for (guard.value.slice()) |entry| {
                all[n] = entry;
                n += 1;
            }
        }
        ui.setTextFmt(self.count, "{d} {s}", .{ n, if (n == 1) "place" else "places" });
        c.gtk_widget_set_visible(self.hollow, @intFromBool(n == 0));
        c.gtk_widget_set_visible(self.scroller, @intFromBool(n != 0));
        if (n == 0) return;
        const owner = try self.app.owner.child();
        self.entries_owner = owner;
        for (all[0..n], self.entry_rows[0..n]) |entry, *row| {
            row.* = .{ .panel = self, .guide = id, .id = entry.id, .ref = entry.ref, .name = short("row-name"), .about = short("dim"), .note = ui.widget(c.gtk_entry_new()) };
            const box = ui.box(c.GTK_ORIENTATION_VERTICAL, 3);
            ui.addClass(box, "guide-entry");
            const top = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 4);
            const go = plain("guide-go");
            const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 1);
            c.gtk_label_set_xalign(@ptrCast(row.name), 0);
            c.gtk_label_set_xalign(@ptrCast(row.about), 0);
            ui.append(text, row.name);
            ui.append(text, row.about);
            c.gtk_button_set_child(@ptrCast(go), text);
            c.gtk_widget_set_hexpand(go, 1);
            c.gtk_widget_set_tooltip_text(go, "Show it on the map");
            setId(go, entry.id);
            ui.connect(go, "clicked", onGo, self);
            ui.append(top, go);
            const out = plain("guide-out");
            c.gtk_button_set_label(@ptrCast(out), "\u{00D7}");
            c.gtk_widget_set_valign(out, c.GTK_ALIGN_CENTER);
            c.gtk_widget_set_tooltip_text(out, "Take it out of this guide");
            ui.a11yName(out, "Take out of this guide");
            setId(out, entry.id);
            ui.connect(out, "clicked", onOut, self);
            ui.append(top, out);
            ui.append(box, top);
            c.gtk_entry_set_placeholder_text(@ptrCast(row.note), "Add a note for this guide");
            c.gtk_entry_set_max_length(@ptrCast(row.note), 160);
            c.gtk_editable_set_width_chars(@ptrCast(row.note), 6);
            ui.a11yName(row.note, "Note in this guide");
            ui.addClass(row.note, "guide-note");
            setId(row.note, entry.id);
            ui.connect(row.note, "changed", onNote, self);
            ui.append(box, row.note);
            ui.append(self.entries, box);
            _ = try g.RenderEffect.new(owner, row, showEntry);
            _ = try g.RenderEffect.new(owner, row, showNote);
        }
    }

    /// The name and the line under it come from where the thing is kept, so
    /// a pin renamed on its card is renamed here.
    fn showEntry(row: *EntryRow) anyerror!void {
        const shown = try row.panel.app.guides.shown(row.ref) orelse {
            ui.setText(row.name, "No longer kept");
            ui.setText(row.about, "");
            return;
        };
        ui.setText(row.name, shown.name.text());
        ui.setText(row.about, shown.about.text());
        c.gtk_widget_set_visible(row.about, @intFromBool(shown.about.len != 0));
    }

    fn showNote(row: *EntryRow) anyerror!void {
        const panel = row.panel;
        const note = try panel.list().atKey(row.guide).field(.entries).atKey(row.id).field(.note).tryGet() orelse return;
        const typed = std.mem.span(c.gtk_editable_get_text(@ptrCast(row.note)));
        if (std.mem.eql(u8, typed, note.text())) return;
        panel.filling = true;
        defer panel.filling = false;
        setEntryText(row.note, note.text());
    }

    fn showDelete(self: *Panel) void {
        c.gtk_button_set_label(@ptrCast(self.delete), if (self.confirming) "Delete: press again to delete this guide and its notes" else "Delete Guide\u{2026}");
        if (c.gtk_button_get_child(@ptrCast(self.delete))) |text| {
            c.gtk_label_set_wrap(@ptrCast(text), 1);
            c.gtk_label_set_max_width_chars(@ptrCast(text), 10);
            c.gtk_label_set_xalign(@ptrCast(text), 0);
        }
        c.gtk_widget_set_tooltip_text(self.delete, "The places stay under Saved, in other guides, and as Home or Work");
        if (self.confirming) c.gtk_widget_add_css_class(self.delete, "danger") else c.gtk_widget_remove_css_class(self.delete, "danger");
    }

    // ---- handlers: write inputs, nothing else ----

    fn disarm(self: *Panel) void {
        if (!self.confirming) return;
        self.confirming = false;
        self.showDelete();
    }

    fn onFresh(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.guides.createWith(.none));
    }

    fn onOpen(row: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.guides.open.set(idOf(row)));
    }

    fn onBack(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.disarm();
        ui.report(self.app.guides.open.set(null));
    }

    fn onName(entry: ?*c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.filling) return;
        self.disarm();
        const id = (self.app.guides.open.getUntracked() catch return) orelse return;
        ui.report(self.app.guides.rename(id, std.mem.span(c.gtk_editable_get_text(entry))));
    }

    /// A name left empty is not a name: the box shows the guide's name again.
    fn onNameLeft(_: ?*c.GtkEventControllerFocus, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const id = (self.app.guides.open.getUntracked() catch return) orelse return;
        const name = (self.list().atKey(id).field(.name).getUntracked() catch return);
        const typed = std.mem.span(c.gtk_editable_get_text(@ptrCast(self.name)));
        if (std.mem.eql(u8, typed, name.text())) return;
        self.filling = true;
        defer self.filling = false;
        setEntryText(self.name, name.text());
    }

    fn onGo(row: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.disarm();
        const id = idOf(row);
        const guide = self.paged orelse return;
        const entry = (self.list().atKey(guide).field(.entries).atKey(id).getUntracked() catch return);
        ui.report(self.app.guides.go(entry.ref));
    }

    fn onOut(row: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.disarm();
        const guide = self.paged orelse return;
        ui.report(self.app.guides.remove(guide, idOf(row)));
    }

    fn onNote(entry: ?*c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.filling) return;
        self.disarm();
        const guide = self.paged orelse return;
        ui.report(self.app.guides.setNote(guide, idOf(entry), std.mem.span(c.gtk_editable_get_text(entry))));
    }

    fn onDelete(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const id = self.paged orelse return;
        if (!self.confirming) {
            self.confirming = true;
            return self.showDelete();
        }
        self.confirming = false;
        ui.report(self.app.guides.delete(id));
    }
};
