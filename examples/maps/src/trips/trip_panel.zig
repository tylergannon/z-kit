//! The trip panel: name, travel mode, the ordered visits, the visit inspector
//! and the file buttons.
//!
//! Everything shown here follows the trip Store through effects. Handlers only
//! call `Trips` input methods or set one store field. The part that shows one
//! trip (`DocView`) is created under that trip's Owner, so replacing the trip
//! takes its rows, editors and effects down with it.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const s = @import("reactive_stores");
const mapdata = @import("../portland/mapdata.zig");
const state = @import("../state.zig");
const trip = @import("trip.zig");
const route = @import("route.zig");
const geo = @import("../geo.zig");
const trip_file = @import("trip_file.zig");
const far = @import("far.zig");
const prefs = @import("../prefs.zig");
const tools_mod = @import("../points/tools.zig");
const trail_mod = @import("trail.zig");
const ui = @import("../ui.zig");
const guides_mod = @import("../guides/guides.zig");
const App = state.App;
const Trips = trip.Trips;
const VisitId = trip.VisitId;
const PlaceIndex = mapdata.PlaceIndex;

pub const TripPanel = struct {
    gpa: std.mem.Allocator,
    app: *App,
    trips: *Trips,
    owner: g.Owner,
    window: *c.GtkWidget,
    root: *c.GtkWidget,
    /// Where the open trip's view sits.
    holder: *c.GtkWidget,
    notice: *c.GtkWidget,
    /// "New", or "Discard" while its warning shows.
    new_button: ?*c.GtkWidget = null,
    trail_status: *c.GtkWidget,
    trail_record: *c.GtkWidget,
    trail_export: *c.GtkWidget,
    view: ?*DocView = null,
    file: ?[*:0]u8,
    notice_timer: c.guint = 0,
    /// Cancels a file dialog that is still open when the panel closes.
    choosing: ?*c.GCancellable = null,
    /// The trail as it stood when Export was pressed, kept while the file is being chosen:
    /// what is written is what was on show then, whatever the route has become since.
    exporting: ?[]u8 = null,
    signals: ui.Connections = .{},

    pub const width = 316;

    pub fn create(gpa: std.mem.Allocator, app: *App, window: *c.GtkWidget) !*TripPanel {
        const self = try gpa.create(TripPanel);
        errdefer gpa.destroy(self);
        const owner = try app.owner.child();
        errdefer owner.deinit();
        self.* = .{
            .gpa = gpa,
            .app = app,
            .trips = &app.trips,
            .owner = owner,
            .window = window,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .holder = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .notice = ui.label("", "trip-notice"),
            .trail_status = ui.label("", "dim"),
            .trail_record = ui.widget(c.gtk_button_new_with_label("Record")),
            .trail_export = ui.widget(c.gtk_button_new_with_label("Export\u{2026}")),
            .file = trip_file.defaultPath(),
        };
        errdefer if (self.file) |path| c.g_free(path);
        _ = c.g_object_ref_sink(self.root);
        errdefer c.g_object_unref(self.root);
        ui.addClass(self.root, "trip-panel");
        c.gtk_widget_set_size_request(self.root, width, -1);
        // Entries inside would otherwise make the whole panel claim spare width from the map.
        c.gtk_widget_set_hexpand(self.root, 0);
        c.gtk_widget_set_vexpand(self.holder, 1);
        ui.append(self.root, self.holder);

        errdefer self.signals.disconnectAll();
        c.gtk_label_set_wrap(@ptrCast(self.notice), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.notice), 36);
        ui.append(self.root, self.notice);
        self.buildTrail();
        const files = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.addClass(files, "trip-files");
        c.gtk_box_set_homogeneous(@ptrCast(files), 1);
        const buttons = [_]struct { [*:0]const u8, [*:0]const u8, *const fn (?*c.GtkButton, ?*anyopaque) callconv(.c) void }{
            .{ "New", "Start an empty trip", onNew },
            .{ "Save", "Write this trip to its file", onSave },
            .{ "Reopen", "Drop unsaved changes and load the saved trip again", onReopen },
            .{ "Merge\u{2026}", "Fold another copy of this trip into the open one, keeping what you have open", onMerge },
        };
        for (buttons) |spec| {
            const button = ui.widget(c.gtk_button_new_with_label(spec[0]));
            c.gtk_widget_set_tooltip_text(button, spec[1]);
            self.signals.connect(button, "clicked", spec[2], self);
            if (self.new_button == null) self.new_button = button;
            ui.append(files, button);
        }
        ui.append(self.root, files);

        errdefer if (self.view) |view| view.owner.deinit();
        _ = try g.RenderEffect.new(owner, self, showDoc);
        _ = try g.RenderEffect.new(owner, self, showNotice);
        _ = try g.RenderEffect.new(owner, self, showTrail);
        return self;
    }

    pub fn destroy(self: *TripPanel) void {
        if (self.view) |view| view.owner.deinit();
        self.owner.deinit();
        self.signals.disconnectAll();
        if (self.notice_timer != 0) _ = c.g_source_remove(self.notice_timer);
        if (self.choosing) |cancel| {
            c.g_cancellable_cancel(cancel);
            c.g_object_unref(cancel);
        }
        self.dropExport();
        if (self.file) |path| c.g_free(path);
        c.g_object_unref(self.root);
        self.gpa.destroy(self);
    }

    /// The trail strip: record a simulated walk along the route, then export it.
    fn buildTrail(self: *TripPanel) void {
        const strip = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.addClass(strip, "trail");
        const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 1);
        c.gtk_widget_set_hexpand(text, 1);
        c.gtk_widget_set_valign(text, c.GTK_ALIGN_CENTER);
        ui.append(text, ui.label("Simulated GPS trail", "trail-title"));
        c.gtk_label_set_ellipsize(@ptrCast(self.trail_status), c.PANGO_ELLIPSIZE_END);
        c.gtk_label_set_max_width_chars(@ptrCast(self.trail_status), 8);
        c.gtk_label_set_xalign(@ptrCast(self.trail_status), 0);
        c.gtk_widget_set_halign(self.trail_status, c.GTK_ALIGN_FILL);
        ui.append(text, self.trail_status);
        ui.append(strip, text);
        c.gtk_widget_set_valign(self.trail_record, c.GTK_ALIGN_CENTER);
        self.signals.connect(self.trail_record, "clicked", onTrailRecord, self);
        ui.append(strip, self.trail_record);
        c.gtk_widget_set_valign(self.trail_export, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_tooltip_text(self.trail_export, "Save the recorded trail as a GPX file");
        self.signals.connect(self.trail_export, "clicked", onTrailExport, self);
        ui.append(strip, self.trail_export);
        ui.append(self.root, strip);
    }

    fn showTrail(self: *TripPanel) anyerror!void {
        const trail = &self.app.trail;
        const status = try trail.status.get();
        const count = try trail.count.get();
        const legs = try self.trips.legs.get();
        // The simulated walk follows the route on show, wherever in the world it is.
        const routed = !legs.none and !legs.stale and legs.failure == .none and legs.total().routed != 0;
        const pace: u32 = if (legs.source == .service) @intFromFloat(trail_mod.speedFor(legs.total().seconds)) else trail_mod.speed;
        c.gtk_button_set_label(@ptrCast(self.trail_record), if (status == .recording) "Stop" else "Record");
        c.gtk_widget_set_tooltip_text(self.trail_record, if (status == .recording) "Stop recording" else "Walk the route on show and record where the simulated GPS goes");
        c.gtk_widget_set_sensitive(self.trail_record, @intFromBool(status == .recording or routed));
        // Not while new directions are on their way: the trail on show is about to be put away.
        c.gtk_widget_set_sensitive(self.trail_export, @intFromBool(status == .finished and count > 1 and !legs.stale));
        switch (status) {
            .idle => if (routed) ui.setTextFmt(self.trail_status, "Plays at {d}\u{00D7} speed", .{pace}) else ui.setText(self.trail_status, "Needs a route"),
            .recording => ui.setTextFmt(self.trail_status, "Recording \u{00B7} {d} points", .{count}),
            .finished => ui.setTextFmt(self.trail_status, "{d} points recorded", .{count}),
        }
    }

    fn onTrailRecord(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const trail = &of(data).app.trail;
        const recording = (trail.status.getUntracked() catch return) == .recording;
        ui.report(trail.record(!recording));
    }

    fn onTrailExport(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.choosing != null) return;
        self.dropExport();
        self.exporting = self.trailBytes() orelse return self.say(.failed);
        const dialog = c.gtk_file_dialog_new();
        defer c.g_object_unref(dialog);
        c.gtk_file_dialog_set_title(dialog, "Export the Trail as GPX");
        c.gtk_file_dialog_set_modal(dialog, 1);
        c.gtk_file_dialog_set_initial_name(dialog, "trail.gpx");
        if (self.file) |path| {
            const dir = c.g_path_get_dirname(path);
            defer c.g_free(dir);
            const folder = c.g_file_new_for_path(dir);
            defer c.g_object_unref(folder);
            c.gtk_file_dialog_set_initial_folder(dialog, folder);
        }
        self.choosing = c.g_cancellable_new();
        c.gtk_file_dialog_save(dialog, @ptrCast(self.window), self.choosing, onTrailChosen, self);
    }

    fn onTrailChosen(source: [*c]c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        var err: [*c]c.GError = null;
        const file = c.gtk_file_dialog_save_finish(@ptrCast(source), result, &err);
        if (file == null) {
            defer c.g_error_free(err);
            // Cancelled by `destroy`: the panel is gone, so `data` must not be touched.
            if (c.g_error_matches(err, c.g_io_error_quark(), c.G_IO_ERROR_CANCELLED) != 0) return;
            const self = of(data);
            if (self.choosing) |cancel| c.g_object_unref(cancel);
            self.choosing = null;
            self.dropExport();
            return;
        }
        defer c.g_object_unref(file);
        const self = of(data);
        if (self.choosing) |cancel| c.g_object_unref(cancel);
        self.choosing = null;
        defer self.dropExport();
        const bytes = self.exporting orelse return self.say(.failed);
        const path = c.g_file_get_path(file) orelse return self.say(.failed);
        defer c.g_free(path);
        if (c.g_file_set_contents(path, bytes.ptr, @intCast(bytes.len), null) == 0) return self.say(.failed);
        self.say(.exported);
    }

    /// The recorded trail as a GPX file's bytes, the caller's to free. Null when there is no trail to write.
    fn trailBytes(self: *TripPanel) ?[]u8 {
        // The trip's own name when it has one, and always what kind of trail this is.
        var name_buf: [64]u8 = undefined;
        var title_buf: [96]u8 = undefined;
        const name = self.tripName(&name_buf);
        const title = if (name.len != 0) std.fmt.bufPrint(&title_buf, "{s} (Simulated GPS trail)", .{name}) catch name else "Simulated GPS trail";
        return self.app.trail.gpx(self.gpa, title) catch null;
    }

    fn dropExport(self: *TripPanel) void {
        if (self.exporting) |bytes| self.gpa.free(bytes);
        self.exporting = null;
    }

    /// Writes the recorded trail to `path` as GPX. With no trail, the file is left as it was.
    pub fn exportTrail(self: *TripPanel, path: [*:0]const u8) void {
        const bytes = self.trailBytes() orelse return self.say(.failed);
        defer self.gpa.free(bytes);
        if (c.g_file_set_contents(path, bytes.ptr, @intCast(bytes.len), null) == 0) return self.say(.failed);
        self.say(.exported);
    }

    fn tripName(self: *TripPanel, buf: []u8) []const u8 {
        const doc = self.trips.active() catch return "";
        const name = doc.store.field(.name).getUntracked() catch return "";
        const len = @min(name.slice().len, buf.len);
        @memcpy(buf[0..len], name.slice()[0..len]);
        return buf[0..len];
    }

    fn of(data: ?*anyopaque) *TripPanel {
        return @ptrCast(@alignCast(data.?));
    }

    // ---- effects ----

    /// Shows the open trip. A different trip gets a wholly new view.
    fn showDoc(self: *TripPanel) anyerror!void {
        const doc = try self.trips.current.get();
        if (self.view) |view| {
            if (view.doc == doc) return;
            view.owner.deinit();
        }
        if (doc) |open| try DocView.create(self, open);
    }

    fn showNotice(self: *TripPanel) anyerror!void {
        const notice = try self.trips.notice.get();
        c.gtk_widget_set_visible(self.notice, @intFromBool(notice != .none));
        c.gtk_widget_remove_css_class(self.notice, "problem");
        // The button says what a press does now: once the warning has gone it starts a new trip again.
        if (self.new_button) |button| c.gtk_button_set_label(@ptrCast(button), if (notice == .confirm_new) "Discard" else "New");
        switch (notice) {
            .none => {},
            .saved => ui.setText(self.notice, "Saved"),
            .exported => ui.setText(self.notice, "Trail exported"),
            .reopened => ui.setText(self.notice, "Reopened the saved trip"),
            .merged => |n| ui.setTextFmt(self.notice, "Merged: {d} kept, {d} added, {d} removed", .{ n.kept, n.added, n.removed }),
            .confirm_new => |n| {
                c.gtk_widget_add_css_class(self.notice, "problem");
                ui.setTextFmt(self.notice, "Press Discard to throw away {s}. Save first to keep {s}.", .{
                    if (n == 1) "this visit" else "these visits", if (n == 1) "it" else "them",
                });
            },
            .full => {
                c.gtk_widget_add_css_class(self.notice, "problem");
                ui.setTextFmt(self.notice, "This trip has {d} visits, as many as a trip holds. Nothing was added. Remove a visit to add another.", .{trip.max_stops});
            },
            .no_file, .unreadable, .not_a_trip, .failed => {
                c.gtk_widget_add_css_class(self.notice, "problem");
                ui.setText(self.notice, switch (notice) {
                    .no_file => "There is no saved trip yet",
                    .unreadable => "That file could not be read",
                    .not_a_trip => "That file is not a trip, so nothing was changed",
                    else => "The trip could not be saved",
                });
            },
        }
    }

    // ---- handlers ----

    /// Writes the notice input and arms the timer that clears it.
    fn say(self: *TripPanel, notice: trip.Notice) void {
        ui.report(self.trips.notice.set(notice));
        if (self.notice_timer != 0) _ = c.g_source_remove(self.notice_timer);
        self.notice_timer = c.g_timeout_add(5000, onNoticeDone, self);
    }

    fn onNoticeDone(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        self.notice_timer = 0;
        ui.report(self.trips.notice.set(.none));
        return 0;
    }

    fn problem(err: anyerror) trip.Notice {
        return switch (err) {
            error.NoFile => .no_file,
            error.Unreadable => .unreadable,
            error.NotATrip => .not_a_trip,
            else => .failed,
        };
    }

    fn onNew(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const trips = self.trips;
        // A trip with visits in it is only thrown away on a second press, while the warning shows.
        const visits = (trips.sequence.getUntracked() catch return).len;
        // The warning is for the visits it counted: a trip changed since is asked about afresh.
        const armed = switch (trips.notice.getUntracked() catch return) {
            .confirm_new => |counted| counted == visits,
            else => false,
        };
        if (visits != 0 and !armed) return self.say(.{ .confirm_new = visits });
        trips.open(.{}) catch |err| return ui.report(err);
        self.say(.none);
    }

    fn onSave(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const path = self.file orelse return self.say(.failed);
        const doc = self.trips.active() catch return;
        const value = doc.store.getUntracked() catch |err| return ui.report(err);
        const base = trip_file.save(path, &value) catch |err| return self.say(problem(err));
        // The draft now grows from the file just written.
        self.trips.file_base = base;
        trip_file.saveDraft(path, &value, base);
        self.say(.saved);
    }

    fn onReopen(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const path = self.file orelse return self.say(.no_file);
        const saved = trip_file.load(path) catch |err| return self.say(problem(err));
        self.trips.file_base = trip_file.baseOf(path);
        self.trips.open(saved) catch |err| return ui.report(err);
        self.say(.reopened);
    }

    fn onMerge(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.choosing != null) return;
        const dialog = c.gtk_file_dialog_new();
        defer c.g_object_unref(dialog);
        c.gtk_file_dialog_set_title(dialog, "Merge a Copy of This Trip");
        c.gtk_file_dialog_set_modal(dialog, 1);
        // Trip files first; "All files" stays one click away for a copy saved under another name.
        const filters = c.g_list_store_new(c.gtk_file_filter_get_type());
        defer c.g_object_unref(filters);
        const kinds = [_]struct { [*:0]const u8, [*:0]const u8 }{ .{ "Trips (.zktrip)", "*.zktrip" }, .{ "All files", "*" } };
        for (kinds) |kind| {
            const filter = c.gtk_file_filter_new();
            defer c.g_object_unref(filter);
            c.gtk_file_filter_set_name(filter, kind[0]);
            c.gtk_file_filter_add_pattern(filter, kind[1]);
            c.g_list_store_append(filters, filter);
        }
        c.gtk_file_dialog_set_filters(dialog, @ptrCast(filters));
        if (self.file) |path| {
            const dir = c.g_path_get_dirname(path);
            defer c.g_free(dir);
            const folder = c.g_file_new_for_path(dir);
            defer c.g_object_unref(folder);
            c.gtk_file_dialog_set_initial_folder(dialog, folder);
        }
        self.choosing = c.g_cancellable_new();
        c.gtk_file_dialog_open(dialog, @ptrCast(self.window), self.choosing, onMergeChosen, self);
    }

    fn onMergeChosen(source: [*c]c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        var err: [*c]c.GError = null;
        const file = c.gtk_file_dialog_open_finish(@ptrCast(source), result, &err);
        if (file == null) {
            defer c.g_error_free(err);
            // Cancelled by `destroy`: the panel is gone, so `data` must not be touched.
            if (c.g_error_matches(err, c.g_io_error_quark(), c.G_IO_ERROR_CANCELLED) != 0) return;
            const self = of(data);
            if (self.choosing) |cancel| c.g_object_unref(cancel);
            self.choosing = null;
            return;
        }
        defer c.g_object_unref(file);
        const self = of(data);
        if (self.choosing) |cancel| c.g_object_unref(cancel);
        self.choosing = null;
        const path = c.g_file_get_path(file) orelse return self.say(.unreadable);
        defer c.g_free(path);
        self.mergeFrom(path);
    }

    /// Reads a trip file and folds it into the open trip in place.
    pub fn mergeFrom(self: *TripPanel, path: [*:0]const u8) void {
        // "No saved trip yet" is about this trip's own file; a chosen file that is missing could not be read.
        const revision = trip_file.load(path) catch |err| return self.say(if (err == error.NoFile) .unreadable else problem(err));
        const outcome = self.trips.merge(revision) catch |err| {
            // A patch can report an error after it has already changed the trip.
            ui.report(err);
            return self.say(.failed);
        };
        self.say(outcome);
    }
};

