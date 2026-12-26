//! Projects Portland's place data into the embedded details card.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const guides = @import("../guides/guides.zig");
const guides_ui = @import("../guides/guides_ui.zig");
const hours = @import("hours.zig");
const mapdata = @import("mapdata.zig");
const browse = @import("browse.zig");
const trip = @import("../trips/trip.zig");
const ui = @import("../ui.zig");
const World = @import("../places/world.zig").World;
const App = @import("../state.zig").App;
const Embedded = @import("../zui_embed.zig").Embedded;
const Card = @import("portland/PlaceCard.zui");

pub const Details = struct {
    pub const width = 300;

    app: *App,
    display: *c.GtkWidget,
    root: *c.GtkWidget,
    embedded: Embedded = .{},
    owner: ?g.Owner = null,
    keeper: guides_ui.Keeper = undefined,
    scroll_offset: ?*c.GtkAdjustment = null,
    notice_timer: c.guint = 0,

    // The map owns the raw strings. These formatted slices live as long as
    // the card, and are only rewritten when a different place is selected.
    kind: [200]u8 = undefined,
    schedule: [512]u8 = undefined,
    osm: [64]u8 = undefined,
    chips: [5][]const u8 = undefined,

    pub fn build(self: *Details, app: *App, window: *c.GtkWidget) void {
        self.* = .{ .app = app, .display = window, .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0) };
        ui.addClass(self.root, "card");
        ui.addClass(self.root, "details");
        c.gtk_widget_set_halign(self.root, c.GTK_ALIGN_START);
        c.gtk_widget_set_valign(self.root, c.GTK_ALIGN_START);
        c.gtk_widget_set_size_request(self.root, width, -1);
        c.gtk_widget_set_visible(self.root, 0);
    }

    pub fn watch(self: *Details) !void {
        const owner = try self.app.owner.child();
        self.owner = owner;
        errdefer self.deinit();
        const content = try self.embedded.open(self.app, Card, .{
            .place = try .new(owner, self, placeOf),
            .status = try .new(owner, self.app, statusOf),
            .saved = try .new(owner, self.app, savedOf),
            .trip = try .new(owner, self.app, tripOf),
            .notice = try .new(owner, self.app, noticeOf),
            .action = try .init(owner, Actions{ .view = self }, act),
        });
        ui.append(self.root, content);

        // These direct children are permanent. Until the guide picker is a
        // component it occupies its own empty box, outside all dynamic ranges.
        c.gtk_box_set_spacing(@ptrCast(content), 3);
        var child = c.gtk_widget_get_first_child(content);
        while (child) |widget| : (child = c.gtk_widget_get_next_sibling(widget)) {
            if (c.gtk_widget_has_css_class(widget, "guide-picker") != 0) {
                self.keeper.build(self.app, self, subject);
                ui.append(widget, self.keeper.root);
                try self.keeper.watch(owner);
            } else if (c.gtk_widget_has_css_class(widget, "actions") != 0) {
                c.gtk_box_set_homogeneous(@ptrCast(widget), 1);
            } else if (c.gtk_widget_has_css_class(widget, "place-info") != 0) {
                c.gtk_scrolled_window_set_propagate_natural_height(@ptrCast(widget), 1);
                // An overlay scrollbar covers the close button on short windows.
                c.gtk_scrolled_window_set_overlay_scrolling(@ptrCast(widget), 0);
                self.scroll_offset = c.gtk_scrolled_window_get_vadjustment(@ptrCast(widget));
            }
        }
        _ = try g.RenderEffect.new(owner, self, show);
    }

    pub fn deinit(self: *Details) void {
        if (self.notice_timer != 0) _ = c.g_source_remove(self.notice_timer);
        self.notice_timer = 0;
        // Retire focus while GtkPaned can still follow it through the card.
        if (c.gtk_window_get_focus(@ptrCast(self.display))) |focus| {
            if (c.gtk_widget_is_ancestor(focus, self.root) != 0)
                c.gtk_window_set_focus(@ptrCast(self.display), null);
        }
        if (self.owner) |owner| owner.deinit();
        self.owner = null;
        self.embedded.close();
    }

    fn show(self: *Details) !void {
        const selected = try self.app.browse.selected.get();
        if (self.scroll_offset) |offset| c.gtk_adjustment_set_value(offset, 0);
        c.gtk_widget_set_visible(self.root, @intFromBool(selected != null));
    }

    fn subject(ctx: *anyopaque) anyerror!guides.Subject {
        const self: *Details = @ptrCast(@alignCast(ctx));
        const index = try self.app.browse.selected.get() orelse return .none;
        return .{ .place = World.fromBundled(self.app.map, index) };
    }

    fn placeOf(self: *Details) !Card.Place {
        const index = try self.app.browse.selected.get() orelse return .{};
        const place = self.app.map.places[index];
        const amenities = [_]struct { bool, []const u8 }{
            .{ place.wifi, if (place.wifi_free) "Free Wi-Fi" else "Wi-Fi" },
            .{ place.outdoor, "Outdoor seating" },
            .{ place.takeaway, "Takeaway" },
            .{ place.wheelchair, "Step-free" },
            .{ place.toilets, "Restrooms" },
        };
        var shown: usize = 0;
        var used: usize = 0;
        for (amenities) |chip| {
            if (!chip[0] or used + chip[1].len > 30) continue;
            self.chips[shown] = chip[1];
            used += chip[1].len + 3;
            shown += 1;
        }
        return .{
            .index = index,
            .name = place.name,
            .kind = kindLine(&self.kind, place, true),
            .category = switch (place.category) {
                inline else => |category| "kind " ++ @tagName(category),
            },
            .chips = self.chips[0..shown],
            .expects_hours = place.category != .transit and place.category != .parks,
            .hours = formatHours(&self.schedule, place.hours),
            .street = place.street,
            .city = place.city,
            .phone = place.phone,
            .website = place.website,
            .osm = try std.mem.print(&self.osm, "OpenStreetMap {t} {d}", .{ place.key.kind, place.key.id }),
        };
    }

    fn statusOf(app: *App) !Card.Status {
        const index = try app.browse.selected.get() orelse return .{};
        const raw = app.map.places[index].hours;
        if (raw.len == 0) return .{};
        const now = try app.browse.now.get() orelse return .{};
        var buf: [64]u8 = undefined;
        const status = hours.describe(&buf, raw, now) orelse return .{};
        var result: Card.Status = .{ .open = status.open };
        @memcpy(result.line[0..status.text.len], status.text);
        return result;
    }

    fn savedOf(app: *App) !Card.Saved {
        const index = try app.browse.selected.get() orelse return .{};
        if (!(try app.browse.saved.get()).isSet(index)) return .{};
        const saving = try app.saving.now.get();
        const in_file = (try app.saving.in_file.get()).saved.isSet(index);
        return .{
            .active = true,
            .label = std.mem.span(saving.savedLabel(in_file)),
            .tip = std.mem.span(saving.tip(in_file, "Remove from your saved places")),
        };
    }

    fn tripOf(app: *App) !Card.Trip {
        const index = try app.browse.selected.get() orelse return .first;
        const seq = try app.trips.sequence.get();
        if (seq.len == trip.max_stops) return .full;
        return if (std.mem.indexOfScalar(?mapdata.PlaceIndex, seq.place[0..seq.len], index) != null) .another else .first;
    }

    fn noticeOf(app: *App) !Card.Notice {
        return switch (try app.browse.notice.get()) {
            .none => .none,
            .address => .address,
            .coordinates => .coordinates,
        };
    }

    const Actions = struct { view: *Details };

    fn act(ctx: Actions, action: Card.Action) anyerror!void {
        const self = ctx.view;
        const app = self.app;
        const index = try app.browse.selected.getUntracked() orelse return;
        const place = app.map.places[index];
        switch (action) {
            .close => try app.select(null),
            .save => try app.browse.toggleSaved(index),
            .show => try app.showOnMap(index),
            .add => try app.addToTrip(index),
            .website => {
                if (place.website.len == 0) return;
                const uri = try app.rt.allocator.dupeSentinel(u8, place.website, 0);
                defer app.rt.allocator.free(uri);
                const launcher = c.gtk_uri_launcher_new(uri.ptr);
                defer c.g_object_unref(launcher);
                c.gtk_uri_launcher_launch(launcher, @ptrCast(self.display), null, null, null);
            },
            .copy_address => {
                var buf: [400]u8 = undefined;
                const sep: []const u8 = if (place.street.len != 0 and place.city.len != 0) ", " else "";
                try self.copy(try std.mem.printSentinel(&buf, "{s}{s}{s}", .{ place.street, sep, place.city }, 0), .address);
            },
            .copy_coords => {
                const at = app.map.latLon(place.at);
                var buf: [64]u8 = undefined;
                try self.copy(try std.mem.printSentinel(&buf, "{d:.5}, {d:.5}", .{ at.lat, at.lon }, 0), .coordinates);
            },
        }
    }

    fn copy(self: *Details, text: [:0]const u8, notice: browse.Notice) !void {
        c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(self.display), text.ptr);
        try self.app.browse.notice.set(notice);
        if (self.notice_timer != 0) _ = c.g_source_remove(self.notice_timer);
        self.notice_timer = c.g_timeout_add(1600, onNoticeDone, self);
    }

    fn onNoticeDone(data: c.gpointer) callconv(.c) c.gboolean {
        const self: *Details = @ptrCast(@alignCast(data.?));
        self.notice_timer = 0;
        ui.report(self.app.browse.notice.set(.none));
        return 0;
    }
};

