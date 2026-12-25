//! Remembers saved places, the main camera and the panel switches between runs.
//!
//! An effect notices changes and arms one short timer; the timer writes the file.
//! `ZKIT_MAPS_STATE=<path>` moves the file; `ZKIT_MAPS_STATE=none` turns this off.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const state = @import("state.zig");
const mapdata = @import("mapdata.zig");
const world = @import("world.zig");
const tools = @import("tools.zig");

pub const Session = struct {
    app: *state.App,
    path: ?[*:0]u8,
    timer: c.guint = 0,
    writes: u32 = 0,
    book_edits: u32 = 0,
    /// Saved places this map file does not contain, kept word for word so a
    /// smaller or older map never erases them from the session file.
    elsewhere: [1024]u8 = undefined,
    elsewhere_len: usize = 0,

    const group = "maps";

    pub fn init(app: *state.App) Session {
        const override = c.g_getenv("ZKIT_MAPS_STATE");
        const path: ?[*:0]u8 = if (override != null)
            (if (std.mem.eql(u8, std.mem.span(override), "none")) null else c.g_strdup(override))
        else
            c.g_build_filename(c.g_get_user_state_dir(), "z-kit-maps", "session.ini", @as(?*anyopaque, null));
        return .{ .app = app, .path = path };
    }

    pub fn deinit(self: *Session) void {
        if (self.timer != 0) {
            _ = c.g_source_remove(self.timer);
            self.timer = 0;
            self.write();
        }
        if (self.path) |path| c.g_free(path);
    }

    /// Reads the last session into the app's signals. Where the main map should open.
    pub fn restore(self: *Session) !geo.Camera {
        var camera = state.App.home;
        const path = self.path orelse return camera;
        const file = c.g_key_file_new();
        defer c.g_key_file_free(file);
        if (c.g_key_file_load_from_file(file, path, c.G_KEY_FILE_NONE, null) == 0) return camera;
        if (c.g_key_file_has_key(file, group, "zoom", null) != 0) {
            camera = (geo.Camera{
                .x = @floatCast(c.g_key_file_get_double(file, group, "x", null)),
                .y = @floatCast(c.g_key_file_get_double(file, group, "y", null)),
                .zoom = @floatCast(c.g_key_file_get_double(file, group, "zoom", null)),
            });
            if (std.math.isFinite(camera.x + camera.y + camera.zoom)) camera = self.app.map.world.limit(camera, .{});
            if (!std.math.isFinite(camera.x + camera.y + camera.zoom)) camera = state.App.home;
        }
        if (c.g_key_file_has_key(file, group, "readout", null) != 0)
            try self.app.show_readout.set(c.g_key_file_get_boolean(file, group, "readout", null) != 0);
        if (c.g_key_file_has_key(file, group, "overview", null) != 0)
            try self.app.show_overview.set(c.g_key_file_get_boolean(file, group, "overview", null) != 0);
        if (c.g_key_file_has_key(file, group, "trip", null) != 0)
            try self.app.trips.show.set(c.g_key_file_get_boolean(file, group, "trip", null) != 0);
        // Which of a trip's two ways was chosen.
        if (c.g_key_file_has_key(file, group, "trip_second_way", null) != 0)
            try self.app.trips.use_alternate.set(c.g_key_file_get_boolean(file, group, "trip_second_way", null) != 0);
        const p = &self.app.prefs;
        if (choice(prefs.Theme, file, "theme")) |v| try p.theme.set(v);
        if (choice(prefs.MapStyle, file, "map_style")) |v| try p.style.set(v);
        if (choice(prefs.Units, file, "units")) |v| try p.units.set(v);
        if (choice(prefs.Wheel, file, "wheel")) |v| try p.wheel.set(v);
        if (c.g_key_file_has_key(file, group, "reduced_motion", null) != 0)
            try p.reduced_motion.set(c.g_key_file_get_boolean(file, group, "reduced_motion", null) != 0);
        if (c.g_key_file_has_key(file, group, "offline_only", null) != 0)
            try p.offline_only.set(c.g_key_file_get_boolean(file, group, "offline_only", null) != 0);
        if (c.g_key_file_has_key(file, group, "cache_mb", null) != 0)
            try p.setCacheCap(@intCast(std.math.clamp(c.g_key_file_get_integer(file, group, "cache_mb", null), 0, prefs.Prefs.max_cache_mb)));
        if (c.g_key_file_has_key(file, group, "sidebar", null) != 0)
            try self.app.show_sidebar.set(c.g_key_file_get_boolean(file, group, "sidebar", null) != 0);
        if (c.g_key_file_has_key(file, group, "regions", null) != 0)
            try self.app.show_regions.set(c.g_key_file_get_boolean(file, group, "regions", null) != 0);
        const saved = c.g_key_file_get_string(file, group, "saved", null);
        if (saved != null) {
            defer c.g_free(saved);
            var set: mapdata.PlaceSet = .empty;
            var ids = std.mem.tokenizeScalar(u8, std.mem.span(saved), ',');
            // Saved places are stored by OpenStreetMap element ("n123", "w456"), so
            // they survive a refreshed map and never depend on list order.
            while (ids.next()) |id| {
                if (self.resolve(id)) |place| {
                    set.set(place);
                } else if (self.elsewhere_len + id.len + 1 <= self.elsewhere.len) {
                    const kept = std.mem.print(self.elsewhere[self.elsewhere_len..], "{s},", .{id}) catch unreachable;
                    self.elsewhere_len += kept.len;
                }
            }
            try self.app.saved.set(set);
        }
        try self.app.world.book.patch(readBook(file));
        var pins: [tools.max_pins]tools.Dropped = undefined;
        try self.app.tools.restore(readPins(file, &pins));
        return camera;
    }

    const book_group = "world";

    /// Saved pins: one group each. A pin that was not saved is not written.
    fn readPins(file: ?*c.GKeyFile, out: *[tools.max_pins]tools.Dropped) []const tools.Dropped {
        var n: usize = 0;
        var index: usize = 0;
        while (index < tools.max_pins) : (index += 1) {
            var group_buf: [24]u8 = undefined;
            const at = std.fmt.bufPrintSentinel(&group_buf, "pin.{d}", .{index}, 0) catch break;
            if (c.g_key_file_has_group(file, at.ptr) == 0) break;
            var pin: tools.Dropped = .{
                .id = 0,
                .lat = c.g_key_file_get_double(file, at.ptr, "lat", null),
                .lon = c.g_key_file_get_double(file, at.ptr, "lon", null),
                .saved = true,
            };
            if (!std.math.isFinite(pin.lat + pin.lon) or @abs(pin.lat) > 90 or @abs(pin.lon) > 180) continue;
            fill(file, at.ptr, "name", &pin.name);
            fill(file, at.ptr, "note", &pin.note);
            fill(file, at.ptr, "address", &pin.address);
            out[n] = pin;
            n += 1;
        }
        return out[0..n];
    }

    fn writePins(file: ?*c.GKeyFile, pins: []const tools.Dropped) void {
        var index: usize = 0;
        for (pins) |*pin| {
            if (!pin.saved) continue;
            var group_buf: [24]u8 = undefined;
            const at = std.fmt.bufPrintSentinel(&group_buf, "pin.{d}", .{index}, 0) catch break;
            index += 1;
            c.g_key_file_set_double(file, at.ptr, "lat", pin.lat);
            c.g_key_file_set_double(file, at.ptr, "lon", pin.lon);
            put(file, at.ptr, "name", pin.name.text());
            put(file, at.ptr, "note", pin.note.text());
            put(file, at.ptr, "address", pin.address.text());
        }
    }

    fn fill(file: ?*c.GKeyFile, group_name: [*:0]const u8, key: [*:0]const u8, into: anytype) void {
        const text = c.g_key_file_get_string(file, group_name, key, null);
        if (text == null) return;
        defer c.g_free(text);
        into.set(std.mem.span(text));
    }

    /// Saved places around the world and the recent searches: one group for
    /// the list, one group per place. Anything unreadable is skipped, not guessed.
    fn readBook(file: ?*c.GKeyFile) world.Book {
        var book: world.Book = .{};
        var index: usize = 0;
        while (index < world.max_recents) : (index += 1) {
            var key: [24]u8 = undefined;
            const name = std.fmt.bufPrintSentinel(&key, "recent{d}", .{index}, 0) catch break;
            if (c.g_key_file_has_key(file, book_group, name.ptr, null) == 0) break;
            var text: world.Text = .{};
            fill(file, book_group, name.ptr, &text);
            if (text.len != 0) book.recents.append(text) catch break;
        }
        index = 0;
        while (index < world.max_saved) : (index += 1) {
            var group_buf: [24]u8 = undefined;
            const at = std.fmt.bufPrintSentinel(&group_buf, "world.place.{d}", .{index}, 0) catch break;
            if (c.g_key_file_has_group(file, at.ptr) == 0) break;
            var place: world.Place = .{
                .lat = c.g_key_file_get_double(file, at.ptr, "lat", null),
                .lon = c.g_key_file_get_double(file, at.ptr, "lon", null),
                .level = @floatCast(c.g_key_file_get_double(file, at.ptr, "level", null)),
            };
            if (!std.math.isFinite(place.lat + place.lon) or @abs(place.lat) > 90 or @abs(place.lon) > 180) continue;
            if (!std.math.isFinite(place.level) or place.level < 2 or place.level > 19) place.level = 16;
            const osm = c.g_key_file_get_string(file, at.ptr, "osm", null);
            if (osm != null) {
                defer c.g_free(osm);
                const text = std.mem.span(osm);
                const kind: ?world.OsmType = if (text.len < 2) null else switch (text[0]) {
                    'n' => .node,
                    'w' => .way,
                    'r' => .relation,
                    else => null,
                };
                if (kind) |osm_type| if (std.fmt.parseInt(u64, text[1..], 10)) |id| {
                    place.osm = .{ .type = osm_type, .id = id };
                } else |_| {};
            }
            fill(file, at.ptr, "name", &place.name);
            fill(file, at.ptr, "kind", &place.kind);
            fill(file, at.ptr, "where", &place.where);
            fill(file, at.ptr, "address", &place.address);
            if (place.name.len == 0) continue;
            var entry: world.Saved = .{ .id = place.id(), .place = place };
            inline for (comptime std.meta.fieldNames(world.Facts)) |name| fill(file, at.ptr, "fact." ++ name, &@field(entry.facts, name));
            const twice = for (book.saved.slice()) |other| {
                if (other.id == entry.id) break true;
            } else false;
            if (!twice) book.saved.append(entry) catch break;
        }
        return book;
    }

    fn put(file: ?*c.GKeyFile, group_name: [*:0]const u8, key: [*:0]const u8, text: []const u8) void {
        var buf: [256]u8 = undefined;
        if (text.len == 0 or text.len >= buf.len) return;
        @memcpy(buf[0..text.len], text);
        buf[text.len] = 0;
        c.g_key_file_set_string(file, group_name, key, &buf);
    }

    fn writeBook(file: ?*c.GKeyFile, book: *const world.Book) void {
        for (book.recents.slice(), 0..) |text, index| {
            var key: [24]u8 = undefined;
            const name = std.fmt.bufPrintSentinel(&key, "recent{d}", .{index}, 0) catch break;
            put(file, book_group, name.ptr, text.text());
        }
        for (book.saved.slice(), 0..) |*entry, index| {
            var group_buf: [24]u8 = undefined;
            const at = std.fmt.bufPrintSentinel(&group_buf, "world.place.{d}", .{index}, 0) catch break;
            const place = &entry.place;
            c.g_key_file_set_double(file, at.ptr, "lat", place.lat);
            c.g_key_file_set_double(file, at.ptr, "lon", place.lon);
            c.g_key_file_set_double(file, at.ptr, "level", place.level);
            if (place.osm) |osm| {
                var buf: [32]u8 = undefined;
                put(file, at.ptr, "osm", std.fmt.bufPrint(&buf, "{c}{d}", .{ @tagName(osm.type)[0], osm.id }) catch "");
            }
            put(file, at.ptr, "name", place.name.text());
            put(file, at.ptr, "kind", place.kind.text());
            put(file, at.ptr, "where", place.where.text());
            put(file, at.ptr, "address", place.address.text());
            inline for (comptime std.meta.fieldNames(world.Facts)) |name| put(file, at.ptr, "fact." ++ name, @field(entry.facts, name).text());
        }
    }

    /// A named choice from the file, if it is there and still one this app knows.
    fn choice(comptime E: type, file: ?*c.GKeyFile, key: [*:0]const u8) ?E {
        const text = c.g_key_file_get_string(file, group, key, null);
        if (text == null) return null;
        defer c.g_free(text);
        return std.meta.stringToEnum(E, std.mem.span(text));
    }

    fn resolve(self: *Session, text: []const u8) ?mapdata.PlaceIndex {
        const map = self.app.map;
        if (mapdata.PlaceKey.parse(text)) |key| return map.find(key);
        // Sessions written before places had a kind stored a bare number, and every
        // place then was a café. Take the element with that number, cafés first.
        const id = std.fmt.parseInt(u64, text, 10) catch return null;
        var found: ?mapdata.PlaceIndex = null;
        for (map.places, 0..) |place, i| {
            if (place.key.id != id) continue;
            if (place.category == .coffee) return @intCast(i);
            if (found == null) found = @intCast(i);
        }
        return found;
    }

    /// What gets saved. The watch below reruns whenever any of it changes.
    const Snapshot = struct {
        saved: mapdata.PlaceSet,
        readout: bool,
        overview: bool,
        trip: bool,
        second_way: bool,
        camera: ?geo.Camera,
        theme: prefs.Theme,
        style: prefs.MapStyle,
        units: prefs.Units,
        wheel: prefs.Wheel,
        reduced_motion: bool,
        offline_only: bool,
        cache_mb: u32,
        sidebar: bool,
        regions: bool,
    };

    /// Starts watching. Call once the main pane exists.
    pub fn watch(self: *Session) !void {
        if (self.path == null) return;
        _ = try g.watch(self.app.owner, self, snapshot, changed, false);
        _ = try g.watch(self.app.owner, self, bookEdits, bookChanged, false);
    }

    /// The book is big and changes seldom, so it is watched apart from the
    /// camera: a pan does not copy it, and only its changes are counted.
    fn bookEdits(self: *Session) anyerror!u32 {
        var guard = try self.app.world.book.read();
        defer guard.deinit();
        var pins = try self.app.tools.pins.read();
        defer pins.deinit();
        self.book_edits +%= 1;
        return self.book_edits;
    }

    fn bookChanged(self: *Session, _: u32, _: ?u32) anyerror!void {
        if (self.timer == 0) self.timer = c.g_timeout_add(400, onTimer, self);
    }

    fn snapshot(self: *Session) anyerror!Snapshot {
        const app = self.app;
        return .{
            .saved = try app.saved.get(),
            .readout = try app.show_readout.get(),
            .overview = try app.show_overview.get(),
            .trip = try app.trips.show.get(),
            .second_way = try app.trips.use_alternate.get(),
            .camera = if (try app.panes[0].get()) |pane| try pane.camera.get() else null,
            .theme = try app.prefs.theme.get(),
            .style = try app.prefs.style.get(),
            .units = try app.prefs.units.get(),
            .wheel = try app.prefs.wheel.get(),
            .reduced_motion = try app.prefs.reduced_motion.get(),
            .offline_only = try app.prefs.offline_only.get(),
            .cache_mb = try app.prefs.cache_cap_mb.get(),
            .sidebar = try app.show_sidebar.get(),
            .regions = try app.show_regions.get(),
        };
    }

    /// Arms one short timer per burst of changes; a drag writes the file once, not per frame.
    fn changed(self: *Session, _: Snapshot, _: ?Snapshot) anyerror!void {
        if (self.timer == 0) self.timer = c.g_timeout_add(400, onTimer, self);
    }

    fn onTimer(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Session = @ptrCast(@alignCast(data.?));
        self.timer = 0;
        self.write();
        return 0;
    }

    fn write(self: *Session) void {
        const path = self.path orelse return;
        const app = self.app;
        const file = c.g_key_file_new();
        defer c.g_key_file_free(file);
        if (app.panes[0].getUntracked() catch null) |pane| {
            const cam = pane.camera.getUntracked() catch return;
            c.g_key_file_set_double(file, group, "x", cam.x);
            c.g_key_file_set_double(file, group, "y", cam.y);
            c.g_key_file_set_double(file, group, "zoom", cam.zoom);
        }
        c.g_key_file_set_boolean(file, group, "readout", @intFromBool(app.show_readout.getUntracked() catch true));
        c.g_key_file_set_boolean(file, group, "overview", @intFromBool(app.show_overview.getUntracked() catch true));
        c.g_key_file_set_boolean(file, group, "trip", @intFromBool(app.trips.show.getUntracked() catch false));
        c.g_key_file_set_boolean(file, group, "trip_second_way", @intFromBool(app.trips.use_alternate.getUntracked() catch false));
        const p = &app.prefs;
        c.g_key_file_set_string(file, group, "theme", @tagName(p.theme.getUntracked() catch .system));
        c.g_key_file_set_string(file, group, "map_style", @tagName(p.style.getUntracked() catch .explore));
        c.g_key_file_set_string(file, group, "units", @tagName(p.units.getUntracked() catch .km));
        c.g_key_file_set_string(file, group, "wheel", @tagName(p.wheel.getUntracked() catch .zoom));
        c.g_key_file_set_boolean(file, group, "reduced_motion", @intFromBool(p.reduced_motion.getUntracked() catch false));
        c.g_key_file_set_boolean(file, group, "offline_only", @intFromBool(p.offline_only.getUntracked() catch false));
        c.g_key_file_set_integer(file, group, "cache_mb", @intCast(p.cache_cap_mb.getUntracked() catch prefs.Prefs.default_cache_mb));
        c.g_key_file_set_boolean(file, group, "sidebar", @intFromBool(app.show_sidebar.getUntracked() catch true));
        c.g_key_file_set_boolean(file, group, "regions", @intFromBool(app.show_regions.getUntracked() catch false));
        const saved = app.saved.getUntracked() catch return;
        var buf: [mapdata.max_places * 22 + 1025]u8 = undefined;
        var len: usize = 0;
        for (app.map.places, 0..) |place, i| {
            if (!saved.isSet(i)) continue;
            len += (place.key.write(buf[len..]) catch break).len;
            buf[len] = ',';
            len += 1;
        }
        @memcpy(buf[len..][0..self.elsewhere_len], self.elsewhere[0..self.elsewhere_len]);
        len += self.elsewhere_len;
        buf[len] = 0;
        c.g_key_file_set_string(file, group, "saved", &buf);
        {
            var guard = app.world.book.readUntracked() catch return;
            defer guard.deinit();
            writeBook(file, guard.value);
        }
        {
            var guard = app.tools.pins.readUntracked() catch return;
            defer guard.deinit();
            writePins(file, guard.value.list.slice());
        }

        const dir = c.g_path_get_dirname(path);
        defer c.g_free(dir);
        _ = c.g_mkdir_with_parents(dir, 0o700);
        var err: [*c]c.GError = null;
        if (c.g_key_file_save_to_file(file, path, &err) == 0) {
            std.log.warn("could not save the session: {s}", .{err.*.message});
            c.g_error_free(err);
            return;
        }
        self.writes += 1;
    }
};

const geo = @import("geo.zig");
const prefs = @import("prefs.zig");
