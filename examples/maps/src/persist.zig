//! Remembers saved places, the main camera and the panel switches between runs.
//!
//! An effect notices changes and arms one short timer; the timer writes the file.
//! `ZKIT_MAPS_STATE=<path>` moves the file; `ZKIT_MAPS_STATE=none` turns this off.
//!
//! Every pin and every saved place of the world has its own number, written
//! with it (`id=`) beside the next number to give (`pin_next`, `place_next`).
//! A number is given once and never again, so what points at a pin or a save
//! (its card now; a guide, Home or Work later) finds the same one after a
//! restart, whatever else was removed meanwhile. The number is the app's own:
//! it is not the place's number at OpenStreetMap, which a save may gain later.
//!
//! A file from before these numbers (no `data=` line) is read as it is and its
//! pins and saves numbered in file order. Before such a file is first written
//! over, it is copied, byte for byte, to `<file>.pre-w4.bak`. If the copy
//! cannot be made the file is left alone for the whole run.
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
    /// The file on disk is from before the numbers and no copy of it could be
    /// made: nothing is written over it.
    locked: bool = false,

    const group = "maps";
    /// What `data=` says in a file this version wrote.
    pub const data_version = 2;
    pub const backup_suffix = ".pre-w4.bak";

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
        {
            var bytes: [*c]u8 = null;
            var len: c.gsize = 0;
            // No file yet: a first run, with nothing to keep safe.
            if (c.g_file_get_contents(path, &bytes, &len, null) == 0) return camera;
            defer c.g_free(bytes);
            const loaded = c.g_key_file_load_from_data(file, bytes, len, c.G_KEY_FILE_NONE, null) != 0;
            const version = if (loaded) c.g_key_file_get_integer(file, group, "data", null) else 0;
            // Older than the numbers, or unreadable: kept aside before anything is written over it.
            if (version < data_version) self.locked = !keepAside(path, bytes[0..len]);
            if (self.locked and !@import("builtin").is_test) std.log.warn("the session file is from an older version and could not be copied aside; it will not be changed", .{});
            if (!loaded) return camera;
        }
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
        try self.app.tools.restore(readPins(file));
        return camera;
    }

    /// Copies the file as it is to `<path>.pre-w4.bak`, once. A copy already
    /// there is the older original and is never replaced. False if there is no copy.
    fn keepAside(path: [*:0]const u8, bytes: []const u8) bool {
        const aside = c.g_strconcat(path, backup_suffix, @as(?*anyopaque, null));
        defer c.g_free(aside);
        if (c.g_file_test(aside, c.G_FILE_TEST_IS_REGULAR) != 0) return true;
        return c.g_file_set_contents(aside, bytes.ptr, @intCast(bytes.len), null) != 0;
    }

    const book_group = "world";

    /// A number read from the file: a whole number above zero, or 0 for "none there".
    fn number(file: ?*c.GKeyFile, group_name: [*:0]const u8, key: [*:0]const u8) u32 {
        const raw = c.g_key_file_get_uint64(file, group_name, key, null);
        return if (raw == 0 or raw >= std.math.maxInt(u32)) 0 else @intCast(raw);
    }

    /// Saved pins: one group each. A pin that was not saved is not written.
    /// Each comes back with the number it was written with. A pin from before
    /// the numbers, or whose number is unusable, gets a new one, in file order.
    fn readPins(file: ?*c.GKeyFile) tools.Pins {
        var book: tools.Pins = .{};
        var highest: u32 = 0;
        var index: usize = 0;
        while (index < tools.max_pins) : (index += 1) {
            var group_buf: [24]u8 = undefined;
            const at = std.fmt.bufPrintSentinel(&group_buf, "pin.{d}", .{index}, 0) catch break;
            if (c.g_key_file_has_group(file, at.ptr) == 0) break;
            var pin: tools.Dropped = .{
                .id = number(file, at.ptr, "id"),
                .lat = c.g_key_file_get_double(file, at.ptr, "lat", null),
                .lon = c.g_key_file_get_double(file, at.ptr, "lon", null),
                .saved = true,
            };
            if (!std.math.isFinite(pin.lat + pin.lon) or @abs(pin.lat) > 90 or @abs(pin.lon) > 180) continue;
            fill(file, at.ptr, "name", &pin.name);
            fill(file, at.ptr, "note", &pin.note);
            fill(file, at.ptr, "address", &pin.address);
            // The same number twice names nobody: the later one is numbered afresh.
            for (book.list.slice()) |other| {
                if (other.id == pin.id) pin.id = 0;
            }
            highest = @max(highest, pin.id);
            book.list.append(pin) catch break;
        }
        book.next_id = @max(number(file, group, "pin_next"), highest + 1);
        for (book.list.items()) |*pin| {
            if (pin.id != 0) continue;
            pin.id = book.next_id;
            book.next_id += 1;
        }
        return book;
    }

    fn writePins(file: ?*c.GKeyFile, book: *const tools.Pins) void {
        // Counts the pins not kept as well: their numbers are spent too.
        c.g_key_file_set_uint64(file, group, "pin_next", book.next_id);
        var index: usize = 0;
        for (book.list.slice()) |*pin| {
            if (!pin.saved) continue;
            var group_buf: [24]u8 = undefined;
            const at = std.fmt.bufPrintSentinel(&group_buf, "pin.{d}", .{index}, 0) catch break;
            index += 1;
            c.g_key_file_set_uint64(file, at.ptr, "id", pin.id);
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
        var highest: u32 = 0;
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
            var entry: world.Saved = .{ .id = number(file, at.ptr, "id"), .place = place };
            inline for (comptime std.meta.fieldNames(world.Facts)) |name| fill(file, at.ptr, "fact." ++ name, &@field(entry.facts, name));
            const twice = for (book.saved.slice()) |other| {
                if (other.place.id() == entry.place.id()) break true;
            } else false;
            if (twice) continue;
            for (book.saved.slice()) |other| {
                if (other.id == entry.id) entry.id = 0;
            }
            highest = @max(highest, entry.id);
            book.saved.append(entry) catch break;
        }
        book.next_id = @max(number(file, book_group, "place_next"), highest + 1);
        for (book.saved.items()) |*entry| {
            if (entry.id == 0) entry.id = book.take();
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
        c.g_key_file_set_uint64(file, book_group, "place_next", book.next_id);
        for (book.recents.slice(), 0..) |text, index| {
            var key: [24]u8 = undefined;
            const name = std.fmt.bufPrintSentinel(&key, "recent{d}", .{index}, 0) catch break;
            put(file, book_group, name.ptr, text.text());
        }
        for (book.saved.slice(), 0..) |*entry, index| {
            var group_buf: [24]u8 = undefined;
            const at = std.fmt.bufPrintSentinel(&group_buf, "world.place.{d}", .{index}, 0) catch break;
            const place = &entry.place;
            c.g_key_file_set_uint64(file, at.ptr, "id", entry.id);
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
        if (self.locked) return;
        const app = self.app;
        const file = c.g_key_file_new();
        defer c.g_key_file_free(file);
        c.g_key_file_set_integer(file, group, "data", data_version);
        if (app.panes[0].getUntracked() catch null) |pane| {
            const cam = pane.camera.getUntracked() catch return;
            c.g_key_file_set_double(file, group, "x", cam.x);
            c.g_key_file_set_double(file, group, "y", cam.y);
            c.g_key_file_set_double(file, group, "zoom", cam.zoom);
        }
        c.g_key_file_set_boolean(file, group, "readout", @intFromBool(app.show_readout.getUntracked() catch true));
        c.g_key_file_set_boolean(file, group, "overview", @intFromBool(app.show_overview.getUntracked() catch true));
        c.g_key_file_set_boolean(file, group, "trip", @intFromBool(app.trips.show.getUntracked() catch false));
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
            writePins(file, guard.value);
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

const t = std.testing;

/// A session file as the version before the numbers wrote it: no `data=`, no `id=`, no counters.
const old_file =
    \\[maps]
    \\x=100.5
    \\y=200.25
    \\zoom=3
    \\theme=dark
    \\units=mi
    \\trip_way=2673857346399564995
    \\saved=
    \\
    \\[world]
    \\recent0=eiffel
    \\
    \\[world.place.0]
    \\lat=48.85837
    \\lon=2.294481
    \\level=16
    \\osm=w5013364
    \\name=Eiffel Tower
    \\kind=Attraction
    \\where=Paris, France
    \\fact.hours=09:30-23:45
    \\
    \\[world.place.1]
    \\lat=35.6586
    \\lon=139.7454
    \\level=16
    \\name=35.65860, 139.74540
    \\kind=Coordinates
    \\
    \\[pin.0]
    \\lat=45.5231
    \\lon=-122.6765
    \\name=Bike rack
    \\note=by the door
    \\
    \\[pin.1]
    \\lat=48.8606
    \\lon=2.3376
    \\name=東京 مرحبا
    \\address=Rue de Rivoli
    \\
;

fn keyFile(text: []const u8) ?*c.GKeyFile {
    const file = c.g_key_file_new();
    _ = c.g_key_file_load_from_data(file, text.ptr, text.len, c.G_KEY_FILE_NONE, null);
    return file;
}

test "a file from before the numbers opens whole: every pin and save, numbered in file order, the same each time" {
    const file = keyFile(old_file);
    defer c.g_key_file_free(file);
    for (0..2) |_| {
        const pins = Session.readPins(file);
        try t.expectEqual(2, pins.list.len);
        try t.expectEqual(1, pins.list.slice()[0].id);
        try t.expectEqual(2, pins.list.slice()[1].id);
        try t.expectEqual(3, pins.next_id);
        try t.expectEqualStrings("Bike rack", pins.list.slice()[0].name.text());
        try t.expectEqualStrings("by the door", pins.list.slice()[0].note.text());
        try t.expectEqual(45.5231, pins.list.slice()[0].lat);
        try t.expectEqualStrings("東京 مرحبا", pins.list.slice()[1].name.text());
        try t.expectEqualStrings("Rue de Rivoli", pins.list.slice()[1].address.text());
        try t.expect(pins.list.slice()[0].saved and pins.list.slice()[1].saved);
        const book = Session.readBook(file);
        try t.expectEqual(2, book.saved.len);
        try t.expectEqual(1, book.saved.slice()[0].id);
        try t.expectEqual(2, book.saved.slice()[1].id);
        try t.expectEqual(3, book.next_id);
        try t.expectEqualStrings("Eiffel Tower", book.saved.slice()[0].place.name.text());
        try t.expectEqual(world.OsmType.way, book.saved.slice()[0].place.osm.?.type);
        try t.expectEqual(5013364, book.saved.slice()[0].place.osm.?.id);
        try t.expectEqualStrings("09:30-23:45", book.saved.slice()[0].facts.hours.text());
        try t.expect(book.saved.slice()[1].place.osm == null);
        try t.expectEqual(1, book.recents.len);
    }
}

test "drop three pins, take the first away, keep the other two: after a restart each is still itself, and the spent number is not given again" {
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const kit = &r.app.tools;
    const a = (try kit.drop(.{ .lat = 45.52, .lon = -122.68 })).?;
    const b = (try kit.drop(.{ .lat = 48.86, .lon = 2.34 })).?;
    const cc = (try kit.drop(.{ .lat = 35.68, .lon = 139.77 })).?;
    try kit.rename(b, "B");
    try kit.rename(cc, "C");
    try kit.setSaved(b, true);
    try kit.setSaved(cc, true);
    try kit.remove(a);
    // One never kept at all spends a number too.
    const d = (try kit.drop(.{ .lat = 1, .lon = 1 })).?;

    const file = c.g_key_file_new();
    defer c.g_key_file_free(file);
    Session.writePins(file, &try kit.pins.getUntracked());
    var len: c.gsize = 0;
    const text = c.g_key_file_to_data(file, &len, null);
    defer c.g_free(text);

    // The next run: another app, the same file.
    var next: world.TestRig = undefined;
    try next.start();
    defer next.stop() catch unreachable;
    const again = keyFile(text[0..len]);
    defer c.g_key_file_free(again);
    try next.app.tools.restore(Session.readPins(again));
    const back = try next.app.tools.pins.getUntracked();
    try t.expectEqual(2, back.list.len);
    try t.expectEqualStrings("B", (try next.app.tools.pinById(b)).?.name.text());
    try t.expectEqualStrings("C", (try next.app.tools.pinById(cc)).?.name.text());
    try t.expectEqual(48.86, (try next.app.tools.pinById(b)).?.lat);
    try t.expect(try next.app.tools.pinById(a) == null);
    try t.expect(try next.app.tools.pinById(d) == null);
    // A new pin is nobody that ever was.
    const fresh = (try next.app.tools.drop(.{ .lat = 2, .lon = 2 })).?;
    try t.expect(fresh > d);
}

test "saves of the world keep their numbers through a restart, and a number taken out is not given again" {
    var book: world.Book = .{};
    for ([_][]const u8{ "One", "Two", "Three" }, 0..) |name, i| {
        var place: world.Place = .{ .lat = 10 + @as(f64, @floatFromInt(i)), .lon = 20, .osm = .{ .type = .node, .id = 100 + i } };
        place.name.set(name);
        try book.saved.append(.{ .id = book.take(), .place = place });
    }
    _ = try book.saved.orderedRemove(0);
    const file = c.g_key_file_new();
    defer c.g_key_file_free(file);
    Session.writeBook(file, &book);
    const back = Session.readBook(file);
    try t.expectEqual(2, back.saved.len);
    try t.expectEqual(2, back.saved.slice()[0].id);
    try t.expectEqualStrings("Two", back.saved.slice()[0].place.name.text());
    try t.expectEqual(3, back.saved.slice()[1].id);
    try t.expectEqual(4, back.next_id);
    // A file someone edited so two saves claim one number: the first keeps it, the second gets a new one.
    c.g_key_file_set_uint64(file, "world.place.1", "id", 2);
    const mended = Session.readBook(file);
    try t.expectEqual(2, mended.saved.slice()[0].id);
    try t.expectEqual(4, mended.saved.slice()[1].id);
    try t.expectEqual(5, mended.next_id);
}

test "an old session file is copied aside, byte for byte, before it is first written over; the copy is never replaced" {
    var dir_err: [*c]c.GError = null;
    const dir = c.g_dir_make_tmp("zkit-maps-test-XXXXXX", &dir_err) orelse return error.SkipZigTest;
    defer c.g_free(dir);
    const path = c.g_build_filename(dir, "session.ini", @as(?*anyopaque, null));
    defer c.g_free(path);
    const aside = c.g_strconcat(path, Session.backup_suffix, @as(?*anyopaque, null));
    defer c.g_free(aside);
    defer {
        gone(path);
        gone(aside);
        gone(dir);
    }
    try t.expect(c.g_file_set_contents(path, old_file.ptr, old_file.len, null) != 0);

    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(path) };
    defer session.deinit();
    _ = try session.restore();
    try t.expect(!session.locked);
    try t.expectEqual(2, (try r.app.tools.pins.getUntracked()).list.len);
    try t.expectEqual(2, (try r.app.world.book.getUntracked()).saved.len);
    // Reading alone changes nothing on disk but for the copy.
    try expectFile(path, old_file);
    try expectFile(aside, old_file);

    session.write();
    try t.expectEqual(1, session.writes);
    try expectFile(aside, old_file);
    // The new file says what it is and holds everything the old one did, now numbered.
    const now = c.g_key_file_new();
    defer c.g_key_file_free(now);
    try t.expect(c.g_key_file_load_from_file(now, path, c.G_KEY_FILE_NONE, null) != 0);
    try t.expectEqual(Session.data_version, c.g_key_file_get_integer(now, "maps", "data", null));
    const pins = Session.readPins(now);
    try t.expectEqual(2, pins.list.len);
    try t.expectEqual(2, pins.list.slice()[1].id);
    try t.expectEqualStrings("東京 مرحبا", pins.list.slice()[1].name.text());
    try t.expectEqual(2, Session.readBook(now).saved.len);

    // The next run finds a file of this version: the first copy stays as it was.
    var later: Session = .{ .app = &r.app, .path = c.g_strdup(path) };
    defer later.deinit();
    _ = try later.restore();
    later.write();
    try expectFile(aside, old_file);

    // An old version runs once more and writes its own kind of file. The copy kept is still the first.
    const other = "[maps]\nzoom=5\n";
    try t.expect(c.g_file_set_contents(path, other.ptr, other.len, null) != 0);
    var third: Session = .{ .app = &r.app, .path = c.g_strdup(path) };
    defer third.deinit();
    _ = try third.restore();
    try t.expect(!third.locked);
    try expectFile(aside, old_file);
}

test "when an old file cannot be copied aside, nothing is written over it" {
    var dir_err: [*c]c.GError = null;
    const dir = c.g_dir_make_tmp("zkit-maps-test-XXXXXX", &dir_err) orelse return error.SkipZigTest;
    defer c.g_free(dir);
    const path = c.g_build_filename(dir, "session.ini", @as(?*anyopaque, null));
    defer c.g_free(path);
    const aside = c.g_strconcat(path, Session.backup_suffix, @as(?*anyopaque, null));
    defer c.g_free(aside);
    defer {
        gone(aside);
        gone(path);
        gone(dir);
    }
    try t.expect(c.g_file_set_contents(path, old_file.ptr, old_file.len, null) != 0);
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    // Where the copy would go there is a folder, so no copy can be made.
    try t.expectEqual(0, c.g_mkdir_with_parents(aside, 0o700));
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(path) };
    defer session.deinit();
    _ = try session.restore();
    try t.expect(session.locked);
    // What was read is still shown; only the writing back is held.
    try t.expectEqual(2, (try r.app.tools.pins.getUntracked()).list.len);
    session.write();
    try t.expectEqual(0, session.writes);
    try expectFile(path, old_file);
}

fn gone(path: [*:0]const u8) void {
    const file = c.g_file_new_for_path(path);
    defer c.g_object_unref(file);
    _ = c.g_file_delete(file, null, null);
}

fn expectFile(path: [*:0]const u8, want: []const u8) !void {
    var bytes: [*c]u8 = null;
    var len: c.gsize = 0;
    try t.expect(c.g_file_get_contents(path, &bytes, &len, null) != 0);
    defer c.g_free(bytes);
    try t.expectEqualStrings(want, bytes[0..len]);
}