/// "Restaurant · Thai": what a place is, from its OpenStreetMap tags. With
/// `with_branch`, a chain's branch name goes in the middle.
pub fn kindLine(buf: []u8, place: mapdata.Place, with_branch: bool) []const u8 {
    var len: usize = 0;
    const parts = [_][]const u8{ place.kind, if (with_branch) place.branch else "", place.detail };
    for (parts) |part| {
        if (part.len == 0) continue;
        // "Café · Coffee shop" says the same thing twice.
        if (len != 0 and std.ascii.findIgnoreCase(buf[0..len], part) != null) continue;
        const sep: []const u8 = if (len == 0) "" else " \u{00B7} ";
        const start = len + sep.len;
        const text = std.mem.print(buf[len..], "{s}{s}", .{ sep, part }) catch break;
        len += text.len;
        buf[start] = std.ascii.toUpper(buf[start]);
    }
    return buf[0..len];
}

/// Turns OSM `opening_hours` into readable lines: one rule per line, day names spelled out.
fn formatHours(buf: []u8, raw: []const u8) []const u8 {
    const days = [_][2][]const u8{
        .{ "Mo", "Mon" }, .{ "Tu", "Tue" }, .{ "We", "Wed" }, .{ "Th", "Thu" },
        .{ "Fr", "Fri" }, .{ "Sa", "Sat" }, .{ "Su", "Sun" }, .{ "PH", "Holidays" },
    };
    var len: usize = 0;
    var i: usize = 0;
    outer: while (i < raw.len and len + 12 < buf.len) {
        const before_ok = i == 0 or !std.ascii.isAlphabetic(raw[i - 1]);
        const after_ok = i + 2 >= raw.len or !std.ascii.isAlphabetic(raw[i + 2]);
        if (before_ok and after_ok and i + 2 <= raw.len) for (days) |day| {
            if (std.mem.eql(u8, raw[i .. i + 2], day[0])) {
                @memcpy(buf[len..][0..day[1].len], day[1]);
                len += day[1].len;
                i += 2;
                continue :outer;
            }
        };
        if (raw[i] == ';') {
            buf[len] = '\n';
            len += 1;
            i += 1;
            while (i < raw.len and raw[i] == ' ') i += 1;
            continue;
        }
        if (raw[i] == ',' and i + 1 < raw.len and raw[i + 1] != ' ') {
            buf[len] = ',';
            buf[len + 1] = ' ';
            len += 2;
        } else if (raw[i] == '-') {
            // Between day names the dash gets hair spaces. GTK 4.24 with Adwaita Sans
            // shaves the top pixel row off a whole line that has an en dash right before a "T".
            const before_day = i + 1 < raw.len and std.ascii.isAlphabetic(raw[i + 1]);
            const dash = if (before_day) "\u{200A}\u{2013}\u{200A}" else "\u{2013}";
            @memcpy(buf[len..][0..dash.len], dash);
            len += dash.len;
        } else {
            buf[len] = raw[i];
            len += 1;
        }
        i += 1;
    }
    return buf[0..len];
}

test "opening hours read naturally" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("Mon\u{200A}\u{2013}\u{200A}Fri 07:00\u{2013}17:00\nSat, Sun 08:00\u{2013}16:00", formatHours(&buf, "Mo-Fr 07:00-17:00; Sa,Su 08:00-16:00"));
}
