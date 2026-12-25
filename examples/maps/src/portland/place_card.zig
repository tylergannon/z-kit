//! Owns the details card for one of Portland's places.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const guides_mod = @import("../guides/guides.zig");
const guides_ui = @import("../guides/guides_ui.zig");
const hours = @import("hours.zig");
const mapdata = @import("mapdata.zig");
const render = @import("render.zig");
const browse = @import("browse.zig");
const state = @import("../state.zig");
const trip = @import("../trips/trip.zig");
const ui = @import("../ui.zig");
const world_mod = @import("../places/world.zig");
const App = state.App;

/// The card for one of Portland's places.
pub const Details = struct {
    pub const width = 300;

    app: *App,
    display: *c.GtkWidget,
    root: *c.GtkWidget,
    title: *c.GtkWidget,
    kind: *c.GtkWidget,
    chips: *c.GtkWidget,
    chip: [5]*c.GtkWidget,
    address_head: *c.GtkWidget,
    address: *c.GtkWidget,
    hours_head: *c.GtkWidget,
    status: *c.GtkWidget,
    hours: *c.GtkWidget,
    contact_head: *c.GtkWidget,
    phone: *c.GtkWidget,
    website: *c.GtkWidget,
    osm: *c.GtkWidget,
    save: *c.GtkWidget,
    copy_address: *c.GtkWidget,
    copy_coords: *c.GtkWidget,
    add_to_trip: *c.GtkWidget,
    notice_timer: c.guint = 0,
    keeper: guides_ui.Keeper = undefined,

    fn subject(ctx: *anyopaque) anyerror!guides_mod.Subject {
        const self: *Details = @ptrCast(@alignCast(ctx));
        const index = try self.app.browse.selected.get() orelse return .none;
        return .{ .place = world_mod.World.fromBundled(self.app.map, index) };
    }

    pub fn build(self: *Details, app: *App, window: *c.GtkWidget) void {
        self.* = .{
            .app = app,
            .display = window,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 3),
            .title = ui.label("", "title"),
            .kind = ui.label("", "kind"),
            .chips = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 5),
            .chip = undefined,
            .address_head = ui.label("ADDRESS", "section"),
            .address = ui.label("", "body"),
            .hours_head = ui.label("HOURS", "section"),
            .status = ui.label("", "status"),
            .hours = ui.label("", "body"),
            .contact_head = ui.label("CONTACT", "section"),
            .phone = ui.label("", "body"),
            .website = ui.widget(c.gtk_link_button_new("")),
            .osm = ui.label("", "osm"),
            .save = ui.widget(c.gtk_button_new_with_label("Save")),
            .copy_address = ui.widget(c.gtk_button_new_with_label("Copy Address")),
            .copy_coords = ui.widget(c.gtk_button_new_with_label("Copy Coordinates")),
            .add_to_trip = ui.widget(c.gtk_button_new_with_label("Add to Trip")),
        };
        const root = self.root;
        ui.addClass(root, "card");
        ui.addClass(root, "details");
        c.gtk_widget_set_halign(root, c.GTK_ALIGN_START);
        c.gtk_widget_set_valign(root, c.GTK_ALIGN_START);
        c.gtk_widget_set_size_request(root, width, -1);
        c.gtk_widget_set_visible(root, 0);

        const head = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
        c.gtk_label_set_wrap(@ptrCast(self.title), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.title), 22);
        c.gtk_widget_set_hexpand(self.title, 1);
        ui.append(head, self.title);
        const close = ui.widget(c.gtk_button_new_with_label("\u{2715}"));
        ui.addClass(close, "close");
        c.gtk_widget_set_valign(close, c.GTK_ALIGN_START);
        c.gtk_widget_set_tooltip_text(close, "Close (Esc)");
        ui.a11yName(close, "Close details");
        ui.connect(close, "clicked", onClose, self);
        ui.append(head, close);
        ui.append(root, head);
        c.gtk_label_set_wrap(@ptrCast(self.kind), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.kind), 34);
        ui.append(root, self.kind);

        c.gtk_widget_set_margin_top(self.chips, 8);
        for (&self.chip) |*chip| {
            chip.* = ui.label("", "chip");
            ui.append(self.chips, chip.*);
        }
        ui.append(root, self.chips);

        inline for (.{ "address", "hours", "phone" }) |field| {
            c.gtk_label_set_wrap(@ptrCast(@field(self, field)), 1);
            c.gtk_label_set_max_width_chars(@ptrCast(@field(self, field)), 34);
            c.gtk_label_set_selectable(@ptrCast(@field(self, field)), 1);
        }
        ui.append(root, self.hours_head);
        ui.append(root, self.status);
        ui.append(root, self.hours);
        ui.append(root, self.address_head);
        ui.append(root, self.address);
        ui.append(root, self.contact_head);
        ui.append(root, self.phone);
        ui.addClass(self.website, "link");
        c.gtk_widget_set_halign(self.website, c.GTK_ALIGN_START);
        ui.append(root, self.website);

        const actions = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
        ui.addClass(actions, "actions");
        c.gtk_box_set_homogeneous(@ptrCast(actions), 1);
        ui.addClass(self.save, "save");
        ui.connect(self.save, "clicked", onSave, self);
        ui.append(actions, self.save);
        const reveal = ui.widget(c.gtk_button_new_with_label("Show on Map"));
        c.gtk_widget_set_tooltip_text(reveal, "Bring this place back into view");
        ui.connect(reveal, "clicked", onShow, self);
        ui.append(actions, reveal);
        ui.append(root, actions);

        ui.addClass(self.add_to_trip, "add-to-trip");
        ui.connect(self.add_to_trip, "clicked", onAddToTrip, self);
        ui.append(root, self.add_to_trip);
        self.keeper.build(app, self, subject);
        ui.append(root, self.keeper.root);

        const copies = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
        ui.addClass(copies, "actions");
        ui.addClass(copies, "copies");
        c.gtk_box_set_homogeneous(@ptrCast(copies), 1);
        c.gtk_widget_set_tooltip_text(self.copy_address, "Copy the street address to the clipboard");
        c.gtk_widget_set_tooltip_text(self.copy_coords, "Copy latitude and longitude to the clipboard");
        ui.connect(self.copy_address, "clicked", onCopyAddress, self);
        ui.connect(self.copy_coords, "clicked", onCopyCoords, self);
        ui.append(copies, self.copy_address);
        ui.append(copies, self.copy_coords);
        ui.append(root, copies);
        ui.append(root, self.osm);
    }

    /// Stops the pending "copied" timer. Call before the app's signals are disposed.
    pub fn deinit(self: *Details) void {
        if (self.notice_timer != 0) _ = c.g_source_remove(self.notice_timer);
        self.notice_timer = 0;
    }

    pub fn watch(self: *Details) !void {
        _ = try g.RenderEffect.new(self.app.owner, self, show);
        _ = try g.RenderEffect.new(self.app.owner, self, showHours);
        _ = try g.RenderEffect.new(self.app.owner, self, showNotice);
        _ = try g.RenderEffect.new(self.app.owner, self, showTripButton);
        try self.keeper.watch(self.app.owner);
    }

    /// Says whether this place is already a visit, and stops at a full trip.
    fn showTripButton(self: *Details) anyerror!void {
        const index = try self.app.browse.selected.get() orelse return;
        const seq = try self.app.trips.sequence.get();
        var visits: usize = 0;
        for (seq.place[0..seq.len]) |place| {
            if (place == index) visits += 1;
        }
        const full = seq.len == trip.max_stops;
        c.gtk_widget_set_sensitive(self.add_to_trip, @intFromBool(!full));
        c.gtk_button_set_label(@ptrCast(self.add_to_trip), if (full) "Trip Is Full" else if (visits == 0) "+ Add to Trip" else "+ Add Another Visit");
        c.gtk_widget_set_tooltip_text(self.add_to_trip, if (full) "A trip holds 24 visits" else if (visits == 0) "Add a visit to this place at the end of the trip" else "This place is already in the trip. Add one more visit to it.");
    }

    fn of(data: ?*anyopaque) *Details {
        return @ptrCast(@alignCast(data.?));
    }

    fn show(self: *Details) anyerror!void {
        const selected = try self.app.browse.selected.get();
        c.gtk_widget_set_visible(self.root, @intFromBool(selected != null));
        const index = selected orelse return;
        const place = self.app.map.places[index];
        const saved = (try self.app.browse.saved.get()).isSet(index);
        var buf: [512]u8 = undefined;

        ui.setText(self.title, place.name);
        var kind_buf: [200]u8 = undefined;
        var escaped: [400]u8 = undefined;
        const markup = try std.mem.printSentinel(&buf, "<span foreground=\"{s}\">{s}</span>", .{
            render.categoryTextHex(place.category), escapeMarkup(&escaped, kindLine(&kind_buf, place, true)),
        }, 0);
        c.gtk_label_set_markup(@ptrCast(self.kind), markup.ptr);

        const chips = [_]struct { bool, []const u8 }{
            .{ place.wifi, if (place.wifi_free) "Free Wi-Fi" else "Wi-Fi" },
            .{ place.outdoor, "Outdoor seating" },
            .{ place.takeaway, "Takeaway" },
            .{ place.wheelchair, "Step-free" },
            .{ place.toilets, "Restrooms" },
        };
        var shown: usize = 0;
        var used: usize = 0;
        for (chips, self.chip) |chip, widget| {
            // Keep the row inside the card: stop adding chips once it would overflow.
            const fits = chip[0] and used + chip[1].len <= 30;
            c.gtk_widget_set_visible(widget, @intFromBool(fits));
            if (!fits) continue;
            ui.setText(widget, chip[1]);
            used += chip[1].len + 3;
            shown += 1;
        }
        c.gtk_widget_set_visible(self.chips, @intFromBool(shown != 0));

        const has_address = place.street.len != 0 or place.city.len != 0;
        c.gtk_widget_set_visible(self.address_head, @intFromBool(has_address));
        c.gtk_widget_set_visible(self.address, @intFromBool(has_address));
        c.gtk_widget_set_sensitive(self.copy_address, @intFromBool(place.street.len != 0));
        if (place.street.len != 0 and place.city.len != 0)
            ui.setTextFmt(self.address, "{s}\n{s}", .{ place.street, place.city })
        else
            ui.setTextFmt(self.address, "{s}{s}", .{ place.street, place.city });

        const has_contact = place.phone.len != 0 or place.website.len != 0;
        c.gtk_widget_set_visible(self.contact_head, @intFromBool(has_contact));
        c.gtk_widget_set_visible(self.phone, @intFromBool(place.phone.len != 0));
        ui.setText(self.phone, place.phone);
        c.gtk_widget_set_visible(self.website, @intFromBool(place.website.len != 0));
        if (place.website.len != 0) {
            const uri = try std.mem.printSentinel(&buf, "{s}", .{place.website}, 0);
            c.gtk_link_button_set_uri(@ptrCast(self.website), uri.ptr);
            var shown_uri: []const u8 = place.website;
            inline for (.{ "https://", "http://", "www." }) |prefix| {
                if (std.mem.startsWith(u8, shown_uri, prefix)) shown_uri = shown_uri[prefix.len..];
            }
            const text = try std.mem.printSentinel(&buf, "{s}", .{std.mem.trimEnd(u8, shown_uri, "/")}, 0);
            c.gtk_button_set_label(@ptrCast(self.website), text.ptr);
            // A long address ends in an ellipsis instead of running out of the card.
            const link_text = c.gtk_button_get_child(@ptrCast(self.website));
            c.gtk_label_set_ellipsize(@ptrCast(link_text), c.PANGO_ELLIPSIZE_END);
            c.gtk_label_set_max_width_chars(@ptrCast(link_text), 30);
        }

        const saving = try self.app.saving.now.get();
        const in_file = (try self.app.saving.in_file.get()).saved.isSet(index);
        c.gtk_button_set_label(@ptrCast(self.save), if (saved) saving.savedLabel(in_file) else "\u{2606} Save");
        c.gtk_widget_set_tooltip_text(self.save, if (!saved) "Keep this place in Saved" else saving.tip(in_file, "Remove from your saved places"));
        if (saved) c.gtk_widget_add_css_class(self.save, "saved") else c.gtk_widget_remove_css_class(self.save, "saved");
        ui.setTextFmt(self.osm, "OpenStreetMap {t} {d}", .{ place.key.kind, place.key.id });
    }

    /// The open-or-closed line. It reads the clock signal, so it turns over by
    /// itself at closing time while the card stays open.
    fn showHours(self: *Details) anyerror!void {
        const index = try self.app.browse.selected.get() orelse return;
        const place = self.app.map.places[index];
        var buf: [512]u8 = undefined;
        // A bus stop or a park with no hours mapped simply has no hours section.
        const expects_hours = place.category != .transit and place.category != .parks;
        const has_section = place.hours.len != 0 or expects_hours;
        c.gtk_widget_set_visible(self.hours_head, @intFromBool(has_section));
        c.gtk_widget_set_visible(self.hours, @intFromBool(has_section));
        c.gtk_widget_remove_css_class(self.hours, "missing");
        if (place.hours.len == 0) {
            c.gtk_widget_set_visible(self.status, 0);
            c.gtk_widget_add_css_class(self.hours, "missing");
            ui.setText(self.hours, "Hours not listed");
            return;
        }
        ui.setText(self.hours, formatHours(&buf, place.hours));
        // Only hours this app fully understands get an open/closed line. Anything
        // else (holidays, seasons, "by appointment") is shown as written above.
        const now = try self.app.browse.now.get();
        const status = if (now) |moment| hours.describe(&buf, place.hours, moment) else null;
        c.gtk_widget_set_visible(self.status, @intFromBool(status != null));
        if (status) |line| {
            ui.setText(self.status, line.text);
            c.gtk_widget_remove_css_class(self.status, if (line.open) "closed" else "open");
            c.gtk_widget_add_css_class(self.status, if (line.open) "open" else "closed");
        }
    }

    /// A copy button says "Copied" for a moment.
    fn showNotice(self: *Details) anyerror!void {
        const notice = try self.app.browse.notice.get();
        c.gtk_button_set_label(@ptrCast(self.copy_address), if (notice == .address) "\u{2713} Copied" else "Copy Address");
        c.gtk_button_set_label(@ptrCast(self.copy_coords), if (notice == .coordinates) "\u{2713} Copied" else "Copy Coordinates");
    }

    fn onClose(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.select(null));
    }

    fn onSave(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const app = of(data).app;
        if (app.browse.selected.getUntracked() catch null) |place| ui.report(app.browse.toggleSaved(place));
    }

    fn onShow(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const app = of(data).app;
        if (app.browse.selected.getUntracked() catch null) |place| ui.report(app.showOnMap(place));
    }

    fn onAddToTrip(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const app = of(data).app;
        if (app.browse.selected.getUntracked() catch null) |place| ui.report(app.addToTrip(place));
    }

    fn onCopyAddress(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const index = (self.app.browse.selected.getUntracked() catch null) orelse return;
        const place = self.app.map.places[index];
        var buf: [400]u8 = undefined;
        const sep: []const u8 = if (place.street.len != 0 and place.city.len != 0) ", " else "";
        const text = std.mem.printSentinel(&buf, "{s}{s}{s}", .{ place.street, sep, place.city }, 0) catch return;
        self.copy(text, .address);
    }

    fn onCopyCoords(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const index = (self.app.browse.selected.getUntracked() catch null) orelse return;
        const at = self.app.map.latLon(self.app.map.places[index].at);
        var buf: [64]u8 = undefined;
        const text = std.mem.printSentinel(&buf, "{d:.5}, {d:.5}", .{ at.lat, at.lon }, 0) catch return;
        self.copy(text, .coordinates);
    }

    /// Puts text on the system clipboard and writes the notice input; the buttons
    /// follow that signal.
    fn copy(self: *Details, text: [:0]const u8, notice: browse.Notice) void {
        c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(self.display), text.ptr);
        ui.report(self.app.browse.notice.set(notice));
        if (self.notice_timer != 0) _ = c.g_source_remove(self.notice_timer);
        self.notice_timer = c.g_timeout_add(1600, onNoticeDone, self);
    }

    fn onNoticeDone(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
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

/// Makes text safe inside Pango markup.
fn escapeMarkup(buf: []u8, text: []const u8) []const u8 {
    var len: usize = 0;
    for (text) |ch| {
        const piece: []const u8 = switch (ch) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            else => &.{ch},
        };
        if (len + piece.len > buf.len) break;
        @memcpy(buf[len..][0..piece.len], piece);
        len += piece.len;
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