// ---------------------------------------------------------------------------

/// The view of one open trip. Lives under that trip's Owner.
const DocView = struct {
    panel: *TripPanel,
    trips: *Trips,
    doc: *trip.Doc,
    owner: g.Owner,
    root: *c.GtkWidget,
    name: *c.GtkWidget,
    modes: [3]*c.GtkWidget,
    option: *c.GtkWidget,
    summary: *c.GtkWidget,
    /// Who worked the directions out.
    source: *c.GtkWidget,
    /// Why there are none, in a sentence, with Retry when asking again can help.
    trouble: *c.GtkWidget,
    trouble_text: *c.GtkWidget,
    retry: *c.GtkWidget,
    reverse: *c.GtkWidget,
    swap: *c.GtkWidget,
    reorder: *c.GtkWidget,
    list: *c.GtkWidget,
    scroller: *c.GtkWidget,
    empty: *c.GtkWidget,
    from_saved: *c.GtkWidget,
    /// Home and Work as an end of the trip, one click each.
    ends: *c.GtkWidget,
    end_groups: [2]*c.GtkWidget = undefined,

    inspector: *c.GtkWidget,
    insp_head: *c.GtkWidget,
    insp_title: *c.GtkWidget,
    insp_gone: *c.GtkWidget,
    /// The place of the visit the inspector last showed, kept for the "removed" message.
    insp_place: ?mapdata.PlaceIndex = null,
    insp_form: *c.GtkWidget,
    note: *c.GtkWidget,
    arrive: *c.GtkWidget,
    time: *c.GtkWidget,
    earlier: *c.GtkWidget,
    later: *c.GtkWidget,

    /// This view's own "work is on its way" count: directions it reads that are still loading.
    busy: g.Suspense = undefined,
    spinner: *c.GtkWidget,
    show_all: *c.GtkWidget,
    /// The two ways to make the trip, when the network offers a second.
    routes: *c.GtkWidget,
    route_buttons: [2]*c.GtkWidget = undefined,
    steps_head: *c.GtkWidget,
    steps: *c.GtkWidget,
    step_at: [max_steps]Trips.Turn = undefined,
    step_signals: ui.ConnectionsOf(max_steps) = .{},
    step_buttons: [max_steps]*c.GtkWidget = undefined,
    step_count: usize = 0,
    /// The turn lit in the list.
    lit: ?Trips.Lit = null,

    rows: [trip.max_stops]Row = undefined,
    rows_len: usize = 0,
    rows_owner: ?g.Owner = null,
    editor: ?Editor = null,
    /// True while an effect is writing a widget, so its change handler stays quiet.
    syncing: bool = false,
    signals: ui.Connections = .{},
    row_signals: ui.ConnectionsOf(trip.max_stops * 8) = .{},

    /// Turns listed at most. A downtown trip of 24 visits stays well under this;
    /// a drive across a country can pass it, and the list then says how many it left out.
    const max_steps = 400;

    const mode_tags = [3]trip.Mode.Tag{ .walking, .cycling, .driving };
    const mode_labels = [3][*:0]const u8{ "Walk", "Cycle", "Drive" };

    /// The inspector's editor for one visit. Its two fields are bound to that
    /// visit's present stay in the trip and scoped to `owner`.
    const Editor = struct {
        owner: g.Owner,
        id: VisitId,
        note: s.Field(trip.Note),
        arrival: s.Field(?trip.Arrival),
    };

    const Row = struct {
        view: *DocView,
        id: VisitId,
        place: ?PlaceIndex,
        root: *c.GtkWidget,
        leg: *c.GtkWidget,
        sub: *c.GtkWidget,

        const showText = rowShowText;
        const showLeg = rowShowLeg;
        const showInspected = rowShowInspected;
    };

    fn create(panel: *TripPanel, doc: *trip.Doc) !void {
        const self = try panel.gpa.create(DocView);
        const owner = doc.owner.child() catch |err| {
            panel.gpa.destroy(self);
            return err;
        };
        self.* = .{
            .panel = panel,
            .trips = panel.trips,
            .doc = doc,
            .owner = owner,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .name = ui.widget(c.gtk_entry_new()),
            .modes = undefined,
            .option = ui.widget(c.gtk_check_button_new()),
            .summary = ui.label("", "trip-summary"),
            .source = ui.label("", "trip-source"),
            .trouble = ui.box(c.GTK_ORIENTATION_VERTICAL, 6),
            .trouble_text = ui.label("", null),
            .retry = ui.widget(c.gtk_button_new_with_label("Try Again")),
            .reverse = ui.widget(c.gtk_button_new_with_label("\u{21C5} Reverse")),
            .swap = ui.widget(c.gtk_button_new_with_label("Swap Start and End")),
            .reorder = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 0),
            .spinner = ui.widget(c.gtk_spinner_new()),
            .show_all = ui.widget(c.gtk_button_new_with_label("Show All")),
            .routes = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 0),
            .steps_head = ui.label("DIRECTIONS", "section"),
            .steps = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .list = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
            .scroller = ui.widget(c.gtk_scrolled_window_new()),
            .empty = ui.box(c.GTK_ORIENTATION_VERTICAL, 6),
            .from_saved = ui.widget(c.gtk_button_new_with_label("Start from Saved")),
            .ends = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 10),
            .inspector = ui.box(c.GTK_ORIENTATION_VERTICAL, 4),
            .insp_head = ui.label("", "section"),
            .insp_title = ui.label("", "insp-title"),
            .insp_gone = ui.label("This visit is no longer in the trip. It will show again here if a merge brings it back.", "dim"),
            .insp_form = ui.box(c.GTK_ORIENTATION_VERTICAL, 6),
            .note = ui.widget(c.gtk_entry_new()),
            .arrive = ui.widget(c.gtk_check_button_new_with_label("Arrive by")),
            .time = ui.label("", "arrival-time"),
            .earlier = ui.widget(c.gtk_button_new_with_label("\u{2212}")),
            .later = ui.widget(c.gtk_button_new_with_label("+")),
        };
        self.build();
        ui.append(panel.holder, self.root);
        panel.view = self;
        // From here on the owner's cleanup is what takes this view down.
        owner.onCleanup(self, gone) catch |err| {
            self.gone();
            owner.deinit();
            return err;
        };
        self.watch() catch |err| {
            owner.deinit();
            return err;
        };
    }

    /// Runs when the view's Owner is disposed: by the panel closing, or by the
    /// trip itself being replaced.
    fn gone(self: *DocView) void {
        self.row_signals.disconnectAll();
        self.step_signals.disconnectAll();
        self.signals.disconnectAll();
        c.gtk_box_remove(@ptrCast(self.panel.holder), self.root);
        if (self.panel.view == self) self.panel.view = null;
        self.panel.gpa.destroy(self);
    }

    fn build(self: *DocView) void {
        const root = self.root;
        c.gtk_widget_set_vexpand(root, 1);

        ui.addClass(self.name, "trip-name");
        c.gtk_entry_set_placeholder_text(@ptrCast(self.name), "Name this trip");
        ui.limitBytes(self.name, 40);
        ui.a11yName(self.name, "Trip name");
        self.signals.connect(self.name, "changed", onName, self);
        ui.append(root, self.name);

        // Home and Work, each as a start or an end. Only the ones that are set show.
        ui.addClass(self.ends, "trip-ends");
        for ([_]guides_mod.Spot{ .home, .work }, 0..) |spot, i| {
            const group = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 4);
            const word = ui.label(spot.word(), "trip-end-word");
            ui.append(group, word);
            const pair = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 0);
            ui.addClass(pair, "linked");
            for ([_]Trips.End{ .start, .end }) |end| {
                const button = ui.widget(c.gtk_button_new_with_label(if (end == .start) "From" else "To"));
                ui.addClass(button, "trip-end");
                var said: [48]u8 = undefined;
                const text = std.fmt.bufPrintSentinel(&said, "{s} the trip at {s}", .{ if (end == .start) "Start" else "End", spot.word() }, 0) catch continue;
                c.gtk_widget_set_tooltip_text(button, text.ptr);
                ui.a11yName(button, text.ptr);
                c.g_object_set_data(@ptrCast(button), "zk-end", @ptrFromInt(@as(usize, i) * 2 + @intFromBool(end == .end) + 1));
                self.signals.connect(button, "clicked", onEnd, self);
                ui.append(pair, button);
            }
            ui.append(group, pair);
            c.gtk_widget_set_visible(group, 0);
            self.end_groups[i] = group;
            ui.append(self.ends, group);
        }
        c.gtk_widget_set_visible(self.ends, 0);
        ui.append(root, self.ends);

        const modes = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 0);
        ui.addClass(modes, "linked");
        ui.addClass(modes, "mode-switch");
        c.gtk_box_set_homogeneous(@ptrCast(modes), 1);
        for (&self.modes, mode_labels, 0..) |*button, text, i| {
            button.* = ui.widget(c.gtk_toggle_button_new_with_label(text));
            if (i != 0) c.gtk_toggle_button_set_group(@ptrCast(button.*), @ptrCast(self.modes[0]));
            self.signals.connect(button.*, "toggled", onMode, self);
            ui.append(modes, button.*);
        }
        ui.append(root, modes);
        ui.addClass(self.option, "trip-option");
        self.signals.connect(self.option, "toggled", onOption, self);
        ui.append(root, self.option);
        const summary_line = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        c.gtk_label_set_wrap(@ptrCast(self.summary), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.summary), 18);
        c.gtk_label_set_xalign(@ptrCast(self.summary), 0);
        c.gtk_widget_set_hexpand(self.summary, 1);
        ui.append(summary_line, self.summary);
        ui.addClass(self.spinner, "trip-spinner");
        c.gtk_widget_set_valign(self.spinner, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_tooltip_text(self.spinner, "Working out directions");
        ui.append(summary_line, self.spinner);
        ui.addClass(self.show_all, "show-all");
        c.gtk_widget_set_valign(self.show_all, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_tooltip_text(self.show_all, "Fit the whole trip on the map");
        c.gtk_widget_set_margin_end(self.show_all, 12);
        self.signals.connect(self.show_all, "clicked", onShowAll, self);
        ui.append(summary_line, self.show_all);
        ui.append(root, summary_line);
        c.gtk_label_set_xalign(@ptrCast(self.source), 0);
        c.gtk_label_set_wrap(@ptrCast(self.source), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.source), 18);
        ui.append(root, self.source);
        ui.addClass(self.trouble, "trip-trouble");
        c.gtk_label_set_xalign(@ptrCast(self.trouble_text), 0);
        c.gtk_label_set_wrap(@ptrCast(self.trouble_text), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.trouble_text), 18);
        ui.append(self.trouble, self.trouble_text);
        c.gtk_widget_set_halign(self.retry, c.GTK_ALIGN_START);
        c.gtk_widget_set_tooltip_text(self.retry, "Ask the routing service for these directions again");
        self.signals.connect(self.retry, "clicked", onRetry, self);
        ui.append(self.trouble, self.retry);
        ui.append(root, self.trouble);

        ui.addClass(self.routes, "linked");
        ui.addClass(self.routes, "route-choice");
        c.gtk_box_set_homogeneous(@ptrCast(self.routes), 1);
        for (&self.route_buttons, 0..) |*button, i| {
            button.* = ui.widget(c.gtk_toggle_button_new());
            if (i != 0) c.gtk_toggle_button_set_group(@ptrCast(button.*), @ptrCast(self.route_buttons[0]));
            c.gtk_widget_set_tooltip_text(button.*, if (i == 0) "The route the map suggests first" else "A second way");
            self.signals.connect(button.*, "toggled", onRoute, self);
            ui.append(self.routes, button.*);
        }
        ui.append(root, self.routes);

        ui.addClass(self.list, "trip-list");
        const body = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
        ui.append(body, self.list);
        ui.addClass(self.reverse, "trip-reverse");
        ui.addClass(self.swap, "trip-reverse");
        c.gtk_widget_set_tooltip_text(self.reverse, "Make the trip the other way round: the last visit first");
        c.gtk_widget_set_tooltip_text(self.swap, "The first visit and the last change places. The visits between stay in order.");
        self.signals.connect(self.reverse, "clicked", onReverse, self);
        self.signals.connect(self.swap, "clicked", onSwap, self);
        ui.addClass(self.reorder, "trip-reorder");
        const end_drop = c.gtk_drop_target_new(type_uint, c.GDK_ACTION_MOVE);
        self.signals.connect(end_drop, "drop", onEndDrop, self);
        c.gtk_widget_add_controller(self.reorder, @ptrCast(end_drop));
        ui.append(self.reorder, self.reverse);
        ui.append(self.reorder, self.swap);
        ui.append(body, self.reorder);
        ui.addClass(self.steps_head, "steps-head");
        ui.append(body, self.steps_head);
        ui.addClass(self.steps, "steps");
        ui.append(body, self.steps);
        c.gtk_scrolled_window_set_policy(@ptrCast(self.scroller), c.GTK_POLICY_NEVER, c.GTK_POLICY_AUTOMATIC);
        c.gtk_scrolled_window_set_child(@ptrCast(self.scroller), body);
        c.gtk_widget_set_vexpand(self.scroller, 1);
        ui.append(root, self.scroller);

        ui.addClass(self.empty, "empty");
        const empty_title = ui.label("No visits yet", "empty-title");
        const empty_hint = ui.label("Right-click anywhere on the map and choose Directions From Here or Directions To Here, or open a place and choose Directions. In downtown Portland a place also has Add to Trip.", null);
        c.gtk_label_set_wrap(@ptrCast(empty_hint), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(empty_hint), 28);
        ui.append(self.empty, empty_title);
        ui.append(self.empty, empty_hint);
        c.gtk_widget_set_halign(self.from_saved, c.GTK_ALIGN_START);
        c.gtk_widget_set_margin_top(self.from_saved, 6);
        c.gtk_widget_set_tooltip_text(self.from_saved, "Add every place you saved as a visit");
        self.signals.connect(self.from_saved, "clicked", onFromSaved, self);
        ui.append(self.empty, self.from_saved);
        c.gtk_widget_set_vexpand(self.empty, 1);
        ui.append(root, self.empty);

        ui.addClass(self.inspector, "inspector");
        ui.append(self.inspector, self.insp_head);
        c.gtk_label_set_ellipsize(@ptrCast(self.insp_title), c.PANGO_ELLIPSIZE_END);
        narrow(self.insp_title);
        ui.append(self.inspector, self.insp_title);
        c.gtk_label_set_wrap(@ptrCast(self.insp_gone), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.insp_gone), 34);
        ui.append(self.inspector, self.insp_gone);
        c.gtk_entry_set_placeholder_text(@ptrCast(self.note), "Add a note for this visit");
        ui.limitBytes(self.note, 72);
        ui.a11yName(self.note, "Note for this visit");
        self.signals.connect(self.note, "changed", onNote, self);
        ui.append(self.insp_form, self.note);
        const when = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        self.signals.connect(self.arrive, "toggled", onArrive, self);
        ui.append(when, self.arrive);
        c.gtk_widget_set_hexpand(self.time, 1);
        ui.append(when, self.time);
        c.gtk_widget_set_tooltip_text(self.earlier, "15 minutes earlier");
        c.gtk_widget_set_tooltip_text(self.later, "15 minutes later");
        ui.a11yName(self.earlier, "Arrive 15 minutes earlier");
        ui.a11yName(self.later, "Arrive 15 minutes later");
        self.signals.connect(self.earlier, "clicked", onEarlier, self);
        self.signals.connect(self.later, "clicked", onLater, self);
        ui.addClass(self.earlier, "step");
        ui.addClass(self.later, "step");
        ui.append(when, self.earlier);
        ui.append(when, self.later);
        ui.append(self.insp_form, when);
        ui.append(self.inspector, self.insp_form);
        ui.append(root, self.inspector);
    }

    fn watch(self: *DocView) !void {
        const owner = self.owner;
        _ = try g.RenderEffect.new(owner, self, showName);
        _ = try g.RenderEffect.new(owner, self, showMode);
        _ = try g.RenderEffect.new(owner, self, showOption);
        // Provided before the effects below, so the ones that read directions register here.
        self.busy = try g.Suspense.provide(owner);
        _ = try g.RenderEffect.new(owner, self, showSummary);
        _ = try g.RenderEffect.new(owner, self, showBusy);
        _ = try g.RenderEffect.new(owner, self, showRoutes);
        _ = try g.RenderEffect.new(owner, self, showSteps);
        _ = try g.RenderEffect.new(owner, self, showLit);
        _ = try g.RenderEffect.new(owner, self, showRows);
        _ = try g.RenderEffect.new(owner, self, showFromSaved);
        _ = try g.RenderEffect.new(owner, self, showEnds);
        _ = try g.RenderEffect.new(owner, self, showInspector);
    }

    fn of(data: ?*anyopaque) *DocView {
        return @ptrCast(@alignCast(data.?));
    }

    fn stops(self: *DocView) @TypeOf(self.doc.stops()) {
        return self.doc.stops();
    }

    // ---- effects ----

    fn showName(self: *DocView) anyerror!void {
        const name = try self.doc.store.field(.name).get();
        self.setEntry(self.name, name.slice());
    }

    /// Writes an entry from an effect, leaving it alone when it already agrees so
    /// the cursor does not jump while typing.
    fn setEntry(self: *DocView, entry: *c.GtkWidget, text: []const u8) void {
        const shown = std.mem.span(c.gtk_editable_get_text(@ptrCast(entry)));
        if (std.mem.eql(u8, shown, text)) return;
        var buf: [128]u8 = undefined;
        const z = std.mem.printSentinel(&buf, "{s}", .{text}, 0) catch return;
        self.syncing = true;
        defer self.syncing = false;
        c.gtk_editable_set_text(@ptrCast(entry), z.ptr);
    }

    fn showMode(self: *DocView) anyerror!void {
        const mode = self.doc.store.field(.mode);
        const on = [3]bool{ try mode.is(.walking), try mode.is(.cycling), try mode.is(.driving) };
        self.syncing = true;
        defer self.syncing = false;
        for (self.modes, on) |button, active| {
            if (active) c.gtk_toggle_button_set_active(@ptrCast(button), 1);
        }
    }

    /// The one option the chosen mode has. Each mode keeps its own.
    fn showOption(self: *DocView) anyerror!void {
        const mode = self.doc.store.field(.mode);
        var label: [*:0]const u8 = undefined;
        var on: bool = undefined;
        if (try mode.is(.walking)) {
            label = "Prefer quieter streets";
            on = try mode.variantField(.walking, .quiet_streets).get();
        } else if (try mode.is(.cycling)) {
            label = "Prefer greenways and bike lanes";
            on = try mode.variantField(.cycling, .prefer_greenways).get();
        } else {
            label = "Avoid highways and main roads";
            on = try mode.variantField(.driving, .avoid_highways).get();
        }
        // The routing service has its one way for each means of travel; these choices are this computer's.
        c.gtk_widget_set_visible(self.option, @intFromBool(!(try self.trips.sequence.get()).far));
        self.syncing = true;
        defer self.syncing = false;
        c.gtk_check_button_set_label(@ptrCast(self.option), label);
        c.gtk_check_button_set_active(@ptrCast(self.option), @intFromBool(on));
    }

    fn showSummary(self: *DocView) anyerror!void {
        const n = (try self.trips.sequence.get()).len;
        const legs = try self.trips.legs.get();
        const total = legs.total();
        const units = try self.panel.app.prefs.units.get();
        var dist: [32]u8 = undefined;
        var time: [32]u8 = undefined;
        const how: []const u8 = switch (legs.mode) {
            .walking => "on foot",
            .cycling => "by bike",
            .driving => "by car",
        };
        const routed = n >= 2 and legs.failure == .none and !legs.none and !legs.stale;
        var said: [200]u8 = undefined;
        ui.setText(self.source, std.mem.print(&said, "{s}{s}", .{ switch (legs.source) {
            .this_computer => "Worked out on this computer \u{00B7} no connection used",
            .service => "From the routing service \u{00B7} times are without traffic",
        }, if (legs.choice_gone) "\nThe route you chose before is not offered now. This is the one suggested." else "" }) catch "");
        c.gtk_widget_set_visible(self.source, @intFromBool(routed));
        const failed = n >= 2 and legs.failure != .none;
        c.gtk_widget_set_visible(self.trouble, @intFromBool(failed));
        if (failed) {
            var words: [400]u8 = undefined;
            ui.setText(self.trouble_text, troubleText(&words, legs.failure, how));
            c.gtk_widget_set_visible(self.retry, @intFromBool(switch (legs.failure) {
                .busy, .slow, .unavailable => true,
                else => false,
            }));
        }
        if (n == 0) {
            ui.setText(self.summary, "");
        } else if (n == 1) {
            // Only one end is known, and the other is asked for, not made up.
            ui.setText(self.summary, "1 visit \u{00B7} now choose the other end: open a place and choose Directions To or From, or right-click the map.");
        } else if (failed) {
            ui.setTextFmt(self.summary, "{d} visits \u{00B7} no directions", .{n});
        } else if (legs.none) {
            if (legs.stale) ui.setTextFmt(self.summary, "{d} visits \u{00B7} finding directions\u{2026}", .{n}) else ui.setTextFmt(self.summary, "{d} visits \u{00B7} directions could not be worked out", .{n});
        } else if (legs.stale) {
            // The line on the map is the old one. Its numbers are not shown as if they were current.
            ui.setTextFmt(self.summary, "{d} visits \u{00B7} Previous route \u{00B7} recalculating", .{n});
        } else if (total.missing == 0) {
            ui.setTextFmt(self.summary, "{d} visits \u{00B7} {s} \u{00B7} {s} {s}", .{ n, distanceIn(&dist, total.metres, units), duration(&time, total.seconds), how });
        } else if (total.routed == 0) {
            ui.setTextFmt(self.summary, "{d} visits \u{00B7} no directions found {s}", .{ n, how });
        } else {
            ui.setTextFmt(self.summary, "{d} visits \u{00B7} {s} \u{00B7} {s} {s}, not counting {d} {s} without directions", .{
                n, distanceIn(&dist, total.metres, units), duration(&time, total.seconds), how, total.missing, if (total.missing == 1) "leg" else "legs",
            });
        }
        c.gtk_widget_set_visible(self.reverse, @intFromBool(n >= 2));
        // With two visits Reverse is the swap.
        c.gtk_widget_set_visible(self.swap, @intFromBool(n >= 3));
        c.gtk_widget_set_visible(self.summary, @intFromBool(n != 0));
        c.gtk_widget_set_visible(self.show_all, @intFromBool(n != 0));
        c.gtk_widget_set_visible(self.scroller, @intFromBool(n != 0));
        c.gtk_widget_set_visible(self.empty, @intFromBool(n == 0));
    }

    /// The spinner. Reading the plan here is what registers this view with it;
    /// `busy` then counts the loads this view is waiting for.
    fn showBusy(self: *DocView) anyerror!void {
        {
            var plan = try self.trips.plan.read();
            plan.deinit();
        }
        const pending = try self.busy.pending() or try self.trips.service.pending();
        c.gtk_widget_set_visible(self.spinner, @intFromBool(pending));
        c.gtk_spinner_set_spinning(@ptrCast(self.spinner), @intFromBool(pending));
    }

    /// "Route A · 6 min" and "Route B · 8 min", each with its length and how
    /// the second compares, when there is a second way.
    fn showRoutes(self: *DocView) anyerror!void {
        const legs = try self.trips.legs.get();
        const units = try self.panel.app.prefs.units.get();
        // The bar keeps its place so the rows below never jump: greyed while new
        // directions are worked out, and with its second half off when there is one way only.
        const shown = !legs.none and legs.seq.len >= 2;
        c.gtk_widget_set_visible(self.routes, @intFromBool(shown));
        c.gtk_widget_set_sensitive(self.routes, @intFromBool(!legs.stale));
        // The route before, while the new one is on its way: its time is not this mode's, and is not shown as if it were.
        if (legs.stale) ui.addClass(self.routes, "stale") else c.gtk_widget_remove_css_class(self.routes, "stale");
        if (!shown or legs.stale) return;
        var ways: [2]trip.Legs.Total = undefined;
        switch (legs.source) {
            .this_computer => {
                var guard = try self.trips.plan.read();
                defer guard.deinit();
                const plan = planOf(guard.value) orelse return;
                for (&ways, 0..) |*way, i| way.* = trip.Legs.totalOf(&plan.choice(i == 1).legs, plan.seq.len);
            },
            .service => {
                var guard = try (try self.trips.service.value()).read();
                defer guard.deinit();
                const plan = servicePlanOf(guard.value) orelse return;
                for (&ways, 0..) |*way, i| way.* = .{ .metres = plan.choice(i == 1).metres, .seconds = plan.choice(i == 1).seconds };
            },
        }
        self.syncing = true;
        defer self.syncing = false;
        c.gtk_widget_set_sensitive(self.route_buttons[1], @intFromBool(legs.has_alternate));
        if (!legs.has_alternate) c.gtk_button_set_label(@ptrCast(self.route_buttons[1]), "No other route");
        for (self.route_buttons, ways, 0..) |button, way, i| {
            if (i == 1 and !legs.has_alternate) break;
            // Which is solid and which dashed goes by which is taken, not by which is A.
            c.gtk_widget_set_tooltip_text(button, if ((i == 1) == legs.alternate) "The route taken: the solid line on the map" else "The other way: the dashed line on the map. Click to take it.");
            var time: [32]u8 = undefined;
            var dist: [32]u8 = undefined;
            var than: [96]u8 = undefined;
            var text: [160]u8 = undefined;
            const label = try std.mem.printSentinel(&text, "Route {c} \u{00B7} {s}\n{s}{s}", .{
                @as(u8, if (i == 0) 'A' else 'B'),
                duration(&time, way.seconds),
                distanceIn(&dist, way.metres, units),
                if (i == 0) "" else compared(&than, way, ways[0], units),
            }, 0);
            c.gtk_button_set_label(@ptrCast(button), label.ptr);
            if (c.gtk_button_get_child(@ptrCast(button))) |child| {
                c.gtk_label_set_justify(@ptrCast(child), c.GTK_JUSTIFY_CENTER);
                // A long comparison is cut short; it never widens the panel and pushes the map aside.
                // The comparison is the small print, so that "same time · 130 m shorter" fits its half of the bar.
                if (i == 1) {
                    var marked: [224]u8 = undefined;
                    const than_text = compared(&than, way, ways[0], units);
                    const markup = try std.mem.printSentinel(&marked, "Route B \u{00B7} {s}\n{s}\n<span size=\"smaller\">{s}</span>", .{
                        duration(&time, way.seconds), distanceIn(&dist, way.metres, units), std.mem.trimStart(u8, than_text, "\n"),
                    }, 0);
                    c.gtk_label_set_markup(@ptrCast(child), markup.ptr);
                }
                c.gtk_label_set_ellipsize(@ptrCast(child), c.PANGO_ELLIPSIZE_END);
                c.gtk_label_set_max_width_chars(@ptrCast(child), 1);
            }
            if ((i == 1) == legs.alternate) c.gtk_toggle_button_set_active(@ptrCast(button), 1);
        }
    }

    fn planOf(value: anytype) ?*const route.Plan {
        if (value.*) |*outcome| switch (outcome.*) {
            .ok => |*plan| return plan,
            .err => {},
        };
        return null;
    }

    fn servicePlanOf(value: anytype) ?*const far.Plan {
        if (value.*) |*outcome| switch (outcome.*) {
            .ok => |*plan| return plan,
            .err => {},
        };
        return null;
    }

    /// The turn list for the route on show. Each turn is a button that brings
    /// that corner into view. While the directions are being worked out again the
    /// previous list stays in place, greyed and not clickable, under the summary's
    /// "Previous route · recalculating".
    fn showSteps(self: *DocView) anyerror!void {
        const legs = try self.trips.legs.get();
        const units = try self.panel.app.prefs.units.get();
        // Which turn is lit is `showLit`'s: lighting one never rebuilds the list, so the keyboard keeps its place in it.
        self.lit = try self.trips.turn.getUntracked();
        const greyed = legs.stale and !legs.none and legs.seq.len >= 2;
        c.gtk_widget_set_sensitive(self.steps, @intFromBool(!greyed));
        c.gtk_widget_set_sensitive(self.steps_head, @intFromBool(!greyed));
        if (greyed) return;
        self.step_signals.disconnectAll();
        while (c.gtk_widget_get_first_child(self.steps)) |child| c.gtk_box_remove(@ptrCast(self.steps), child);
        self.step_count = 0;
        var count: usize = 0;
        defer {
            c.gtk_widget_set_visible(self.steps_head, @intFromBool(count != 0));
            c.gtk_widget_set_visible(self.steps, @intFromBool(count != 0));
        }
        if (legs.none or legs.stale or legs.seq.len < 2) return;
        var left_out: usize = 0;
        switch (legs.source) {
            .this_computer => {
                var guard = try self.trips.plan.read();
                defer guard.deinit();
                const plan = planOf(guard.value) orelse return;
                const steps = plan.choice(legs.alternate).steps;
                left_out = steps.len -| max_steps;
                for (steps[0..@min(steps.len, max_steps)]) |*step| {
                    self.addStep(count, .of(step.maneuver), step.text(), null, units, .{ .local = step.at });
                    count += 1;
                }
            },
            .service => {
                var guard = try (try self.trips.service.value()).read();
                defer guard.deinit();
                const plan = servicePlanOf(guard.value) orelse return;
                const steps = plan.choice(legs.alternate).steps;
                left_out = steps.len -| max_steps;
                for (steps[0..@min(steps.len, max_steps)]) |*step| {
                    self.addStep(count, step.icon, step.text(), if (step.icon == .arrive or step.metres < 5) null else step.metres, units, .{ .spot = step.at });
                    count += 1;
                }
            },
        }
        if (left_out != 0) {
            const more = ui.label("", "dim");
            ui.setTextFmt(more, "And {d} more turns. The whole line is on the map.", .{left_out});
            c.gtk_label_set_wrap(@ptrCast(more), 1);
            c.gtk_label_set_max_width_chars(@ptrCast(more), 18);
            c.gtk_label_set_xalign(@ptrCast(more), 0);
            c.gtk_widget_set_margin_start(more, 8);
            ui.append(self.steps, more);
        }
    }

    /// Lights the turn chosen, on the rows as they stand.
    fn showLit(self: *DocView) anyerror!void {
        self.lit = try self.trips.turn.get();
        for (self.step_buttons[0..self.step_count], 0..) |button, i| {
            if (self.lit != null and self.lit.?.row == i) ui.addClass(button, "lit") else c.gtk_widget_remove_css_class(button, "lit");
        }
    }

    /// One turn: its picture, what to do in plain words, and how far it then goes.
    fn addStep(self: *DocView, i: usize, icon: far.Icon, words: []const u8, metres: ?f32, units: prefs.Units, at: Trips.Turn) void {
        const button = ui.widget(c.gtk_button_new());
        ui.addClass(button, "step-row");
        if (self.lit) |lit| if (lit.row == i) ui.addClass(button, "lit");
        if (icon == .arrive) ui.addClass(button, "arrive");
        const line = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
        const glyph = ui.label(switch (icon) {
            .head, .straight, .merge => "\u{2191}",
            .slight_left => "\u{2196}",
            .slight_right, .ramp => "\u{2197}",
            .left => "\u{2190}",
            .right => "\u{2192}",
            .sharp_left => "\u{2199}",
            .sharp_right => "\u{2198}",
            .u_turn => "\u{21B6}",
            .roundabout => "\u{21BB}",
            .ferry => "\u{26F4}",
            .arrive => "\u{25C9}",
        }, "step-glyph");
        c.gtk_widget_set_valign(glyph, c.GTK_ALIGN_START);
        ui.append(line, glyph);
        const text = ui.label("", "step-text");
        ui.setText(text, words);
        c.gtk_label_set_wrap(@ptrCast(text), 1);
        c.gtk_label_set_wrap_mode(@ptrCast(text), c.PANGO_WRAP_WORD_CHAR);
        c.gtk_label_set_max_width_chars(@ptrCast(text), 8);
        c.gtk_label_set_xalign(@ptrCast(text), 0);
        c.gtk_widget_set_halign(text, c.GTK_ALIGN_FILL);
        c.gtk_widget_set_hexpand(text, 1);
        ui.append(line, text);
        if (metres) |far_on| {
            var buf: [32]u8 = undefined;
            const length = ui.label("", "step-length");
            ui.setText(length, distanceIn(&buf, far_on, units));
            c.gtk_widget_set_valign(length, c.GTK_ALIGN_START);
            ui.append(line, length);
        }
        c.gtk_button_set_child(@ptrCast(button), line);
        c.gtk_widget_set_tooltip_text(button, "Show this turn on the map");
        c.g_object_set_data(@ptrCast(button), "zk-step", @ptrFromInt(i + 1));
        self.step_at[i] = at;
        self.step_buttons[i] = button;
        self.step_count = i + 1;
        self.step_signals.connect(button, "clicked", onStep, self);
        ui.append(self.steps, button);
    }

    fn onShowAll(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).panel.app.showTrip());
    }

    fn onStep(button: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const index = @intFromPtr(c.g_object_get_data(@ptrCast(button), "zk-step")) - 1;
        // The turn is lit in the list and ringed on the map; the map comes to it.
        ui.report(self.trips.showTurn(.{ .row = @intCast(index), .at = self.step_at[index] }));
        ui.report(self.panel.app.lookAt(switch (self.step_at[index]) {
            .local => |at| at,
            .spot => |at| .{ .x = @floatCast(at.x), .y = @floatCast(at.y) },
        }));
    }

    fn onSwap(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).trips.swapEnds());
    }

    fn onReverse(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).trips.reverse());
    }

    fn onRetry(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).trips.retry());
    }

    fn onRoute(button: ?*c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.syncing or c.gtk_toggle_button_get_active(button) == 0) return;
        ui.report(self.trips.chooseAlternate(ui.widget(button) == self.route_buttons[1]));
    }

    fn showFromSaved(self: *DocView) anyerror!void {
        const saved = (try self.panel.app.saved.get()).count();
        c.gtk_widget_set_visible(self.from_saved, @intFromBool(saved != 0));
        var buf: [48]u8 = undefined;
        const text = try std.mem.printSentinel(&buf, "Start from Saved ({d})", .{@min(saved, trip.max_stops)}, 0);
        c.gtk_button_set_label(@ptrCast(self.from_saved), text.ptr);
    }

    /// Rebuilds the rows when visits are added, removed or reordered. Editing a
    /// note or a time does not come through here: each row follows its own visit.
    fn showRows(self: *DocView) anyerror!void {
        const seq = try self.trips.sequence.get();
        if (self.rows_owner) |old| old.deinit();
        self.rows_owner = null;
        self.row_signals.disconnectAll();
        for (self.rows[0..self.rows_len]) |row| c.gtk_box_remove(@ptrCast(self.list), row.root);
        self.rows_len = 0;
        const rows_owner = try self.owner.child();
        self.rows_owner = rows_owner;
        const map = self.trips.map;
        const names = try self.trips.names.get();
        for (seq.id[0..seq.len], seq.place[0..seq.len], 0..) |id, place, i| {
            const row = &self.rows[i];
            row.* = .{
                .view = self,
                .id = id,
                .place = place,
                .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0),
                .leg = ui.label("", "leg"),
                .sub = ui.label("", "dim"),
            };
            self.rows_len = i + 1;
            ui.addClass(row.root, "visit");
            ui.append(row.root, row.leg);
            const line = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
            ui.addClass(line, "visit-line");
            var num: [8]u8 = undefined;
            const number = ui.label((std.mem.printSentinel(&num, "{d}", .{i + 1}, 0) catch unreachable).ptr, "visit-number");
            if (seq.len >= 2 and i == 0) ui.addClass(number, "start");
            if (seq.len >= 2 and i + 1 == seq.len) ui.addClass(number, "end");
            c.gtk_widget_set_valign(number, c.GTK_ALIGN_START);
            c.gtk_label_set_xalign(@ptrCast(number), 0.5);
            ui.append(line, number);
            const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 1);
            c.gtk_widget_set_hexpand(text, 1);
            const title = ui.label("", "row-name");
            if (place) |index| ui.setText(title, map.places[index].name) else if (names[i].len != 0) ui.setText(title, names[i].slice()) else ui.setText(title, "A place not on this map");
            // A long name is cut with an ellipsis; it must never widen the panel.
            for ([_]*c.GtkWidget{ title, row.sub, row.leg }) |label| {
                c.gtk_label_set_ellipsize(@ptrCast(label), c.PANGO_ELLIPSIZE_END);
                narrow(label);
            }
            ui.append(text, title);
            ui.append(text, row.sub);
            ui.append(line, text);
            const tools = [_]struct { [*:0]const u8, [*:0]const u8, *const fn (?*c.GtkButton, ?*anyopaque) callconv(.c) void, bool }{
                .{ "\u{2191}", "Visit earlier", onRowUp, i != 0 },
                .{ "\u{2193}", "Visit later", onRowDown, i + 1 != seq.len },
                .{ "\u{2715}", "Remove this visit", onRowRemove, true },
            };
            for (tools) |tool| {
                const button = ui.widget(c.gtk_button_new_with_label(tool[0]));
                ui.addClass(button, "visit-tool");
                c.gtk_widget_set_valign(button, c.GTK_ALIGN_CENTER);
                c.gtk_widget_set_tooltip_text(button, tool[1]);
                ui.a11yName(button, tool[1]);
                c.gtk_widget_set_sensitive(button, @intFromBool(tool[3]));
                self.row_signals.connect(button, "clicked", tool[2], row);
                ui.append(line, button);
            }
            ui.append(row.root, line);
            const click = c.gtk_gesture_click_new();
            self.row_signals.connect(click, "released", onRowClick, row);
            c.gtk_widget_add_controller(line, @ptrCast(click));
            // A row is dragged onto another to take its place. Nothing moves, and
            // no directions are asked for, until it is let go there.
            const drag = c.gtk_drag_source_new();
            c.gtk_drag_source_set_actions(drag, c.GDK_ACTION_MOVE);
            self.row_signals.connect(drag, "prepare", onRowDrag, row);
            self.row_signals.connect(drag, "drag-begin", onRowDragBegin, row);
            c.gtk_widget_add_controller(line, @ptrCast(drag));
            const drop = c.gtk_drop_target_new(type_uint, c.GDK_ACTION_MOVE);
            self.row_signals.connect(drop, "drop", onRowDrop, row);
            c.gtk_widget_add_controller(row.root, @ptrCast(drop));
            c.gtk_widget_set_tooltip_text(number, "Drag to change the order");
            ui.append(self.list, row.root);
            _ = try g.RenderEffect.new(rows_owner, row, Row.showText);
            _ = try g.RenderEffect.new(rows_owner, row, Row.showLeg);
            _ = try g.RenderEffect.new(rows_owner, row, Row.showInspected);
        }
    }

    /// Lets an ellipsized label ask for little and then fill the width it is given.
    fn narrow(label: *c.GtkWidget) void {
        c.gtk_label_set_max_width_chars(@ptrCast(label), 8);
        c.gtk_label_set_xalign(@ptrCast(label), 0);
        c.gtk_widget_set_halign(label, c.GTK_ALIGN_FILL);
    }

    /// The inspector follows one visit id for as long as it is set: through
    /// reorders, through the visit leaving the trip, and through it coming back.
    fn showInspector(self: *DocView) anyerror!void {
        const wanted = try self.trips.inspected.get();
        c.gtk_widget_set_visible(self.inspector, @intFromBool(wanted != null));
        const id = wanted orelse return self.dropEditor();
        const list = self.stops();
        try list.trackMembership();
        const present = try list.atKey(id).tryGet();
        c.gtk_widget_set_visible(self.insp_gone, @intFromBool(present == null));
        c.gtk_widget_set_visible(self.insp_form, @intFromBool(present != null));
        const stop = present orelse {
            self.dropEditor();
            ui.setText(self.insp_head, "VISIT REMOVED");
            // The same place can still be in the list as a different visit; say so.
            const seq = try self.trips.sequence.get();
            const again = if (self.insp_place) |place| std.mem.indexOfScalar(?mapdata.PlaceIndex, seq.place[0..seq.len], place) != null else false;
            if (again) {
                ui.setTextFmt(self.insp_gone, "This visit was removed. The trip still has another visit to {s}; choose it in the list to edit that one.", .{self.trips.map.places[self.insp_place.?].name});
            } else ui.setText(self.insp_gone, "This visit is no longer in the trip. It will show again here if a merge brings it back.");
            c.gtk_widget_set_visible(self.insp_title, 0);
            return;
        };
        c.gtk_widget_set_visible(self.insp_title, 1);
        var at: usize = 0;
        var count: usize = 0;
        {
            var guard = try list.readUntracked();
            defer guard.deinit();
            count = guard.value.len;
            for (guard.value.slice(), 0..) |other, i| if (other.id == id) {
                at = i;
            };
        }
        ui.setTextFmt(self.insp_head, "VISIT {d} OF {d}", .{ at + 1, count });
        self.insp_place = self.trips.map.find(stop.place);
        if (self.insp_place) |index| ui.setText(self.insp_title, self.trips.map.places[index].name) else if (stop.spot) ui.setText(self.insp_title, stop.label.slice()) else ui.setText(self.insp_title, "A place not on this map");
        // Same id is not enough: a visit removed and restored before this effect
        // ran is a new stay in the trip, and the old editor's binding has expired.
        if (self.editor) |editor| if (editor.id == id) {
            const live = editor.note.isPresentUntracked() catch |err| switch (err) {
                error.Disposed => false,
                else => return err,
            };
            if (live) return;
        };
        self.dropEditor();
        try self.bindEditor(id);
    }

    fn bindEditor(self: *DocView, id: VisitId) !void {
        const editor_owner = try self.owner.child();
        errdefer editor_owner.deinit();
        const row = try self.stops().atKey(id).attached();
        // Both fields are made before `editor` is touched: a failure part-way must not
        // leave a half-built editor behind for the handlers to use.
        const note = try row.field(.note).erase(editor_owner);
        const arrival = try row.field(.arrival).erase(editor_owner);
        errdefer self.editor = null;
        self.editor = .{ .owner = editor_owner, .id = id, .note = note, .arrival = arrival };
        _ = try g.RenderEffect.new(editor_owner, self, showNote);
        _ = try g.RenderEffect.new(editor_owner, self, showArrival);
    }

    fn dropEditor(self: *DocView) void {
        if (self.editor) |editor| editor.owner.deinit();
        self.editor = null;
    }

    fn showNote(self: *DocView) anyerror!void {
        const editor = self.editor orelse return;
        const note = try editor.note.tryGet() orelse return;
        self.setEntry(self.note, note.slice());
    }

    fn showArrival(self: *DocView) anyerror!void {
        const editor = self.editor orelse return;
        const arrival = try editor.arrival.tryGet() orelse return;
        self.syncing = true;
        defer self.syncing = false;
        c.gtk_check_button_set_active(@ptrCast(self.arrive), @intFromBool(arrival != null));
        c.gtk_widget_set_sensitive(self.earlier, @intFromBool(arrival != null));
        c.gtk_widget_set_sensitive(self.later, @intFromBool(arrival != null));
        var buf: [16]u8 = undefined;
        ui.setText(self.time, if (arrival) |when| when.write(&buf) else "any time");
    }

    // ---- handlers: write inputs, nothing else ----

    /// A visit that left the trip, or a trip that was replaced, can still have a
    /// click on its way. Those writes find nothing and are dropped.
    fn settle(result: anyerror!void) void {
        result catch |err| switch (err) {
            error.Absent, error.Disposed => {},
            else => ui.report(err),
        };
    }

    fn onName(entry: ?*c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.syncing) return;
        ui.report(self.trips.setName(std.mem.span(c.gtk_editable_get_text(entry))));
    }

    fn onMode(button: ?*c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.syncing or c.gtk_toggle_button_get_active(button) == 0) return;
        for (self.modes, mode_tags) |candidate, tag| {
            if (candidate == ui.widget(button)) ui.report(self.trips.setMode(tag));
        }
    }

    fn onOption(button: ?*c.GtkCheckButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.syncing) return;
        const on = c.gtk_check_button_get_active(button) != 0;
        const mode = self.doc.store.field(.mode);
        settle(switch (mode.getUntracked() catch return) {
            .walking => mode.variantField(.walking, .quiet_streets).set(on),
            .cycling => mode.variantField(.cycling, .prefer_greenways).set(on),
            .driving => mode.variantField(.driving, .avoid_highways).set(on),
        });
    }

    /// Home and Work are offered as ends only while they are set.
    fn showEnds(self: *DocView) anyerror!void {
        const all = &self.panel.app.guides;
        var any = false;
        for ([_]guides_mod.Spot{ .home, .work }, self.end_groups) |spot, group| {
            const set = try all.at(spot) != null;
            c.gtk_widget_set_visible(group, @intFromBool(set));
            any = any or set;
        }
        c.gtk_widget_set_visible(self.ends, @intFromBool(any));
    }

    /// One click: Home or Work becomes the start or the end. The other end is
    /// never guessed: the summary asks for it.
    fn onEnd(button: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const code = @intFromPtr(c.g_object_get_data(@ptrCast(button), "zk-end")) - 1;
        const spot: guides_mod.Spot = if (code / 2 == 0) .home else .work;
        const end: Trips.End = if (code % 2 == 0) .start else .end;
        const app = self.panel.app;
        const ref = (app.guides.at(spot) catch return) orelse return;
        const there = (app.guides.shown(ref) catch return) orelse return;
        ui.report(app.directions(end, there.lat, there.lon, spot.word()));
    }

    fn onFromSaved(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const saved = self.panel.app.saved.getUntracked() catch return;
        var places = saved.iterator(.{});
        while (places.next()) |index| {
            _ = self.trips.addStop(@intCast(index)) catch |err| switch (err) {
                error.TripFull => break,
                else => return ui.report(err),
            };
        }
    }

    fn onNote(entry: ?*c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.syncing) return;
        const editor = self.editor orelse return;
        settle(editor.note.set(trip.text(trip.Note, std.mem.span(c.gtk_editable_get_text(entry)))));
    }

    fn onArrive(button: ?*c.GtkCheckButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        if (self.syncing) return;
        const editor = self.editor orelse return;
        if (c.gtk_check_button_get_active(button) == 0) return settle(editor.arrival.set(null));
        // Start from the next quarter hour in Portland, or noon when the time is unknown.
        const now = self.panel.app.now.getUntracked() catch null;
        const minute: u16 = if (now) |moment| (moment.minute / trip.Arrival.step + 1) * trip.Arrival.step % (24 * 60) else 12 * 60;
        settle(editor.arrival.set(.{ .minute = minute }));
    }

    fn shift(self: *DocView, by: i32) void {
        const editor = self.editor orelse return;
        const current = (editor.arrival.getUntracked() catch return) orelse return;
        settle(editor.arrival.set(current.shifted(by)));
    }

    fn onEarlier(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        of(data).shift(-trip.Arrival.step);
    }

    fn onLater(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        of(data).shift(trip.Arrival.step);
    }

    /// GLib's number for "an unsigned int": what a dragged row carries is its visit's id.
    const type_uint: c.GType = 7 << 2;

    fn onRowDrag(_: ?*c.GtkDragSource, _: f64, _: f64, data: ?*anyopaque) callconv(.c) ?*c.GdkContentProvider {
        var value: c.GValue = std.mem.zeroes(c.GValue);
        _ = c.g_value_init(&value, type_uint);
        defer c.g_value_unset(&value);
        c.g_value_set_uint(&value, rowOf(data).id);
        return c.gdk_content_provider_new_for_value(&value);
    }

    /// What follows the pointer is the row itself.
    fn onRowDragBegin(source: ?*c.GtkDragSource, _: ?*c.GdkDrag, data: ?*anyopaque) callconv(.c) void {
        const picture = c.gtk_widget_paintable_new(rowOf(data).root) orelse return;
        defer c.g_object_unref(picture);
        c.gtk_drag_source_set_icon(source, picture, 24, 16);
    }

    /// Let go on this row: the dragged visit goes just before it, in one step.
    fn onRowDrop(_: ?*c.GtkDropTarget, value: ?*const c.GValue, _: f64, _: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
        const row = rowOf(data);
        const id: VisitId = c.g_value_get_uint(value orelse return 0);
        if (id == row.id) return 0;
        const seq = row.view.trips.sequence.getUntracked() catch return 0;
        const from = seq.indexOf(id) orelse return 0;
        const before = seq.indexOf(row.id) orelse return 0;
        // The line shows above this row, and that is where the visit lands: just before it.
        // The rows are rebuilt by this; nothing of this row is touched after.
        ui.report(row.view.trips.moveTo(id, if (from < before) before - 1 else before));
        return 1;
    }

    /// Let go below the last row: the dragged visit becomes the last.
    fn onEndDrop(_: ?*c.GtkDropTarget, value: ?*const c.GValue, _: f64, _: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        const id: VisitId = c.g_value_get_uint(value orelse return 0);
        const seq = self.trips.sequence.getUntracked() catch return 0;
        if (seq.len == 0) return 0;
        ui.report(self.trips.moveTo(id, seq.len - 1));
        return 1;
    }

    fn rowOf(data: ?*anyopaque) *Row {
        return @ptrCast(@alignCast(data.?));
    }

    fn onRowUp(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        ui.report(row.view.trips.moveStop(row.id, -1));
    }

    fn onRowDown(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        ui.report(row.view.trips.moveStop(row.id, 1));
    }

    fn onRowRemove(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        ui.report(row.view.trips.removeStop(row.id));
    }

    fn onRowClick(_: ?*c.GtkGestureClick, _: c_int, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const row = rowOf(data);
        const view = row.view;
        ui.report(view.trips.inspect(row.id));
        if (row.place) |place| ui.report(view.panel.app.showOnMap(place));
    }
};

