//! Details for the selected world place. Sidebar owns the search and saved lists.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const state = @import("../state.zig");
const guides_ui = @import("../guides/guides_ui.zig");
const guides_mod = @import("../guides/guides.zig");
const ui = @import("../ui.zig");
const world = @import("world.zig");
const App = state.App;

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
    note_timer: c.guint = 0,

    fn subject(self: *Card) anyerror!guides_mod.Subject {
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
            .keeper = try guides_ui.keeperModel(owner, self.app, self, subject),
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
