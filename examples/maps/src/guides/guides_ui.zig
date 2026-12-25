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
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const guides = @import("guides.zig");
const world = @import("../places/world.zig");
const guide_file = @import("guide_file.zig");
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
        const ref = (if (item.spot == .home) at.home else at.work) orelse {
            c.gtk_popover_set_pointing_to(@ptrCast(item.popover), null);
            return c.gtk_popover_popup(@ptrCast(item.popover));
        };
        ui.report(all.go(ref));
    }

    fn onMore(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const item = itemOf(data);
        // The menu points at the button that opened it.
        var where: c.graphene_rect_t = undefined;
        if (c.gtk_widget_compute_bounds(item.more, item.main, &where) != 0) {
            const spot: c.GdkRectangle = .{ .x = @intFromFloat(where.origin.x), .y = @intFromFloat(where.origin.y), .width = @intFromFloat(where.size.width), .height = @intFromFloat(where.size.height) };
            c.gtk_popover_set_pointing_to(@ptrCast(item.popover), &spot);
        }
        c.gtk_popover_popup(@ptrCast(item.popover));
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

/// The guides' colours, as the map paints them: the same six the sidebar shows.
pub const tints = blk: {
    var out: [guides.colours.len]c.GdkRGBA = undefined;
    for (guides.colours, &out) |hex, *slot| {
        const n = std.fmt.parseInt(u24, hex[1..], 16) catch unreachable;
        slot.* = .{
            .red = @as(f32, @floatFromInt(n >> 16)) / 255.0,
            .green = @as(f32, @floatFromInt((n >> 8) & 0xff)) / 255.0,
            .blue = @as(f32, @floatFromInt(n & 0xff)) / 255.0,
            .alpha = 1,
        };
    }
    break :blk out;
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
            // The tick in its own column, as for the guides below, so the words line up.
            const inside = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 7);
            const tick = ui.label(if (on) "\u{2713}" else "", "keeper-tick");
            c.gtk_widget_set_size_request(tick, 12, -1);
            ui.append(inside, tick);
            var text: [48]u8 = undefined;
            ui.append(inside, ui.label(zs(&text, "{s}{s}", .{ if (on) "" else "Set as ", spot.word() }), null));
            c.gtk_button_set_child(@ptrCast(row), inside);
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
    // What was just taken away, and the way back.
    undo_bar: *c.GtkWidget,
    undo_text: *c.GtkWidget,
    // What an export or import came to.
    said: *c.GtkWidget,
    // A question that waits for a yes or a no: Start Trip, or a guide from a file.
    ask: *c.GtkWidget,
    ask_text: *c.GtkWidget,
    ask_yes: *c.GtkWidget,
    // The guide's symbol and colour, and the small sets to choose from.
    look: *c.GtkWidget,
    symbol_buttons: [guides.symbols.len]*c.GtkWidget = undefined,
    colour_buttons: [guides.colours.len]*c.GtkWidget = undefined,
    start_trip: *c.GtkWidget,
    show_all: *c.GtkWidget,
    /// Where a dragged place is let go to stand last.
    tail: *c.GtkWidget,
    /// The entry that was moved by keyboard, so the keyboard stays on it when the rows are made again.
    refocus: ?u32 = null,
    /// A file chooser is open.
    choosing: ?*c.GCancellable = null,
    /// The guide an open Export chooser is for.
    exporting: u32 = 0,

    const GuideRow = struct { panel: *Panel, id: u32, mark: *c.GtkWidget, name: *c.GtkWidget, count: *c.GtkWidget };
    const EntryRow = struct { panel: *Panel, guide: u32, id: u32, ref: guides.Ref, root: *c.GtkWidget, go: *c.GtkWidget, name: *c.GtkWidget, about: *c.GtkWidget, note: *c.GtkWidget, read: *c.GtkWidget, words: *c.GtkWidget };

    /// GLib's number for "an unsigned int": what a dragged row carries is its entry's number.
    const type_uint: c.GType = 7 << 2;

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
            .undo_bar = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8),
            .undo_text = wrapped(null),
            .said = wrapped("guides-notice"),
            .ask = ui.box(c.GTK_ORIENTATION_VERTICAL, 6),
            .ask_text = wrapped(null),
            .ask_yes = plain("world-tool"),
            .look = ui.widget(c.gtk_menu_button_new()),
            .start_trip = plain("world-tool"),
            .show_all = plain("world-tool"),
            .tail = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
        };
        ui.addClass(self.root, "guides");
        c.gtk_widget_set_vexpand(self.root, 1);
        c.gtk_widget_set_hexpand(self.root, 0);

        // Above the list and above a guide alike: what was just taken away, what a file came to, a question.
        ui.addClass(self.undo_bar, "guides-undo");
        ui.append(self.undo_bar, self.undo_text);
        const undo = plain("world-tool");
        c.gtk_button_set_label(@ptrCast(undo), "Undo");
        c.gtk_widget_set_valign(undo, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_tooltip_text(undo, "Put it back where it was, with its notes (Ctrl+Z)");
        ui.connect(undo, "clicked", onUndo, self);
        ui.append(self.undo_bar, undo);
        c.gtk_widget_set_visible(self.undo_bar, 0);
        c.gtk_widget_set_visible(self.said, 0);
        ui.addClass(self.ask, "guides-ask");
        ui.append(self.ask, self.ask_text);
        const answers = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.connect(self.ask_yes, "clicked", onYes, self);
        ui.append(answers, self.ask_yes);
        const no = plain("world-tool");
        c.gtk_button_set_label(@ptrCast(no), "Cancel");
        c.gtk_widget_set_tooltip_text(no, "Change nothing");
        ui.connect(no, "clicked", onNo, self);
        ui.append(answers, no);
        ui.append(self.ask, answers);
        c.gtk_widget_set_visible(self.ask, 0);
        ui.append(self.root, self.ask);
        // What a file came to is said up here, by the button that was pressed for it.
        ui.append(self.root, self.said);

        ui.a11yName(self.rows, "Guides");
        ui.append(self.index, self.rows);
        ui.setText(self.empty, "No guides yet. A guide is a list of places you choose, in your order, each with your own note. Make one here, or from any place or pin with \u{201C}Add to Guide, Home or Work\u{201D}.");
        ui.append(self.index, self.empty);
        c.gtk_button_set_label(@ptrCast(self.fresh), "New Guide");
        ui.connect(self.fresh, "clicked", onFresh, self);
        const makers = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.addClass(makers, "guides-tools");
        ui.append(makers, self.fresh);
        const import = plain("world-tool");
        c.gtk_button_set_label(@ptrCast(import), "Import\u{2026}");
        c.gtk_widget_set_tooltip_text(import, "Bring in a guide from a file. Works with no connection.");
        ui.connect(import, "clicked", onImport, self);
        ui.append(makers, import);
        ui.append(self.index, makers);
        ui.append(self.index, self.notice);
        c.gtk_widget_set_vexpand(self.index, 1);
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
        // The symbol is a button: it opens the small sets of symbols and colours.
        c.gtk_menu_button_set_child(@ptrCast(self.look), self.mark);
        ui.addClass(self.look, "guide-look");
        c.gtk_widget_set_valign(self.look, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_tooltip_text(self.look, "Choose this guide\u{2019}s symbol and colour");
        ui.a11yName(self.look, "Symbol and colour");
        const popover = ui.widget(c.gtk_popover_new());
        const sets = ui.box(c.GTK_ORIENTATION_VERTICAL, 6);
        ui.addClass(sets, "guide-sets");
        const names = [_][:0]const u8{ "Diamond", "Triangle", "Heart", "Star", "Square", "Club" };
        const hues = [_][:0]const u8{ "Teal", "Purple", "Orange", "Green", "Pink", "Grey" };
        const symbols_row = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 2);
        const colours_row = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 2);
        for (&self.symbol_buttons, 0..) |*button, i| {
            button.* = plain("guide-pick");
            c.gtk_button_set_label(@ptrCast(button.*), guides.symbols[i]);
            c.gtk_widget_set_tooltip_text(button.*, names[i]);
            ui.a11yName(button.*, names[i]);
            setId(button.*, @intCast(i));
            ui.connect(button.*, "clicked", onSymbol, self);
            ui.append(symbols_row, button.*);
        }
        for (&self.colour_buttons, 0..) |*button, i| {
            button.* = plain("guide-pick");
            const dot = ui.label("", null);
            // In the middle of its cell, as the symbols above are.
            c.gtk_label_set_xalign(@ptrCast(dot), 0.5);
            c.gtk_widget_set_halign(dot, c.GTK_ALIGN_CENTER);
            var markup: [96]u8 = undefined;
            c.gtk_label_set_markup(@ptrCast(dot), zs(&markup, "<span foreground=\"{s}\">\u{25CF}</span>", .{guides.colours[i]}));
            c.gtk_button_set_child(@ptrCast(button.*), dot);
            c.gtk_widget_set_tooltip_text(button.*, hues[i]);
            ui.a11yName(button.*, hues[i]);
            setId(button.*, @intCast(i));
            ui.connect(button.*, "clicked", onColour, self);
            ui.append(colours_row, button.*);
        }
        ui.append(sets, symbols_row);
        ui.append(sets, colours_row);
        c.gtk_popover_set_child(@ptrCast(popover), sets);
        c.gtk_menu_button_set_popover(@ptrCast(self.look), popover);
        ui.append(title, self.look);
        ui.limitBytes(self.name, 80);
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
        const doing = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.addClass(doing, "guides-tools");
        c.gtk_button_set_label(@ptrCast(self.show_all), "Show All");
        c.gtk_widget_set_tooltip_text(self.show_all, "Bring every place of this guide into view");
        ui.connect(self.show_all, "clicked", onShowAll, self);
        ui.append(doing, self.show_all);
        c.gtk_button_set_label(@ptrCast(self.start_trip), "Start Trip");
        c.gtk_widget_set_tooltip_text(self.start_trip, "Make a trip of these places, in this order. The guide stays as it is.");
        ui.connect(self.start_trip, "clicked", onStartTrip, self);
        ui.append(doing, self.start_trip);
        const send = plain("world-tool");
        c.gtk_button_set_label(@ptrCast(send), "Export\u{2026}");
        c.gtk_widget_set_tooltip_text(send, "Write this guide, and only this guide, to a file. Works with no connection.");
        ui.connect(send, "clicked", onExport, self);
        ui.append(doing, send);
        ui.append(self.page, doing);
        ui.append(self.page, self.offline);
        ui.a11yName(self.entries, "Places in this guide");
        c.gtk_scrolled_window_set_policy(@ptrCast(self.scroller), c.GTK_POLICY_NEVER, c.GTK_POLICY_AUTOMATIC);
        const listed = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
        ui.append(listed, self.entries);
        // Below the last place: let go here and the dragged one stands last.
        ui.addClass(self.tail, "guide-tail");
        c.gtk_widget_set_size_request(self.tail, -1, 18);
        const last = c.gtk_drop_target_new(type_uint, c.GDK_ACTION_MOVE);
        ui.connect(last, "drop", onTailDrop, self);
        c.gtk_widget_add_controller(self.tail, @ptrCast(last));
        ui.append(listed, self.tail);
        c.gtk_scrolled_window_set_child(@ptrCast(self.scroller), listed);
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
        // Under everything, so that taking a place out moves no row from under the pointer.
        ui.append(self.root, self.undo_bar);
    }

    pub fn watch(self: *Panel) !void {
        const owner = self.app.owner;
        _ = try g.RenderEffect.new(owner, self, showWhich);
        _ = try g.RenderEffect.new(owner, self, showIndex);
        _ = try g.RenderEffect.new(owner, self, showPage);
        _ = try g.RenderEffect.new(owner, self, showHead);
        _ = try g.RenderEffect.new(owner, self, showNotice);
        _ = try g.RenderEffect.new(owner, self, showUndo);
        _ = try g.RenderEffect.new(owner, self, showSaid);
        _ = try g.RenderEffect.new(owner, self, showAsk);
    }

    /// Before the app's signals are disposed.
    pub fn deinit(self: *Panel) void {
        if (self.choosing) |cancel| {
            c.g_cancellable_cancel(cancel);
            c.g_object_unref(cancel);
        }
        self.choosing = null;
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

    fn showUndo(self: *Panel) anyerror!void {
        const what = try self.app.guides.undoWhat();
        c.gtk_widget_set_visible(self.undo_bar, @intFromBool(what != null));
        ui.setText(self.undo_text, if (what) |kind| switch (kind) {
            .entry => "Taken out of the guide.",
            .guide => "Guide deleted.",
        } else "");
    }

    fn showSaid(self: *Panel) anyerror!void {
        const said = try self.app.guides.said.get();
        var buf: [200]u8 = undefined;
        ui.setText(self.said, said.words(&buf));
        c.gtk_widget_set_visible(self.said, @intFromBool(said != .none));
    }

    /// One question at a time, in plain words, with what Yes would do on the button.
    fn showAsk(self: *Panel) anyerror!void {
        const all = &self.app.guides;
        var words: [420]u8 = undefined;
        var incoming = try all.incoming.read();
        defer incoming.deinit();
        if (incoming.value.*) |*waiting| {
            var n: usize = 0;
            const places = waiting.staged.len;
            if (waiting.name_taken) n += put(words[n..], "You already have a guide named \u{201C}{s}\u{201D}. Importing adds a second guide beside it and changes neither. ", .{waiting.staged.name.text()});
            if (waiting.known != 0) n += put(words[n..], "{d} of the {d} {s} in the file {s} already kept here: the new guide will point at the {s} you have, with its own notes, and make no copies.", .{
                waiting.known,                             places,
                if (places == 1) "place" else "places",    if (waiting.known == 1) "is" else "are",
                if (waiting.known == 1) "one" else "ones",
            });
            ui.setText(self.ask_text, words[0..n]);
            c.gtk_button_set_label(@ptrCast(self.ask_yes), "Import as a New Guide");
            c.gtk_widget_set_visible(self.ask, 1);
            return;
        }
        if (try all.trip_ask.get()) |ask| {
            var n: usize = 0;
            if (ask.replaces != 0) n += put(words[n..], "The open trip has {d} {s}. Starting a trip from this guide puts that trip away; save it first if you want it kept. ", .{ ask.replaces, if (ask.replaces == 1) "visit" else "visits" });
            if (ask.places > ask.fits) n += put(words[n..], "A trip holds {d} visits and this guide has {d} places: the first {d} would go in, and the last {d} stay in the guide only.", .{ ask.fits, ask.places, ask.fits, ask.places - ask.fits });
            ui.setText(self.ask_text, words[0..n]);
            var label: [48]u8 = undefined;
            c.gtk_button_set_label(@ptrCast(self.ask_yes), if (ask.places > ask.fits) zs(&label, "Start with the First {d}", .{ask.fits}) else if (ask.replaces != 0) "Replace the Trip" else "Start Trip");
            c.gtk_widget_set_visible(self.ask, 1);
            return;
        }
        c.gtk_widget_set_visible(self.ask, 0);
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
        // A name longer than its box is all there under the pointer.
        var whole: [200]u8 = undefined;
        c.gtk_widget_set_tooltip_text(self.name, zs(&whole, "{s}", .{name.text()}));
        var guide: guides.Guide = .{ .id = id };
        guide.symbol = try one.field(.symbol).tryGet() orelse return;
        guide.colour = try one.field(.colour).tryGet() orelse return;
        var markup: [96]u8 = undefined;
        c.gtk_label_set_markup(@ptrCast(self.mark), badge(&markup, &guide).ptr);
        for (self.symbol_buttons, 0..) |button, i| {
            if (i == guide.symbol) c.gtk_widget_add_css_class(button, "chosen") else c.gtk_widget_remove_css_class(button, "chosen");
        }
        for (self.colour_buttons, 0..) |button, i| {
            if (i == guide.colour) c.gtk_widget_add_css_class(button, "chosen") else c.gtk_widget_remove_css_class(button, "chosen");
        }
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
        c.gtk_widget_set_sensitive(self.show_all, @intFromBool(n != 0));
        c.gtk_widget_set_sensitive(self.start_trip, @intFromBool(n != 0));
        const keep_on = self.refocus;
        self.refocus = null;
        if (n == 0) return;
        const owner = try self.app.owner.child();
        self.entries_owner = owner;
        for (all[0..n], self.entry_rows[0..n], 0..) |entry, *row, i| {
            const box = ui.box(c.GTK_ORIENTATION_VERTICAL, 3);
            const go = plain("guide-go");
            row.* = .{ .panel = self, .guide = id, .id = entry.id, .ref = entry.ref, .root = box, .go = go, .name = short("row-name"), .about = short("dim"), .note = ui.widget(c.gtk_entry_new()), .read = plain("guide-note-read"), .words = wrapped(null) };
            ui.addClass(box, "guide-entry");
            const top = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 2);
            const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 1);
            c.gtk_label_set_xalign(@ptrCast(row.name), 0);
            c.gtk_label_set_xalign(@ptrCast(row.about), 0);
            ui.append(text, row.name);
            ui.append(text, row.about);
            c.gtk_button_set_child(@ptrCast(go), text);
            c.gtk_widget_set_hexpand(go, 1);
            c.gtk_widget_set_tooltip_text(go, "Show it on the map. Alt+Up and Alt+Down move it in the guide.");
            setId(go, entry.id);
            ui.connect(go, "clicked", onGo, self);
            const keys = c.gtk_event_controller_key_new();
            ui.connect(keys, "key-pressed", onRowKey, row);
            c.gtk_widget_add_controller(go, keys);
            ui.append(top, go);
            const movers = [_]struct { [:0]const u8, [:0]const u8, bool, bool }{
                .{ "\u{2191}", "Move up", false, i != 0 },
                .{ "\u{2193}", "Move down", true, i + 1 != n },
            };
            for (movers) |mover| {
                const button = plain("guide-out");
                c.gtk_button_set_label(@ptrCast(button), mover[0]);
                c.gtk_widget_set_valign(button, c.GTK_ALIGN_CENTER);
                c.gtk_widget_set_tooltip_text(button, mover[1]);
                ui.a11yName(button, mover[1]);
                c.gtk_widget_set_sensitive(button, @intFromBool(mover[3]));
                setId(button, entry.id);
                ui.connect(button, "clicked", if (mover[2]) &onDown else &onUp, self);
                ui.append(top, button);
            }
            // Dragged by its name onto another place, it takes that place; the line above a row shows where.
            const drag = c.gtk_drag_source_new();
            c.gtk_drag_source_set_actions(drag, c.GDK_ACTION_MOVE);
            ui.connect(drag, "prepare", onDrag, row);
            ui.connect(drag, "drag-begin", onDragBegin, row);
            c.gtk_widget_add_controller(go, @ptrCast(drag));
            const drop = c.gtk_drop_target_new(type_uint, c.GDK_ACTION_MOVE);
            ui.connect(drop, "drop", onDrop, row);
            c.gtk_widget_add_controller(box, @ptrCast(drop));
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
            ui.limitBytes(row.note, 200);
            c.gtk_editable_set_width_chars(@ptrCast(row.note), 6);
            ui.a11yName(row.note, "Note in this guide");
            ui.addClass(row.note, "guide-note");
            setId(row.note, entry.id);
            ui.connect(row.note, "changed", onNote, self);
            // Read, the note is all there, on as many lines as it takes. Pressed, it is the box to type in.
            c.gtk_label_set_xalign(@ptrCast(row.words), 0);
            c.gtk_button_set_child(@ptrCast(row.read), row.words);
            c.gtk_widget_set_tooltip_text(row.read, "Change this note");
            ui.connect(row.read, "clicked", onRead, row);
            ui.connect(row.note, "activate", onNoteDone, row);
            const leaving = c.gtk_event_controller_focus_new();
            ui.connect(leaving, "leave", onNoteLeft, row);
            c.gtk_widget_add_controller(row.note, leaving);
            c.gtk_widget_set_visible(row.note, 0);
            ui.append(box, row.read);
            ui.append(box, row.note);
            ui.append(self.entries, box);
            _ = try g.RenderEffect.new(owner, row, showEntry);
            _ = try g.RenderEffect.new(owner, row, showNote);
            if (keep_on == entry.id) _ = c.gtk_widget_grab_focus(go);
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
        ui.setText(row.words, if (note.len != 0) note.text() else "Add a note for this guide");
        if (note.len != 0) c.gtk_widget_remove_css_class(row.read, "unset") else c.gtk_widget_add_css_class(row.read, "unset");
        var said: [280]u8 = undefined;
        ui.a11yName(row.read, zs(&said, "Note in this guide: {s}", .{if (note.len != 0) note.text() else "none yet"}));
        const typed = std.mem.span(c.gtk_editable_get_text(@ptrCast(@alignCast(row.note))));
        if (std.mem.eql(u8, typed, note.text())) return;
        panel.filling = true;
        defer panel.filling = false;
        setEntryText(row.note, note.text());
    }

    fn showDelete(self: *Panel) void {
        var asked: [200]u8 = undefined;
        var label: [*:0]const u8 = "Delete Guide\u{2026}";
        if (self.confirming) {
            // Said before it happens: what leaves with the guide and what stays.
            const fate: guides.Fate = if (self.paged) |id| self.app.guides.fate(id) catch .{} else .{};
            var n: usize = put(&asked, "Delete: press again to delete this guide and its notes.", .{});
            if (fate.leave != 0) n += put(asked[n..], " {d} {s} with it.", .{ fate.leave, if (fate.leave == 1) "place goes" else "places go" });
            if (fate.stay != 0) n += put(asked[n..], " {d} {s} because you saved or use {s}.", .{ fate.stay, if (fate.stay == 1) "stays" else "stay", if (fate.stay == 1) "it" else "them" });
            asked[n] = 0;
            label = @ptrCast(&asked);
        }
        c.gtk_button_set_label(@ptrCast(self.delete), label);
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

    fn onRead(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        c.gtk_widget_set_visible(row.read, 0);
        c.gtk_widget_set_visible(row.note, 1);
        _ = c.gtk_widget_grab_focus(row.note);
        c.gtk_editable_set_position(@ptrCast(@alignCast(row.note)), -1);
    }

    fn onNoteDone(_: ?*c.GtkEntry, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        c.gtk_widget_set_visible(row.read, 1);
        _ = c.gtk_widget_grab_focus(row.read);
        c.gtk_widget_set_visible(row.note, 0);
    }

    fn onNoteLeft(_: ?*c.GtkEventControllerFocus, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        c.gtk_widget_set_visible(row.read, 1);
        c.gtk_widget_set_visible(row.note, 0);
    }

    fn rowOf(data: ?*anyopaque) *EntryRow {
        return @ptrCast(@alignCast(data.?));
    }

    fn nudge(self: *Panel, entry: u32, down: bool) void {
        self.disarm();
        const guide = self.paged orelse return;
        self.refocus = entry;
        ui.report(self.app.guides.nudge(guide, entry, down));
    }

    fn onUp(button: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        of(data).nudge(idOf(button), false);
    }

    fn onDown(button: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        of(data).nudge(idOf(button), true);
    }

    /// Alt+Up and Alt+Down move the place the keyboard is on, and the keyboard goes with it.
    fn onRowKey(_: ?*c.GtkEventControllerKey, keyval: c.guint, _: c.guint, mods: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const row = rowOf(data);
        if (mods & c.GDK_ALT_MASK == 0) return 0;
        if (keyval != c.GDK_KEY_Up and keyval != c.GDK_KEY_Down) return 0;
        row.panel.nudge(row.id, keyval == c.GDK_KEY_Down);
        return 1;
    }

    fn onDrag(_: ?*c.GtkDragSource, _: f64, _: f64, data: ?*anyopaque) callconv(.c) ?*c.GdkContentProvider {
        var value: c.GValue = std.mem.zeroes(c.GValue);
        _ = c.g_value_init(&value, type_uint);
        defer c.g_value_unset(&value);
        c.g_value_set_uint(&value, rowOf(data).id);
        return c.gdk_content_provider_new_for_value(&value);
    }

    /// What follows the pointer is the row itself.
    fn onDragBegin(source: ?*c.GtkDragSource, _: ?*c.GdkDrag, data: ?*anyopaque) callconv(.c) void {
        const picture = c.gtk_widget_paintable_new(rowOf(data).root) orelse return;
        defer c.g_object_unref(picture);
        c.gtk_drag_source_set_icon(source, picture, 24, 16);
    }

    /// Where an entry stands now among its guide's entries.
    fn placeOf(self: *Panel, guide: u32, entry: u32) ?usize {
        var guard = self.list().atKey(guide).field(.entries).readUntracked() catch return null;
        defer guard.deinit();
        for (guard.value.slice(), 0..) |one, i| if (one.id == entry) return i;
        return null;
    }

    /// Let go on a row: the dragged place goes just above it, where the line showed.
    fn onDrop(_: ?*c.GtkDropTarget, value: ?*const c.GValue, _: f64, _: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
        const row = rowOf(data);
        const self = row.panel;
        const id: u32 = c.g_value_get_uint(value orelse return 0);
        if (id == row.id) return 0;
        const from = self.placeOf(row.guide, id) orelse return 0;
        const before = self.placeOf(row.guide, row.id) orelse return 0;
        self.disarm();
        // The rows are made again by this; nothing of this row is touched after.
        ui.report(self.app.guides.move(row.guide, id, if (from < before) before - 1 else before));
        return 1;
    }

    fn onTailDrop(_: ?*c.GtkDropTarget, value: ?*const c.GValue, _: f64, _: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        const guide = self.paged orelse return 0;
        const id: u32 = c.g_value_get_uint(value orelse return 0);
        if (self.placeOf(guide, id) == null) return 0;
        self.disarm();
        ui.report(self.app.guides.move(guide, id, guides.max_entries));
        return 1;
    }

    fn onUndo(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(discard(of(data).app.guides.undo()));
    }

    fn onSymbol(button: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const id = self.paged orelse return;
        const colour = self.list().atKey(id).field(.colour).getUntracked() catch return;
        ui.report(self.app.guides.setLook(id, @intCast(idOf(button)), colour));
    }

    fn onColour(button: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const id = self.paged orelse return;
        const symbol = self.list().atKey(id).field(.symbol).getUntracked() catch return;
        ui.report(self.app.guides.setLook(id, symbol, @intCast(idOf(button))));
    }

    fn onShowAll(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        ui.report(self.app.guides.frame(self.paged orelse return));
    }

    fn onStartTrip(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.disarm();
        ui.report(self.app.guides.startTrip(self.paged orelse return));
    }

    /// Yes to whichever question is on show.
    fn onYes(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const all = &of(data).app.guides;
        var incoming = all.incoming.readUntracked() catch return;
        const from_file = incoming.value.* != null;
        incoming.deinit();
        ui.report(if (from_file) all.confirmImport() else all.confirmTrip());
    }

    fn onNo(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const all = &of(data).app.guides;
        ui.report(all.cancelImport());
        ui.report(all.cancelTrip());
    }

    fn chooser(self: *Panel, title: [*:0]const u8) ?*c.GtkFileDialog {
        if (self.choosing != null) return null;
        const dialog = c.gtk_file_dialog_new();
        c.gtk_file_dialog_set_title(dialog, title);
        c.gtk_file_dialog_set_modal(dialog, 1);
        const filters = c.g_list_store_new(c.gtk_file_filter_get_type());
        defer c.g_object_unref(filters);
        const kinds = [_]struct { [*:0]const u8, [*:0]const u8 }{ .{ "Guides (.zkguide)", "*.zkguide" }, .{ "All files", "*" } };
        for (kinds) |kind| {
            const filter = c.gtk_file_filter_new();
            defer c.g_object_unref(filter);
            c.gtk_file_filter_set_name(filter, kind[0]);
            c.gtk_file_filter_add_pattern(filter, kind[1]);
            c.g_list_store_append(filters, filter);
        }
        c.gtk_file_dialog_set_filters(dialog, @ptrCast(filters));
        self.choosing = c.g_cancellable_new();
        return dialog;
    }

    fn onExport(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.disarm();
        const id = self.paged orelse return;
        const dialog = self.chooser("Export This Guide") orelse return;
        defer c.g_object_unref(dialog);
        // The guide's own name for the file, without what a file name cannot hold.
        const name = (self.list().atKey(id).field(.name).getUntracked() catch return);
        var file: [140]u8 = undefined;
        var n: usize = 0;
        for (name.text()) |ch| {
            if (n == 100) break;
            file[n] = if (ch == '/' or ch < 0x20) '-' else ch;
            n += 1;
        }
        // Never half a character at the cut.
        while (n != 0 and n < name.len and (name.text()[n] & 0xC0) == 0x80) n -= 1;
        @memcpy(file[n..][0..guide_file.extension.len], guide_file.extension);
        file[n + guide_file.extension.len] = 0;
        c.gtk_file_dialog_set_initial_name(dialog, @ptrCast(&file));
        self.exporting = id;
        c.gtk_file_dialog_save(dialog, @ptrCast(@alignCast(c.gtk_widget_get_root(self.root))), self.choosing, onExportChosen, self);
    }

    /// The file a chooser came back with, or null when it was closed without one.
    /// Null too when the panel is gone, and then `data` is not touched.
    fn chosen(file: ?*c.GFile, err: [*c]c.GError, data: ?*anyopaque) ?*Panel {
        if (file == null) {
            defer c.g_error_free(err);
            if (c.g_error_matches(err, c.g_io_error_quark(), c.G_IO_ERROR_CANCELLED) != 0) return null;
        }
        const self = of(data);
        if (self.choosing) |cancel| c.g_object_unref(cancel);
        self.choosing = null;
        return if (file == null) null else self;
    }

    fn onExportChosen(source: [*c]c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        var err: [*c]c.GError = null;
        const file = c.gtk_file_dialog_save_finish(@ptrCast(source), result, &err);
        const self = chosen(file, err, data) orelse return;
        defer c.g_object_unref(file);
        const path = c.g_file_get_path(file) orelse return ui.report(self.app.guides.said.set(.not_written));
        defer c.g_free(path);
        ui.report(self.app.guides.exportTo(self.exporting, path));
    }

    fn onImport(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const dialog = self.chooser("Import a Guide") orelse return;
        defer c.g_object_unref(dialog);
        c.gtk_file_dialog_open(dialog, @ptrCast(@alignCast(c.gtk_widget_get_root(self.root))), self.choosing, onImportChosen, self);
    }

    fn onImportChosen(source: [*c]c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        var err: [*c]c.GError = null;
        const file = c.gtk_file_dialog_open_finish(@ptrCast(source), result, &err);
        const self = chosen(file, err, data) orelse return;
        defer c.g_object_unref(file);
        const path = c.g_file_get_path(file) orelse return ui.report(self.app.guides.said.set(.{ .problem = .unreadable }));
        defer c.g_free(path);
        ui.report(self.app.guides.importFrom(path));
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