// ---- row effects ----

fn rowShowText(row: *DocView.Row) anyerror!void {
    const stop = try row.view.stops().atKey(row.id).tryGet() orelse return;
    var buf: [160]u8 = undefined;
    var when: [16]u8 = undefined;
    var len: usize = 0;
    const kind: []const u8 = if (row.place) |index| row.view.trips.map.places[index].kind else "";
    const parts = [_][]const u8{ kind, if (stop.arrival) |arrival| arrival.write(&when) else "", stop.note.slice() };
    for (parts) |part| {
        if (part.len == 0) continue;
        const sep: []const u8 = if (len == 0) "" else " \u{00B7} ";
        len += (std.mem.print(buf[len..], "{s}{s}", .{ sep, part }) catch break).len;
    }
    ui.setText(row.sub, buf[0..len]);
    c.gtk_widget_set_visible(row.sub, @intFromBool(len != 0));
}

/// How you get here from the visit before.
fn rowShowLeg(row: *DocView.Row) anyerror!void {
    const legs = try row.view.trips.legs.get();
    const units = try row.view.panel.app.prefs.units.get();
    const at = (try row.view.trips.sequence.get()).indexOf(row.id) orelse 0;
    c.gtk_widget_set_visible(row.leg, @intFromBool(at != 0));
    if (at == 0) return;
    // While directions are on their way, no number stands in for them.
    if (legs.failure != .none) return ui.setText(row.leg, "\u{2193} no directions");
    if (legs.none or legs.stale) return ui.setText(row.leg, "\u{2193} \u{2026}");
    const leg = legs.leg[at - 1];
    var dist: [32]u8 = undefined;
    var time: [32]u8 = undefined;
    switch (leg.state) {
        .routed => if (leg.metres < 1)
            ui.setText(row.leg, "\u{2193} same place")
        else
            ui.setTextFmt(row.leg, "\u{2193} {s} \u{00B7} {s}", .{ distanceIn(&dist, leg.metres, units), duration(&time, leg.seconds) }),
        .no_route => ui.setText(row.leg, "\u{2193} no directions found for this leg"),
        .unknown_place, .none => ui.setText(row.leg, "\u{2193} no directions: a place is not on this map"),
    }
}

