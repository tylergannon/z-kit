//! The Offline Areas button and its list, and the card shown while a new area is framed on the map.
//! Handlers only ask the model in `areas.zig`; effects are the only code that touches the widgets.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const areas_mod = @import("areas.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const Areas = areas_mod.Areas;

/// What the free map service lets one guest download take, said wherever a size is chosen.
const limit_words = "One area may hold up to 3,000 tiles and 50 MB: the free map service's limit for a guest.";

pub const Panel = struct {
    gpa: std.mem.Allocator,
    app: *state.App,
    model: *Areas,
    /// The header button that opens the list.
    button: *c.GtkWidget,
    popover: *c.GtkWidget,
    spinner: *c.GtkWidget,
    caption: *c.GtkWidget,
    note: *c.GtkWidget,
    scroll: *c.GtkWidget,
    rows_box: *c.GtkWidget,
    said: *c.GtkWidget,
    totals: *c.GtkWidget,
    add: *c.GtkWidget,
    rows: std.ArrayList(*Row) = .empty,

    const Row = struct {
        panel: *Panel,
        id: u64,
        root: *c.GtkWidget,
        name: *c.GtkWidget,
        entry: *c.GtkWidget,
        detail: *c.GtkWidget,
        bar: *c.GtkWidget,
        status: *c.GtkWidget,
        buttons: *c.GtkWidget,
        go: *c.GtkWidget,
        main: *c.GtkWidget,
        cancel: *c.GtkWidget,
        rename: *c.GtkWidget,
        delete: *c.GtkWidget,
        confirm: *c.GtkWidget,
        confirm_text: *c.GtkWidget,
        /// What the main button does now.
        does: enum { pause, download, update } = .download,
        signals: ui.ConnectionsOf(12) = .{},
    };

    /// `self` must stay at this address. Effects live in `owner`.
    pub fn build(self: *Panel, owner: g.Owner, app: *state.App) !void {
        self.* = .{
            .gpa = owner.rt.allocator,
            .app = app,
            .model = &app.areas,
            .button = ui.widget(c.gtk_menu_button_new()),
            .popover = ui.widget(c.gtk_popover_new()),
            .spinner = ui.widget(c.gtk_spinner_new()),
            .caption = ui.label("Offline Areas", null),
            .note = ui.label("", "dim"),
            .scroll = ui.widget(c.gtk_scrolled_window_new()),
            .rows_box = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .said = ui.label("", "problem"),
            .totals = ui.label("", "dim"),
            .add = ui.widget(c.gtk_button_new_with_label("New Area\u{2026}")),
        };
        // Until the caller packs the button it belongs to nobody: on failure, let it go.
        errdefer c.g_object_unref(c.g_object_ref_sink(self.button));
        const face = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.append(face, self.spinner);
        ui.append(face, self.caption);
        ui.append(face, ui.widget(c.gtk_image_new_from_icon_name("pan-down-symbolic")));
        c.gtk_menu_button_set_child(@ptrCast(self.button), face);
        c.gtk_widget_set_tooltip_text(self.button, "Keep parts of the map on this computer");
        c.gtk_menu_button_set_popover(@ptrCast(self.button), self.popover);
        ui.connect(self.popover, "show", onShown, self);
        ui.connect(self.popover, "closed", onClosed, self);

        const root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
        ui.addClass(root, "areas");
        c.gtk_widget_set_size_request(root, 430, -1);
        c.gtk_popover_set_child(@ptrCast(self.popover), root);
        ui.append(root, ui.label("Offline Areas", "areas-title"));
        wrap(self.note, 52);
        ui.addClass(self.note, "areas-note");
        ui.append(root, self.note);
        c.gtk_scrolled_window_set_policy(@ptrCast(self.scroll), c.GTK_POLICY_NEVER, c.GTK_POLICY_AUTOMATIC);
        c.gtk_scrolled_window_set_propagate_natural_height(@ptrCast(self.scroll), 1);
        c.gtk_scrolled_window_set_max_content_height(@ptrCast(self.scroll), 440);
        c.gtk_scrolled_window_set_child(@ptrCast(self.scroll), self.rows_box);
        ui.append(root, self.scroll);
        wrap(self.said, 52);
        ui.addClass(self.said, "areas-note");
        ui.append(root, self.said);

        const foot = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 10);
        ui.addClass(foot, "areas-foot");
        wrap(self.totals, 36);
        c.gtk_widget_set_hexpand(self.totals, 1);
        ui.append(foot, self.totals);
        c.gtk_widget_set_valign(self.add, c.GTK_ALIGN_CENTER);
        ui.addClass(self.add, "suggested-action");
        c.gtk_widget_set_tooltip_text(self.add, "Frame a part of the map and see what it takes before anything is downloaded");
        ui.connect(self.add, "clicked", onAdd, self);
        ui.append(foot, self.add);
        ui.append(root, foot);

        _ = try g.RenderEffect.new(owner, self, showList);
        _ = try g.RenderEffect.new(owner, self, showButton);
        _ = try g.watch(owner, self, asked, open, false);
        try owner.onCleanup(self, dropRows);
    }

    fn wrap(label: *c.GtkWidget, chars: c_int) void {
        c.gtk_label_set_wrap(@ptrCast(label), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(label), chars);
        c.gtk_label_set_xalign(@ptrCast(label), 0);
    }

    fn dropRows(self: *Panel) void {
        for (self.rows.items) |row| {
            row.signals.disconnectAll();
            self.gpa.destroy(row);
        }
        self.rows.deinit(self.gpa);
        self.rows = .empty;
    }

    fn asked(self: *Panel) anyerror!u32 {
        return self.model.asked.get();
    }

    /// Preferences asked for the list: show the button and open it.
    fn open(self: *Panel, _: u32, _: ?u32) anyerror!void {
        c.gtk_widget_set_visible(self.button, 1);
        c.gtk_menu_button_popup(@ptrCast(self.button));
    }

    // ---- effects ----

    fn showButton(self: *Panel) anyerror!void {
        const busy = try self.model.busy();
        c.gtk_widget_set_visible(self.spinner, @intFromBool(busy != 0));
        c.gtk_spinner_set_spinning(@ptrCast(self.spinner), @intFromBool(busy != 0));
        if (busy != 0) {
            ui.setTextFmt(self.caption, "Downloading {d} {s}", .{ busy, if (busy == 1) "area" else "areas" });
        } else ui.setText(self.caption, "Offline Areas");
    }

    fn showList(self: *Panel) anyerror!void {
        const model = self.model;
        const list = try model.list();
        const loaded = try model.loaded.get();
        const totals = try model.totals.get();
        const browsed = try self.app.cache.used.get();
        const said = try model.said.get();

        const open_ = model.closed == .open;
        c.gtk_widget_set_sensitive(self.add, @intFromBool(open_));
        const note: [:0]const u8 = switch (model.closed) {
            .open => if (!loaded) "Reading the list\u{2026}" else if (list.len == 0) "No offline areas yet. Frame a part of the map to keep it on this computer: the map, and the names on it, then work there without a connection." else "",
            .none => "No map folder is open, so nothing can be kept on this computer.",
            .in_use => "Another Maps window is already using the map folder. Offline areas can't be shown or changed from this one. Close the other window, then start Maps again.",
            .broken => "The map folder could not be opened, so offline areas can't be shown or changed.",
        };
        c.gtk_label_set_text(@ptrCast(self.note), note.ptr);
        c.gtk_widget_set_visible(self.note, @intFromBool(note.len != 0));
        c.gtk_label_set_text(@ptrCast(self.said), said.words().ptr);
        c.gtk_widget_set_visible(self.said, @intFromBool(said != .none));
        c.gtk_widget_set_visible(self.scroll, @intFromBool(list.len != 0));

        var same = list.len == self.rows.items.len;
        if (same) for (list, self.rows.items) |*info, row| {
            if (info.id != row.id) same = false;
        };
        if (!same) try self.rebuild(list);
        for (list, self.rows.items) |*info, row| self.showRow(row, info);

        var a: [32]u8 = undefined;
        var b: [32]u8 = undefined;
        var f: [32]u8 = undefined;
        // Rows that overlap add up to more than the total: said, so it is not taken for a mistake.
        const shared: []const u8 = if (list.len > 1) " (tiles that areas share are counted once)" else "";
        if (!open_) {
            ui.setText(self.totals, "");
        } else if (totals.free) |free| {
            ui.setTextFmt(self.totals, "Offline areas: {s}{s}\nBrowsed map: {s} (cleared separately)\nFree on this disk: {s}", .{ areas_mod.sizeText(&a, totals.areas), shared, areas_mod.sizeText(&b, browsed), areas_mod.sizeText(&f, free) });
        } else ui.setTextFmt(self.totals, "Offline areas: {s}{s}\nBrowsed map: {s} (cleared separately)", .{ areas_mod.sizeText(&a, totals.areas), shared, areas_mod.sizeText(&b, browsed) });
    }

    fn rebuild(self: *Panel, list: []const areas_mod.Info) !void {
        for (self.rows.items) |row| {
            row.signals.disconnectAll();
            c.gtk_box_remove(@ptrCast(self.rows_box), row.root);
            self.gpa.destroy(row);
        }
        self.rows.clearRetainingCapacity();
        try self.rows.ensureTotalCapacity(self.gpa, list.len);
        for (list) |*info| {
            const row = try self.gpa.create(Row);
            self.rows.appendAssumeCapacity(row);
            self.buildRow(row, info.id);
        }
    }

    fn small(text: [*:0]const u8, tip: [*:0]const u8) *c.GtkWidget {
        const button = ui.widget(c.gtk_button_new_with_label(text));
        c.gtk_widget_set_tooltip_text(button, tip);
        return button;
    }

    fn buildRow(self: *Panel, row: *Row, id: u64) void {
        row.* = .{
            .panel = self,
            .id = id,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 3),
            .name = ui.label("", "row-name"),
            .entry = ui.widget(c.gtk_entry_new()),
            .detail = ui.label("", "dim"),
            .bar = ui.widget(c.gtk_progress_bar_new()),
            .status = ui.label("", "dim"),
            .buttons = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6),
            .go = small("Go To", "Show this area on the map"),
            .main = small("Resume", ""),
            .cancel = small("Cancel", ""),
            .rename = small("Rename", "Give this area another name"),
            .delete = small("Delete\u{2026}", "Take this area off this computer"),
            .confirm = ui.box(c.GTK_ORIENTATION_VERTICAL, 6),
            .confirm_text = ui.label("", null),
        };
        ui.addClass(row.root, "area");
        c.gtk_label_set_ellipsize(@ptrCast(row.name), c.PANGO_ELLIPSIZE_END);
        c.gtk_label_set_max_width_chars(@ptrCast(row.name), 44);
        ui.append(row.root, row.name);
        ui.limitBytes(row.entry, areas_mod.max_name_bytes);
        ui.a11yName(row.entry, "Area name");
        c.gtk_widget_set_visible(row.entry, 0);
        row.signals.connect(row.entry, "activate", onRenamed, row);
        ui.append(row.root, row.entry);
        ui.append(row.root, row.detail);
        ui.append(row.root, row.bar);
        wrap(row.status, 54);
        ui.append(row.root, row.status);
        for ([_]*c.GtkWidget{ row.go, row.main, row.cancel, row.rename, row.delete }) |button| ui.append(row.buttons, button);
        row.signals.connect(row.go, "clicked", onGo, row);
        row.signals.connect(row.main, "clicked", onMain, row);
        row.signals.connect(row.cancel, "clicked", onCancel, row);
        row.signals.connect(row.rename, "clicked", onRename, row);
        row.signals.connect(row.delete, "clicked", onDelete, row);
        ui.append(row.root, row.buttons);

        ui.addClass(row.confirm, "area-confirm");
        wrap(row.confirm_text, 54);
        ui.append(row.confirm, row.confirm_text);
        const choice = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        const yes = ui.widget(c.gtk_button_new_with_label("Delete Area"));
        ui.addClass(yes, "destructive-action");
        const no = ui.widget(c.gtk_button_new_with_label("Keep"));
        row.signals.connect(yes, "clicked", onDeleteSure, row);
        row.signals.connect(no, "clicked", onKeep, row);
        ui.append(choice, no);
        ui.append(choice, yes);
        ui.append(row.confirm, choice);
        c.gtk_widget_set_visible(row.confirm, 0);
        ui.append(row.root, row.confirm);
        ui.append(self.rows_box, row.root);
    }

    fn showRow(self: *Panel, row: *Row, info: *const areas_mod.Info) void {
        const model = self.model;
        const phase = model.phase(info);
        const p = info.progress;
        ui.setText(row.name, info.name());

        var s: [32]u8 = undefined;
        var when: [64]u8 = undefined;
        ui.setTextFmt(row.detail, "{s} on disk \u{00B7} {s} \u{00B7} zoom {d}\u{2013}{d}", .{
            areas_mod.sizeText(&s, p.bytes), day(&when, info.updated_at), info.spec.min_zoom, info.spec.max_zoom,
        });

        c.gtk_widget_set_visible(row.bar, @intFromBool(phase != .ready));
        const fraction = if (p.total_tiles == 0) 0 else @as(f64, @floatFromInt(p.done_tiles)) / @as(f64, @floatFromInt(p.total_tiles));
        // Never quite empty: a sliver shows that there is a bar at all.
        c.gtk_progress_bar_set_fraction(@ptrCast(row.bar), @max(0.02, fraction));

        var d: [16]u8 = undefined;
        var n: [16]u8 = undefined;
        const done = areas_mod.countText(&d, p.done_tiles);
        const total = areas_mod.countText(&n, p.total_tiles);
        const kept = if (info.updating) " The copy you have stays in use until the new one is whole." else "";
        c.gtk_widget_remove_css_class(row.status, "problem");
        switch (phase) {
            .ready => ui.setText(row.status, "Ready: the map here works without a connection."),
            .downloading => ui.setTextFmt(row.status, "{s} \u{00B7} {s} of {s} tiles.{s}", .{ if (info.updating) "Updating" else "Downloading", done, total, kept }),
            .paused => if (model.faultOf(info.id)) |fault| {
                ui.setTextFmt(row.status, "Paused at {s} of {s} tiles. {s}{s}", .{ done, total, fault.words(), kept });
            } else if (self.app.prefs.offline_only.get() catch false) {
                // Nothing stopped it this time round, but one thing would: said before Resume is tried.
                ui.setTextFmt(row.status, "Paused at {s} of {s} tiles. {s}{s}", .{ done, total, areas_mod.Fault.offline.words(), kept });
            } else ui.setTextFmt(row.status, "Paused at {s} of {s} tiles. Nothing is lost; Resume carries on from here.{s}", .{ done, total, kept }),
            .failed => {
                const why: [:0]const u8 = if (model.faultOf(info.id)) |fault| fault.words() else "A tile could not be fetched. What was saved is kept.";
                ui.setTextFmt(row.status, "Stopped at {s} of {s} tiles. {s}{s}", .{ done, total, why, kept });
                c.gtk_widget_add_css_class(row.status, "problem");
            },
        }

        const label: [*:0]const u8, const tip: [*:0]const u8 = switch (phase) {
            .downloading => .{ "Pause", "Stop after the tile now coming in; everything so far is kept" },
            .paused => .{ "Resume", "Carry on from where it stopped" },
            .failed => .{ "Retry", "Try again from where it stopped" },
            .ready => .{ "Update", "Download this area afresh. The copy you have stays in use until the new one is whole." },
        };
        row.does = switch (phase) {
            .downloading => .pause,
            .paused, .failed => .download,
            .ready => .update,
        };
        c.gtk_button_set_label(@ptrCast(row.main), label);
        c.gtk_widget_set_tooltip_text(row.main, tip);
        c.gtk_widget_set_visible(row.cancel, @intFromBool(phase != .ready));
        if (info.updating) {
            c.gtk_button_set_label(@ptrCast(row.cancel), "Cancel Update");
            c.gtk_widget_set_tooltip_text(row.cancel, "Throw away the unfinished update. The copy you have stays.");
        } else {
            c.gtk_button_set_label(@ptrCast(row.cancel), "Cancel");
            c.gtk_widget_set_tooltip_text(row.cancel, "Stop, throw away what was downloaded of this area, and take it off the list");
        }
        // With one area, all of it goes. With others, only what they do not also cover: no size is promised.
        if (model.infos.len < 2) {
            ui.setTextFmt(row.confirm_text, "Delete \u{201C}{s}\u{201D}? Its {s} of map comes off this computer and the map here will need a connection again.", .{ info.name(), areas_mod.sizeText(&s, p.bytes) });
        } else ui.setTextFmt(row.confirm_text, "Delete \u{201C}{s}\u{201D}? Only the tiles no other offline area covers come off this computer; the rest stay with those areas. Where the map goes, it will need a connection again.", .{info.name()});
    }

    /// The day an area was last downloaded whole, in this computer's own time.
    fn day(buf: []u8, unix: i64) []const u8 {
        if (unix == 0) return "Not whole yet";
        const when = c.g_date_time_new_from_unix_local(unix) orelse return "Updated";
        defer c.g_date_time_unref(when);
        const text = c.g_date_time_format(when, "%-e %b %Y") orelse return "Updated";
        defer c.g_free(text);
        return std.fmt.bufPrint(buf, "Updated {s}", .{std.mem.span(text)}) catch "Updated";
    }

    // ---- handlers ----

    fn onShown(_: ?*c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Panel = @ptrCast(@alignCast(data.?));
        ui.report(self.model.panel_open.set(true));
        ui.report(self.model.refresh());
        if (self.app.cache.net) |net| ui.report(net.measure());
    }

    fn onClosed(_: ?*c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Panel = @ptrCast(@alignCast(data.?));
        ui.report(self.model.panel_open.set(false));
    }

    fn onAdd(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Panel = @ptrCast(@alignCast(data.?));
        c.gtk_popover_popdown(@ptrCast(self.popover));
        ui.report(self.model.startFraming());
    }

    fn rowOf(data: ?*anyopaque) *Row {
        return @ptrCast(@alignCast(data.?));
    }

    fn onGo(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        ui.report(row.panel.model.goTo(row.id));
    }

    fn onMain(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        const model = row.panel.model;
        ui.report(switch (row.does) {
            .pause => model.pause(row.id),
            .download => model.download(row.id),
            .update => model.update(row.id),
        });
    }

    fn onCancel(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        ui.report(row.panel.model.cancel(row.id));
    }

    fn onRename(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        if (c.gtk_widget_get_visible(row.entry) != 0) return onRenamed(null, data);
        c.gtk_editable_set_text(@ptrCast(row.entry), c.gtk_label_get_text(@ptrCast(row.name)));
        c.gtk_widget_set_visible(row.entry, 1);
        c.gtk_widget_set_visible(row.name, 0);
        c.gtk_button_set_label(@ptrCast(row.rename), "Done");
        _ = c.gtk_widget_grab_focus(row.entry);
    }

    fn onRenamed(_: ?*c.GtkEntry, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        const text = std.mem.span(@as([*:0]const u8, c.gtk_editable_get_text(@ptrCast(row.entry))));
        ui.report(row.panel.model.rename(row.id, text));
        c.gtk_widget_set_visible(row.entry, 0);
        c.gtk_widget_set_visible(row.name, 1);
        c.gtk_button_set_label(@ptrCast(row.rename), "Rename");
    }

    fn onDelete(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        c.gtk_widget_set_visible(row.confirm, 1);
        c.gtk_widget_set_visible(row.buttons, 0);
    }

    fn onKeep(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        c.gtk_widget_set_visible(row.confirm, 0);
        c.gtk_widget_set_visible(row.buttons, 1);
    }

    fn onDeleteSure(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        ui.report(row.panel.model.remove(row.id));
    }
};

