//! Connects the typed trip editor to the active trip, routing workers and file services.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const mapdata = @import("../portland/mapdata.zig");
const state = @import("../state.zig");
const trip = @import("trip.zig");
const route = @import("route.zig");
const trip_file = @import("trip_file.zig");
const far = @import("far.zig");
const prefs = @import("../prefs.zig");
const tools_mod = @import("../points/tools.zig");
const trail_mod = @import("trail.zig");
const ui = @import("../ui.zig");
const guides_mod = @import("../guides/guides.zig");
const App = state.App;
const Trips = trip.Trips;
const PlaceIndex = mapdata.PlaceIndex;
const Window = @import("../shell/window.zig").Window;
const Panel = @import("trips/TripPanel.zui");
const VisitRow = @import("trips/VisitRow.zui");
const StepRow = @import("trips/StepRow.zui");

pub const TripPanel = struct {
    gpa: std.mem.Allocator,
    app: *App,
    trips: *Trips,
    window: *Window,
    file: ?[*:0]u8,
    notice_timer: c.guint = 0,
    choosing: ?*c.GCancellable = null,
    /// Export what was shown when the dialog opened, even if the route changes.
    exporting: ?[]u8 = null,

    // A removed visit can come back in a merge. An attached field only writes
    // to the incarnation that was on screen when the edit began.
    editor: ?Editor = null,
    inspected_place: ?PlaceIndex = null,

    // The old route remains visible, greyed, while a replacement is in flight.
    steps: [max_steps]StepRow.Step = undefined,
    turns: [max_steps]Trips.Turn = undefined,
    previous: StepRow.Directions = .{},
    routes: Panel.Choices = .{},

    pub const width = Panel.width;
    const Editor = @TypeOf(@as(*trip.Doc, undefined).stops().atKey(0));
    const max_steps = 400;

    /// `self` must stay at this address until `deinit`.
    pub fn init(self: *TripPanel, gpa: std.mem.Allocator, app: *App, window: *Window) void {
        self.* = .{ .gpa = gpa, .app = app, .trips = &app.trips, .window = window, .file = trip_file.defaultPath() };
    }

    pub fn props(self: *TripPanel, owner: g.Owner) !Panel.Props {
        return .{
            .name = try .new(owner, self, currentName),
            .travel = try .new(owner, self, travel),
            .travel_mode = .fromMemo(try .new(owner, self, travelMode), try .init(owner, self, chooseTravelMode)),
            .ends = try .new(owner, self, ends),
            .saved = try .new(owner, self, savedCount),
            .summary = try .new(owner, self, summary),
            .busy = try .new(owner, self, busy),
            .choices = try .new(owner, self, choices),
            .ids = try .new(owner, self, ids),
            .visits = try .new(owner, self, visitRows),
            .inspected = self.trips.inspected.split()[0],
            .inspection = try .new(owner, self, inspection),
            .directions = try .new(owner, self, directions),
            .lit = try .new(owner, self, lit),
            .notice = try .new(owner, self, currentNotice),
            .trail = try .new(owner, self, trailState),
            .action = try .init(owner, self, act),
            .visit_action = try .init(owner, self, visitAction),
            .show_turn = try .init(owner, self, showTurn),
        };
    }

    pub fn deinit(self: *TripPanel) void {
        if (self.notice_timer != 0) _ = c.g_source_remove(self.notice_timer);
        if (self.choosing) |cancel| {
            c.g_object_set_data(@ptrCast(cancel), "panel", null);
            c.g_cancellable_cancel(cancel);
            c.g_object_unref(cancel);
        }
        self.dropExport();
        if (self.file) |path| c.g_free(path);
    }

    // Every store projection first tracks the open document. No pointer to
    // a document is retained when New or Reopen disposes its owner.
    fn current(self: *TripPanel) !*trip.Doc {
        return try self.trips.current.get() orelse error.NoTrip;
    }

    fn currentName(self: *TripPanel) !Panel.Name {
        return (try self.current()).store.field(.name).get();
    }

    fn travel(self: *TripPanel) !Panel.Travel {
        const mode = try (try self.current()).store.field(.mode).get();
        return .{
            .option = switch (mode) {
                .walking => |o| o.quiet_streets,
                .cycling => |o| o.prefer_greenways,
                .driving => |o| o.avoid_highways,
            },
            .far = (try self.trips.sequence.get()).far,
        };
    }

    fn travelMode(self: *TripPanel) !Panel.Mode {
        return switch (try (try self.current()).store.field(.mode).get()) {
            inline else => |_, tag| @field(Panel.Mode, @tagName(tag)),
        };
    }

    fn chooseTravelMode(self: *TripPanel, mode: Panel.Mode) !void {
        try self.trips.setMode(switch (mode) {
            inline else => |tag| @field(trip.Mode.Tag, @tagName(tag)),
        });
    }

    fn ends(self: *TripPanel) !Panel.Ends {
        return .{ .home = try self.app.guides.at(.home) != null, .work = try self.app.guides.at(.work) != null };
    }

    fn savedCount(self: *TripPanel) !usize {
        return @min((try self.app.browse.saved.get()).count(), trip.max_stops);
    }

    fn ids(self: *TripPanel) !VisitRow.Ids {
        const seq = try self.trips.sequence.get();
        return .{ .buffer = seq.id, .len = seq.len };
    }

    fn visitRows(self: *TripPanel) !VisitRow.Visits {
        const seq = try self.trips.sequence.get();
        const legs = try self.trips.legs.get();
        const units = try self.app.prefs.units.get();
        var result: VisitRow.Visits = @splat(.{});
        var guard = try (try self.current()).stops().read();
        defer guard.deinit();
        for (guard.value.slice(), 0..) |stop, i| {
            const place = if (seq.place[i]) |index| self.trips.map.places[index] else null;
            const row = &result[i];
            row.* = .{
                .id = stop.id,
                .number = i + 1,
                .last = i + 1 == seq.len,
                .place = if (place) |p| p.name else null,
                .kind = if (place) |p| p.kind else "",
                .label = stop.label,
                .note = stop.note,
            };
            if (stop.arrival) |arrival| _ = arrival.write(&row.arrival);
            if (i != 0) copyText(&row.leg, legText(&legs, i - 1, units, &row.leg));
        }
        return result;
    }

    fn legText(legs: *const trip.Legs, i: usize, units: prefs.Units, buf: []u8) []const u8 {
        if (legs.failure != .none) return "↓ no directions";
        if (legs.none or legs.stale) return "↓ …";
        const leg = legs.leg[i];
        var dist: [32]u8 = undefined;
        var time: [32]u8 = undefined;
        return switch (leg.state) {
            .routed => if (leg.metres < 1) "↓ same place" else std.fmt.bufPrint(buf, "↓ {s} · {s}", .{ distanceIn(&dist, leg.metres, units), duration(&time, leg.seconds) }) catch "",
            .no_route => "↓ no directions found for this leg",
            .unknown_place, .none => "↓ no directions: a place is not on this map",
        };
    }

    // Formatters can return a literal or a slice of the zeroed destination.
    fn copyText(buf: []u8, text: []const u8) void {
        if (buf.ptr != text.ptr) @memcpy(buf[0..text.len], text);
    }

    fn inspection(self: *TripPanel) !Panel.Inspection {
        self.editor = null;
        const id = try self.trips.inspected.get() orelse {
            self.inspected_place = null;
            return .{};
        };
        const seq = try self.trips.sequence.get();
        const list = (try self.current()).stops();
        try list.trackMembership();
        const keyed = list.atKey(id);
        const stop = try keyed.tryGet() orelse {
            if (self.inspected_place) |place| {
                if (std.mem.indexOfScalar(?PlaceIndex, seq.place[0..seq.len], place) != null)
                    return .{ .id = id, .again = self.trips.map.places[place].name };
            }
            return .{ .id = id };
        };
        self.editor = try keyed.attached();
        self.inspected_place = self.trips.map.find(stop.place);
        var result: Panel.Inspection = .{
            .id = id,
            .number = (seq.indexOf(id) orelse return .{ .id = id }) + 1,
            .place = if (self.inspected_place) |i| self.trips.map.places[i].name else null,
            .label = stop.label,
            .note = stop.note,
        };
        if (stop.arrival) |arrival| _ = arrival.write(&result.time);
        return result;
    }

    fn busy(self: *TripPanel) !bool {
        return try self.trips.plan.loading() or try self.trips.service.pending();
    }

    fn summary(self: *TripPanel) !Panel.Summary {
        const count = (try self.trips.sequence.get()).len;
        const legs = try self.trips.legs.get();
        const total = legs.total();
        const units = try self.app.prefs.units.get();
        var result: Panel.Summary = .{
            .count = count,
            .how = switch (legs.mode) {
                .walking => "on foot",
                .cycling => "by bike",
                .driving => "by car",
            },
            .status = if (count >= 2 and legs.failure != .none)
                .failed
            else if (legs.none)
                (if (legs.stale) .finding else .unavailable)
            else if (legs.stale)
                .stale
            else
                .ready,
            .service = legs.source == .service,
            .choice_gone = legs.choice_gone,
            .retry = switch (legs.failure) {
                .busy, .slow, .unavailable => true,
                else => false,
            },
            .missing = total.missing,
            .routed = total.routed,
        };
        if (result.status == .failed) copyText(&result.trouble, troubleText(&result.trouble, legs.failure, result.how));
        _ = distanceIn(&result.distance, total.metres, units);
        _ = duration(&result.duration, total.seconds);
        return result;
    }

    fn choices(self: *TripPanel) !Panel.Choices {
        const legs = try self.trips.legs.get();
        if (legs.none or legs.seq.len < 2) {
            self.routes = .{};
            return self.routes;
        }
        if (legs.stale) {
            self.routes.stale = true;
            return self.routes;
        }
        const units = try self.app.prefs.units.get();
        var ways: [2]trip.Legs.Total = undefined;
        switch (legs.source) {
            .this_computer => {
                var guard = try self.trips.plan.read();
                defer guard.deinit();
                const plan = planOf(guard.value) orelse return .{};
                for (&ways, 0..) |*way, i| way.* = trip.Legs.totalOf(&plan.choice(i == 1).legs, plan.seq.len);
            },
            .service => {
                var guard = try (try self.trips.service.value()).read();
                defer guard.deinit();
                const plan = servicePlanOf(guard.value) orelse return .{};
                for (&ways, 0..) |*way, i| way.* = .{ .metres = plan.choice(i == 1).metres, .seconds = plan.choice(i == 1).seconds };
            },
        }
        self.routes = .{ .shown = true, .alternate = legs.alternate, .has_alternate = legs.has_alternate };
        for (ways, 0..) |way, i| {
            _ = duration(&self.routes.duration[i], way.seconds);
            _ = distanceIn(&self.routes.distance[i], way.metres, units);
        }
        var buf: [96]u8 = undefined;
        copyText(&self.routes.comparison, std.mem.trimStart(u8, compared(&buf, ways[1], ways[0], units), "\n"));
        return self.routes;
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

    // Copy every borrowed instruction and turn before releasing the worker's
    // read guard. Toggling a highlight does not invalidate the directions.
    fn directions(self: *TripPanel) !StepRow.Directions {
        const legs = try self.trips.legs.get();
        const units = try self.app.prefs.units.get();
        if (legs.stale and !legs.none and legs.seq.len >= 2) return self.previous;
        self.previous = .{ .revision = self.previous.revision +% 1 };
        if (legs.none or legs.stale or legs.seq.len < 2) return self.previous;
        var count: usize = 0;
        switch (legs.source) {
            .this_computer => {
                var guard = try self.trips.plan.read();
                defer guard.deinit();
                const plan = planOf(guard.value) orelse return self.previous;
                const rows = plan.choice(legs.alternate).steps;
                count = rows.len;
                for (rows[0..@min(rows.len, max_steps)], 0..) |*step, i|
                    self.addStep(i, .of(step.maneuver), step.text(), null, units, .{ .local = step.at });
            },
            .service => {
                var guard = try (try self.trips.service.value()).read();
                defer guard.deinit();
                const plan = servicePlanOf(guard.value) orelse return self.previous;
                const rows = plan.choice(legs.alternate).steps;
                count = rows.len;
                for (rows[0..@min(rows.len, max_steps)], 0..) |*step, i|
                    self.addStep(i, step.icon, step.text(), if (step.icon == .arrive or step.metres < 5) null else step.metres, units, .{ .spot = step.at });
            },
        }
        self.previous.steps = self.steps[0..@min(count, max_steps)];
        self.previous.left_out = count -| max_steps;
        return self.previous;
    }

    fn addStep(self: *TripPanel, i: usize, icon: far.Icon, words: []const u8, metres: ?f32, units: prefs.Units, at: Trips.Turn) void {
        const step = &self.steps[i];
        step.* = .{
            .index = @intCast(i),
            .arrive = icon == .arrive,
            .glyph = switch (icon) {
                .head, .straight, .merge => "↑",
                .slight_left => "↖",
                .slight_right, .ramp => "↗",
                .left => "←",
                .right => "→",
                .sharp_left => "↙",
                .sharp_right => "↘",
                .u_turn => "↶",
                .roundabout => "↻",
                .ferry => "⛴",
                .arrive => "◉",
            },
        };
        copyText(&step.words, words);
        if (metres) |m| _ = distanceIn(&step.length, m, units);
        self.turns[i] = at;
    }

    fn lit(self: *TripPanel) !?u16 {
        return if (try self.trips.turn.get()) |turn| turn.row else null;
    }

    fn showTurn(self: *TripPanel, index: u16) !void {
        if (index >= self.previous.steps.len or (try self.trips.legs.getUntracked()).stale) return;
        const at = self.turns[index];
        try self.trips.showTurn(.{ .row = index, .at = at });
        try self.app.camera.lookAt(switch (at) {
            .local => |here| here,
            .spot => |here| .{ .x = @floatCast(here.x), .y = @floatCast(here.y) },
        });
    }

    fn trailState(self: *TripPanel) !Panel.Trail {
        const legs = try self.trips.legs.get();
        const status = try self.app.trail.status.get();
        return .{
            .status = @fromBackingInt(@intCast(@backingInt(status))),
            .count = try self.app.trail.count.get(),
            .routed = !legs.none and !legs.stale and legs.failure == .none and legs.total().routed != 0,
            .pace = if (legs.source == .service) @intFromFloat(trail_mod.speedFor(legs.total().seconds)) else trail_mod.speed,
            .stale = legs.stale,
        };
    }

    fn currentNotice(self: *TripPanel) !Panel.Notice {
        return switch (try self.trips.notice.get()) {
            .merged => |n| .{ .merged = .{ .added = n.added, .removed = n.removed, .kept = n.kept } },
            .confirm_new => |n| .{ .confirm_new = n },
            inline else => |_, tag| @unionInit(Panel.Notice, @tagName(tag), {}),
        };
    }

    fn visitAction(self: *TripPanel, action: VisitRow.Action) !void {
        switch (action) {
            .earlier => |id| try self.trips.moveStop(id, -1),
            .later => |id| try self.trips.moveStop(id, 1),
            .remove => |id| try self.trips.removeStop(id),
            .move => |move| {
                // Resolve both ends at drop time. The line marks the gap before
                // the target, or the end of the list for the reorder toolbar.
                const seq = try self.trips.sequence.getUntracked();
                const from = seq.indexOf(move.id) orelse return;
                const gap = if (move.before) |id| seq.indexOf(id) orelse return else seq.len;
                try self.trips.moveTo(move.id, if (from < gap) gap - 1 else gap);
            },
            .inspect => |id| {
                const seq = try self.trips.sequence.getUntracked();
                const at = seq.indexOf(id) orelse return;
                try self.trips.inspect(id);
                if (seq.place[at]) |p| try self.app.showOnMap(p);
            },
        }
    }

    fn act(self: *TripPanel, action: Panel.Action) !void {
        switch (action) {
            .name => |value| try self.trips.setName(value),
            .option => |on| {
                const mode = (try self.trips.active()).store.field(.mode);
                switch (try mode.getUntracked()) {
                    .walking => try mode.variantField(.walking, .quiet_streets).set(on),
                    .cycling => try mode.variantField(.cycling, .prefer_greenways).set(on),
                    .driving => try mode.variantField(.driving, .avoid_highways).set(on),
                }
            },
            .home_from => try self.setEnd(.home, .start),
            .home_to => try self.setEnd(.home, .end),
            .work_from => try self.setEnd(.work, .start),
            .work_to => try self.setEnd(.work, .end),
            .show_all => try self.app.showTrip(),
            .retry => try self.trips.retry(),
            .alternate => |alternate| try self.trips.chooseAlternate(alternate),
            .from_saved => {
                const saved = try self.app.browse.saved.getUntracked();
                var places = saved.iterator(.{});
                while (places.next()) |index| {
                    _ = self.trips.addStop(@intCast(index)) catch |err| switch (err) {
                        error.TripFull => break,
                        else => return err,
                    };
                }
            },
            .reverse => try self.trips.reverse(),
            .swap => try self.trips.swapEnds(),
            .note, .arrive, .earlier, .later => self.edit(action) catch |err| switch (err) {
                error.Disposed, error.Absent => {},
                else => return err,
            },
            .record => try self.app.trail.record(try self.app.trail.status.getUntracked() != .recording),
            .export_trail => self.onTrailExport(),
            .new => self.onNew(),
            .save => self.onSave(),
            .reopen => self.onReopen(),
            .merge => self.onMerge(),
        }
    }

    fn setEnd(self: *TripPanel, spot: guides_mod.Spot, end: Trips.End) !void {
        const ref = try self.app.guides.at(spot) orelse return;
        const there = try self.app.guides.shown(ref) orelse return;
        try self.app.directions(end, there.lat, there.lon, spot.word());
    }

    fn edit(self: *TripPanel, action: Panel.Action) !void {
        const row = self.editor orelse return;
        const arrival = row.field(.arrival);
        switch (action) {
            .note => |value| try row.field(.note).set(trip.text(trip.Note, value)),
            .arrive => |on| {
                if (!on) return arrival.set(null);
                const now = try self.app.browse.now.getUntracked();
                const minute: u16 = if (now) |moment| (moment.minute / trip.Arrival.step + 1) * trip.Arrival.step % (24 * 60) else 12 * 60;
                try arrival.set(.{ .minute = minute });
            },
            .earlier, .later => {
                const time = try arrival.getUntracked() orelse return;
                try arrival.set(time.shifted(if (action == .earlier) -trip.Arrival.step else trip.Arrival.step));
            },
            else => unreachable,
        }
    }

    // The completion callback owns one cancellable reference. Closing the
    // panel severs its back-pointer even if a successful reply is queued.
    fn beginDialog(self: *TripPanel) *c.GCancellable {
        const cancel = c.g_cancellable_new().?;
        self.choosing = cancel;
        c.g_object_set_data(@ptrCast(cancel), "panel", self);
        _ = c.g_object_ref(cancel);
        return cancel;
    }

    fn finishDialog(data: ?*anyopaque) ?*TripPanel {
        const cancel: *c.GCancellable = @ptrCast(@alignCast(data.?));
        defer c.g_object_unref(cancel);
        const self = of(c.g_object_get_data(@ptrCast(cancel), "panel") orelse return null);
        self.choosing = null;
        c.g_object_unref(cancel);
        return self;
    }

    fn onTrailExport(self: *TripPanel) void {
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
        const cancel = self.beginDialog();
        c.gtk_file_dialog_save(dialog, self.window.gtk(), cancel, onTrailChosen, cancel);
    }

    fn onTrailChosen(source: [*c]c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        var err: [*c]c.GError = null;
        const file = c.gtk_file_dialog_save_finish(@ptrCast(source), result, &err);
        defer if (err != null) c.g_error_free(err);
        defer if (file != null) c.g_object_unref(file);
        const self = finishDialog(data) orelse return;
        defer self.dropExport();
        if (file == null) return;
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

    fn onNew(self: *TripPanel) void {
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

    fn onSave(self: *TripPanel) void {
        const path = self.file orelse return self.say(.failed);
        const doc = self.trips.active() catch return;
        const value = doc.store.getUntracked() catch |err| return ui.report(err);
        const base = trip_file.save(path, &value) catch |err| return self.say(problem(err));
        // The draft now grows from the file just written.
        self.trips.file_base = base;
        trip_file.saveDraft(path, &value, base);
        self.say(.saved);
    }

    fn onReopen(self: *TripPanel) void {
        const path = self.file orelse return self.say(.no_file);
        const saved = trip_file.load(path) catch |err| return self.say(problem(err));
        self.trips.file_base = trip_file.baseOf(path);
        self.trips.open(saved) catch |err| return ui.report(err);
        self.say(.reopened);
    }

    fn onMerge(self: *TripPanel) void {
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
        const cancel = self.beginDialog();
        c.gtk_file_dialog_open(dialog, self.window.gtk(), cancel, onMergeChosen, cancel);
    }

    fn onMergeChosen(source: [*c]c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        var err: [*c]c.GError = null;
        const file = c.gtk_file_dialog_open_finish(@ptrCast(source), result, &err);
        defer if (err != null) c.g_error_free(err);
        defer if (file != null) c.g_object_unref(file);
        const self = finishDialog(data) orelse return;
        if (file == null) return;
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

test "mounted trip keeps a visit through reorder, retires its editor on removal and rebinds after merge" {
    const t = std.testing;
    const native = @import("z_kit").native;
    const Rows = struct {
        fn first(doc: *native.Document, id: []const u8) !native.Node {
            return at(doc, id, 0);
        }
        fn at(doc: *native.Document, id: []const u8, index: usize) !native.Node {
            var i: usize = 0;
            var child = try doc.getFirstChild(doc.getElementById(id) orelse return error.NoList);
            while (child) |node| : (child = try doc.getNextSibling(node)) {
                if (try doc.getNodeType(node) != .element) continue;
                if (i == index) return node;
                i += 1;
            }
            return error.NoRow;
        }
        fn drop(doc: *native.Document, target: native.Node, payload: []const u8) !void {
            try doc.dispatch(try doc.inputFor(target, .{ .drop = .{ .payload = payload } }));
        }
    };
    var map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded);
    defer map.deinit();
    var box: route.Box = .{};
    defer box.deinit();
    var host: @import("../testing.zig").Host = undefined;
    host.init();
    defer host.deinit();
    var app: App = undefined;
    try app.init(&host.rt, &map, &host.worker, &box, .{});
    defer app.deinit();
    var pane: state.Pane = undefined;
    try pane.init(&app, 0, App.home);
    defer pane.deinit();
    var doc = native.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = @import("zui_rt").hooks(&host.rt);
    const owner = try app.owner.child();
    defer owner.deinit();
    var panel: TripPanel = .{ .gpa = t.allocator, .app = &app, .trips = &app.trips, .window = undefined, .file = null };
    const root = try doc.createElement(.column);
    try doc.mount(root);
    const model = try panel.props(owner);
    try Panel.mount(try owner.child(), &doc, root, null, model);
    try doc.commit();
    const name = doc.getElementById("trip-name").?;
    try doc.dispatch(try doc.inputFor(name, .{ .edit = "Library walk" }));
    try doc.dispatch(try doc.inputFor(name, .reject));
    try t.expectEqualStrings("trip-name error", (try doc.getAttribute(name, .class)).?);

    // One way of travelling is always chosen, and pressing the chosen one keeps it.
    const walk = doc.getElementById("travel-walking").?;
    const drive = doc.getElementById("travel-driving").?;
    try doc.dispatch(try doc.inputFor(drive, .{ .toggle = true }));
    try t.expectEqual(.driving, try model.travel_mode.get());
    try t.expect((try doc.getAttribute(drive, .checked)).? and !(try doc.getAttribute(walk, .checked)).?);
    try doc.dispatch(try doc.inputFor(drive, .{ .toggle = false }));
    try t.expect((try doc.getAttribute(drive, .checked)).?);
    try model.travel_mode.set(.walking);
    try host.settle();
    try doc.commitPending();
    try t.expect((try doc.getAttribute(walk, .checked)).? and !(try doc.getAttribute(drive, .checked)).?);

    const first = try app.trips.addSpot(.{ .lat = 45.5201, .lon = -122.6802 }, "Library", .end);
    const second = try app.trips.addSpot(.{ .lat = 45.5183, .lon = -122.6765 }, "Square", .end);
    try host.settle();
    try doc.commitPending();
    const turn = try Rows.first(&doc, "trip-steps");
    try doc.dispatch(try doc.inputFor(turn, .click));
    try t.expectEqual(0, (try app.trips.turn.get()).?.row);
    try t.expectEqual(turn, try Rows.first(&doc, "trip-steps"));

    const row = try Rows.first(&doc, "trip-visits");
    try model.visit_action.call(.{ .inspect = first });
    try host.settle();
    const note = doc.getElementById("trip-note").?;
    try doc.dispatch(try doc.inputFor(note, .{ .edit = "Meet inside" }));
    try model.visit_action.call(.{ .later = first });
    try host.settle();
    try t.expect(!row.eql(try Rows.first(&doc, "trip-visits")));
    try t.expectEqual(note, doc.getElementById("trip-note").?);
    try t.expectEqual(2, (try model.inspection.get()).number);
    try model.visit_action.call(.{ .earlier = first });
    try host.settle();
    try t.expectEqual(row, try Rows.first(&doc, "trip-visits"));

    const third = try app.trips.addSpot(.{ .lat = 45.5242, .lon = -122.6816 }, "Bookstore", .end);
    try host.settle();
    try doc.commitPending();
    const tail = doc.getElementById("trip-reorder").?;
    const payload = try t.allocator.dupe(u8, (try doc.getAttribute(row, .draggable)).?);
    defer t.allocator.free(payload);
    try t.expectEqualStrings("trip-visit:1", payload);
    for ([_][]const u8{ "1", "guide:1", "trip-visit:", "trip-visit:0", "trip-visit:01", "trip-visit:+1", "trip-visit:1x", "trip-visit:4294967297" }) |bad| {
        try Rows.drop(&doc, tail, bad);
        try t.expectEqualSlices(u32, &.{ first, second, third }, (try model.ids.get()).slice());
    }
    // Dragging down inserts before the target, not at its old index.
    try Rows.drop(&doc, try Rows.at(&doc, "trip-visits", 2), payload);
    try host.settle();
    try t.expectEqualSlices(u32, &.{ second, first, third }, (try model.ids.get()).slice());
    try Rows.drop(&doc, tail, payload);
    try host.settle();
    try t.expectEqualSlices(u32, &.{ second, third, first }, (try model.ids.get()).slice());
    try t.expectEqual(row, try Rows.at(&doc, "trip-visits", 2));
    try t.expectEqual(3, (try model.inspection.get()).number);
    try Rows.drop(&doc, try Rows.first(&doc, "trip-visits"), payload);
    try host.settle();
    try t.expectEqualSlices(u32, &.{ first, second, third }, (try model.ids.get()).slice());
    try t.expectEqual(row, try Rows.first(&doc, "trip-visits"));
    try t.expectEqual(note, doc.getElementById("trip-note").?);

    const saved = try (try app.trips.active()).store.getUntracked();
    const delayed = try doc.inputFor(note, .{ .edit = "late edit" });
    try model.visit_action.call(.{ .remove = first });
    try host.settle();
    try Rows.drop(&doc, tail, payload);
    try t.expectEqualSlices(u32, &.{ second, third }, (try model.ids.get()).slice());
    try t.expectError(error.StaleNode, doc.getNodeType(note));
    try t.expectEqual(0, (try model.inspection.get()).number);
    _ = try app.trips.merge(saved);
    try host.settle();
    try doc.dispatch(delayed);
    const fresh = doc.getElementById("trip-note").?;
    try t.expectEqualStrings("Meet inside", (try doc.getAttribute(fresh, .value)).?);
    try doc.dispatch(try doc.inputFor(fresh, .reject));
    try t.expectEqualStrings("error", (try doc.getAttribute(fresh, .class)).?);
    try doc.dispatch(try doc.inputFor(fresh, .{ .edit = "At the door" }));
    try t.expectEqualStrings("At the door", (try model.inspection.get()).note.slice());
    try t.expectEqualStrings("", (try doc.getAttribute(fresh, .class)) orelse "");
    try app.trips.open(.{});
    try host.settle();
    try t.expect(doc.getElementById("trip-note") == null);
    try t.expect(doc.getElementById("trip-visits") == null);
    try t.expectEqualStrings("trip-name", (try doc.getAttribute(name, .class)).?);
}