fn rowShowInspected(row: *DocView.Row) anyerror!void {
    const on = try row.view.trips.inspected.get() == row.id;
    if (on) c.gtk_widget_add_css_class(row.root, "inspected") else c.gtk_widget_remove_css_class(row.root, "inspected");
}

/// "450 m", "1.8 km"
pub fn distance(buf: []u8, metres: f32) []const u8 {
    if (metres < 995) return std.mem.print(buf, "{d} m", .{@as(u32, @intFromFloat(@round(metres / 10) * 10))}) catch "";
    return std.mem.print(buf, "{d:.1} km", .{metres / 1000}) catch "";
}

/// The same in the units chosen: "450 m" and "1.8 km", or "0.3 mi" and "1,480 ft".
pub fn distanceIn(buf: []u8, metres: f32, units: prefs.Units) []const u8 {
    return switch (units) {
        .km => if (metres < 99_950) distance(buf, metres) else tools_mod.length(buf, metres, .km),
        .mi => tools_mod.length(buf, metres, .mi),
    };
}

/// How the second way compares with the first, in time and in length, each
/// its own way round: "\n+1 min · 50 m shorter".
pub fn compared(buf: []u8, way: trip.Legs.Total, first: trip.Legs.Total, units: prefs.Units) []const u8 {
    const mine: i64 = @max(1, @as(i64, @intFromFloat(@ceil(way.seconds / 60))));
    const theirs: i64 = @max(1, @as(i64, @intFromFloat(@ceil(first.seconds / 60))));
    var time: [32]u8 = undefined;
    var dist: [32]u8 = undefined;
    var when: [48]u8 = undefined;
    const minutes: []const u8 = if (mine == theirs) "same time" else std.mem.print(&when, "{s}{s}", .{ if (mine > theirs) "+" else "\u{2212}", duration(&time, @floatFromInt(@abs(mine - theirs) * 60)) }) catch "";
    const apart = @abs(way.metres - first.metres);
    // Under ten metres is the same length to anyone travelling it.
    if (apart < 10) return std.mem.print(buf, "\n{s} \u{00B7} same length", .{minutes}) catch "";
    return std.mem.print(buf, "\n{s} \u{00B7} {s} {s}", .{ minutes, distanceIn(&dist, apart, units), if (way.metres > first.metres) "longer" else "shorter" }) catch "";
}