/// Floats over the main map while a new area is framed: its name, what the
/// frame would take, what will and will not work there, and Download.
pub const FrameCard = struct {
    app: *state.App,
    model: *Areas,
    root: *c.GtkWidget,
    entry: *c.GtkWidget,
    cost: *c.GtkWidget,
    disk: *c.GtkWidget,
    problem: *c.GtkWidget,
    download: *c.GtkWidget,
    was_on: bool = false,

    /// `self` must stay at this address. The caller puts `root` over the main map.
    pub fn build(self: *FrameCard, owner: g.Owner, app: *state.App) !void {
        self.* = .{
            .app = app,
            .model = &app.areas,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 6),
            .entry = ui.widget(c.gtk_entry_new()),
            .cost = ui.label("", "frame-cost"),
            .disk = ui.label("", "dim"),
            .problem = ui.label("", "problem"),
            .download = ui.widget(c.gtk_button_new_with_label("Download")),
        };
        errdefer c.g_object_unref(c.g_object_ref_sink(self.root));
        const root = self.root;
        ui.addClass(root, "card");
        ui.addClass(root, "frame-card");
        c.gtk_widget_set_size_request(root, areas_mod.card_width, -1);
        c.gtk_widget_set_visible(root, 0);
        ui.a11yName(root, "New offline area");
        ui.append(root, ui.label("New Offline Area", "frame-title"));
        ui.append(root, lines("Move and zoom the map until the frame holds what you want to keep.", "dim"));
        c.gtk_entry_set_placeholder_text(@ptrCast(self.entry), "Name (optional)");
        ui.a11yName(self.entry, "Area name");
        ui.limitBytes(self.entry, areas_mod.max_name_bytes);
        ui.connect(self.entry, "activate", onDownload, self);
        ui.append(root, self.entry);
        ui.append(root, self.cost);
        ui.append(root, lines("Zoom levels 0\u{2013}14. Closer views, 15 to 19, are drawn sharp from level 14.", "dim"));
        ui.append(root, self.disk);
        ui.append(root, lines(limit_words, "dim"));
        Panel.wrap(self.problem, 40);
        ui.append(root, self.problem);
        ui.append(root, ui.label("What works there offline", "frame-section"));
        ui.append(root, point("\u{2713}", "The map, and your saved places and guides"));
        ui.append(root, point("\u{2248}", "Search by the names on the downloaded map: a street is found at about the right spot; house numbers and some businesses are not"));
        ui.append(root, point("\u{2717}", "Directions outside Portland still need a connection"));
        const choice = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
        c.gtk_widget_set_halign(choice, c.GTK_ALIGN_END);
        const cancel = ui.widget(c.gtk_button_new_with_label("Cancel"));
        ui.connect(cancel, "clicked", onCancel, self);
        ui.addClass(self.download, "suggested-action");
        ui.connect(self.download, "clicked", onDownload, self);
        ui.append(choice, cancel);
        ui.append(choice, self.download);
        ui.append(root, choice);
        const keys = c.gtk_event_controller_key_new();
        ui.connect(keys, "key-pressed", onKey, self);
        c.gtk_widget_add_controller(root, keys);
        _ = try g.RenderEffect.new(owner, self, show);
    }

    /// One line of a list: its sign, and its words wrapping under themselves, not under the sign.
    fn point(sign: [*:0]const u8, text: [*:0]const u8) *c.GtkWidget {
        const row = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 7);
        const mark = ui.label(sign, null);
        c.gtk_widget_set_valign(mark, c.GTK_ALIGN_START);
        c.gtk_widget_set_size_request(mark, 12, -1);
        ui.append(row, mark);
        ui.append(row, lines(text, null));
        return row;
    }

    fn lines(text: [*:0]const u8, class: ?[*:0]const u8) *c.GtkWidget {
        const label = ui.label(text, class);
        Panel.wrap(label, 40);
        return label;
    }

    fn show(self: *FrameCard) anyerror!void {
        const preview = try self.model.preview.get();
        const on = preview != null;
        c.gtk_widget_set_visible(self.root, @intFromBool(on));
        defer self.was_on = on;
        const frame = preview orelse return;
        if (!self.was_on) {
            c.gtk_editable_set_text(@ptrCast(self.entry), "");
            _ = c.gtk_widget_grab_focus(self.entry);
        }
        // Beside the frame in a wide map, below it in a narrow one: where `frameOn` left the room.
        const pane = try self.app.panes[0].get();
        const wide = if (pane) |main| (try main.size.get()).w >= areas_mod.narrow_below else true;
        c.gtk_widget_set_halign(self.root, if (wide) c.GTK_ALIGN_END else c.GTK_ALIGN_FILL);
        c.gtk_widget_set_valign(self.root, if (wide) c.GTK_ALIGN_CENTER else c.GTK_ALIGN_END);
        // At the foot of a narrow map it stands clear of the scale and the map's credits.
        if (wide) c.gtk_widget_remove_css_class(self.root, "low") else ui.addClass(self.root, "low");

        const totals = try self.model.totals.get();
        const saving = try self.model.saving.get();
        const said = try self.model.said.get();
        var n: [16]u8 = undefined;
        var r: [24]u8 = undefined;
        var f: [32]u8 = undefined;
        if (totals.free) |free| ui.setTextFmt(self.disk, "Free on this disk: {s}", .{areas_mod.sizeText(&f, free)}) else ui.setText(self.disk, "Free room on this disk could not be told.");
        var ok = false;
        if (frame.bounds == null) {
            ui.setText(self.cost, "No map to frame here");
            ui.setText(self.problem, "Move the map so the frame holds some ground.");
        } else {
            ui.setTextFmt(self.cost, "Roughly {s} ({s} tiles)", .{ areas_mod.rough(&r, frame.bytes), areas_mod.countText(&n, frame.tiles) });
            if (!frame.allowed) {
                ui.setText(self.problem, "This frame is over the limit for one area, so it can't be downloaded. Zoom in until it holds a city or a district, and save a second area for the rest.");
            } else if (totals.free != null and totals.free.? < frame.bytes) {
                ui.setText(self.problem, "There is not enough free room on this disk for this area.");
            } else if (said != .none) {
                c.gtk_label_set_text(@ptrCast(self.problem), said.words().ptr);
                ok = true;
            } else {
                // Not a refusal, but what Download will and will not do right now.
                ui.setText(self.problem, if (try self.app.prefs.offline_only.get()) "Offline Only is on: the area is saved now. What of its map is not on this computer yet is fetched once you switch that off and press Resume." else "");
                ok = true;
            }
        }
        c.gtk_widget_set_visible(self.problem, @intFromBool(c.gtk_label_get_text(@ptrCast(self.problem))[0] != 0));
        c.gtk_widget_set_sensitive(self.download, @intFromBool(ok and !saving));
        c.gtk_button_set_label(@ptrCast(self.download), if (saving) "Saving\u{2026}" else "Download");
    }

    fn of(data: ?*anyopaque) *FrameCard {
        return @ptrCast(@alignCast(data.?));
    }

    fn onCancel(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).model.stopFraming());
    }

    fn onDownload(_: ?*c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (c.gtk_widget_get_sensitive(self.download) == 0) return;
        const text = std.mem.span(@as([*:0]const u8, c.gtk_editable_get_text(@ptrCast(self.entry))));
        ui.report(self.model.save(text));
    }

    fn onKey(_: ?*c.GtkEventControllerKey, keyval: c.guint, _: c.guint, _: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        if (keyval != c.GDK_KEY_Escape) return 0;
        ui.report(of(data).model.stopFraming());
        return 1;
    }
};