/// Why there are no directions, and what can be done about it.
pub fn troubleText(buf: []u8, failure: far.Failure, how: []const u8) []const u8 {
    return switch (failure) {
        .none => "",
        .offline => "Offline Only is on, so the routing service was not asked. Directions beyond downtown Portland come from it. Your visits are kept; turn Offline Only off in Preferences to get directions.",
        .no_route => std.mem.print(buf, "The routing service found no way {s} between these visits. One may be across water with no road or ferry, or far from any road. Your visits are kept: try another way of travelling, or move a visit.", .{how}) catch "",
        .busy => "The routing service is answering too many people right now. Your visits are kept. Wait a moment, then try again.",
        .slow => "The routing service took too long to answer. Your visits are kept.",
        .unavailable => "The routing service could not be reached, or its answer could not be read. Your visits are kept.",
        .too_long => "This trip is too long for one answer from the routing service. Your visits are kept: try fewer visits, or visits closer together.",
        .unknown_place => "A visit in this trip is a place this map no longer has. Remove it to get directions.",
    };
}

test "the second way says how it compares, and miles are miles" {
    var buf: [48]u8 = undefined;
    // The recorded Paris pair: the second way is slower and shorter, and says both.
    var than: [96]u8 = undefined;
    try std.testing.expectEqualStrings("\n+1 min \u{00B7} 50 m shorter", compared(&than, .{ .metres = 4254.9, .seconds = 698.2 }, .{ .metres = 4306.4, .seconds = 634.2 }, .km));
    try std.testing.expectEqualStrings("\n\u{2212}2 min \u{00B7} 0.6 mi longer", compared(&than, .{ .metres = 5306.4, .seconds = 500 }, .{ .metres = 4306.4, .seconds = 634.2 }, .mi));
    try std.testing.expectEqualStrings("\nsame time \u{00B7} same length", compared(&than, .{ .metres = 4300, .seconds = 630 }, .{ .metres = 4306.4, .seconds = 634.2 }, .km));
    try std.testing.expectEqualStrings("4.3 km", distanceIn(&buf, 4306.4, .km));
    try std.testing.expectEqualStrings("2.7 mi", distanceIn(&buf, 4306.4, .mi));
    try std.testing.expectEqualStrings("465 km", distanceIn(&buf, 465_200, .km));
    var words: [400]u8 = undefined;
    try std.testing.expect(std.mem.indexOf(u8, troubleText(&words, .no_route, "by car"), "no way by car") != null);
}

/// "6 min", "1 h 5 min". Never less than a minute.
pub fn duration(buf: []u8, seconds: f32) []const u8 {
    const minutes: u32 = @max(1, @as(u32, @intFromFloat(@ceil(seconds / 60))));
    if (minutes < 60) return std.mem.print(buf, "{d} min", .{minutes}) catch "";
    return std.mem.print(buf, "{d} h {d} min", .{ minutes / 60, minutes % 60 }) catch "";
}

test "distances and times read plainly" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("450 m", distance(&buf, 447));
    try std.testing.expectEqualStrings("1.8 km", distance(&buf, 1840));
    try std.testing.expectEqualStrings("1 min", duration(&buf, 12));
    try std.testing.expectEqualStrings("7 min", duration(&buf, 361));
    try std.testing.expectEqualStrings("1 h 5 min", duration(&buf, 65 * 60));
}
