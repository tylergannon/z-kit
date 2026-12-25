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
//! One rule decides whether the file may be written this run. It may only if
//! all of what is in it was read and understood. So nothing is written, for
//! the whole run, when the file
//!
//! - is there but cannot be opened (only a file that is not there is a first run);
//! - is not a key file, or holds a pin or a save that cannot be taken whole
//!   (a coordinate missing or not a number, a gap in the list, more entries
//!   than fit, text longer than fits, a number given twice);
//! - says `data=` something this version does not write;
//! - is from before the numbers (no `data=` line) and no whole copy of it
//!   could be put beside it first;
//! - was changed by somebody else since this run read or wrote it.
//!
//! The window then says so (`App.saving`), and the file stays as it was, byte
//! for byte. What could be read of a damaged file is still shown.
//!
//! A file from before the numbers is read as it is and its pins and saves are
//! numbered in file order. Before it is first written over it is copied, byte
//! for byte, to `<file>.pre-w4.bak`, and the copy is read back to see that it
//! is whole. A copy already there is never replaced: if it is not this very
//! file, the new copy goes beside it as `.pre-w4.bak.1`, `.2`...
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const state = @import("../state.zig");
const mapdata = @import("../portland/mapdata.zig");
const world = @import("../places/world.zig");
const tools = @import("../points/tools.zig");
const guides = @import("../guides/guides.zig");

pub const Session = struct {
    app: *state.App,
    path: ?[*:0]u8,
    timer: c.guint = 0,
    writes: u32 = 0,
    /// Hears every change to what the user keeps, at once, so a save made in
    /// the very turn the app closes is still written.
    edits: ?g.ImmediateEffect = null,
    view: ?g.Effect = null,
    /// Saved places this map file does not contain, kept word for word so a
    /// smaller or older map never erases them from the session file.
    elsewhere: [1024]u8 = undefined,
    elsewhere_len: usize = 0,
    /// The file as this run last read or wrote it; null while there is none.
    /// A file that is no longer this was changed by somebody else.
    on_disk: ?Mark = null,

    const Mark = [std.crypto.hash.sha2.Sha256.digest_length]u8;

    const group = "maps";
    /// What `data=` says in a file this version wrote. 2 was the first with
    /// numbers; 3 adds guides, Home and Work, and places kept without a star.
    /// A 2 is read as it is: it is a 3 with none of those in it.
    pub const data_version = 3;
    const oldest_understood = 2;
    pub const backup_suffix = ".pre-w4.bak";
    /// No number of a pin or a save is ever this large.
    const id_limit = 1 << 31;

    pub fn init(app: *state.App) Session {
        const override = c.g_getenv("ZKIT_MAPS_STATE");
        const path: ?[*:0]u8 = if (override != null)
            (if (std.mem.eql(u8, std.mem.span(override), "none")) null else c.g_strdup(override))
        else
            c.g_build_filename(c.g_get_user_state_dir(), "z-kit-maps", "session.ini", @as(?*anyopaque, null));
        return .{ .app = app, .path = path };
    }

    pub fn deinit(self: *Session) void {
        if (self.edits) |listener| listener.deinit();
        if (self.view) |listener| listener.deinit();
        self.edits = null;
        self.view = null;
        if (self.timer != 0) {
            _ = c.g_source_remove(self.timer);
            self.timer = 0;
            self.write();
        }
        if (self.app.session_file == @as(?[*:0]const u8, self.path)) self.app.session_file = null;
        if (self.path) |path| c.g_free(path);
        self.path = null;
    }

    /// True while this run writes nothing over the file.
    pub fn locked(self: *const Session) bool {
        return (self.app.saving.getUntracked() catch return true).locks();
    }

    /// From here on this run writes nothing. The window says why.
    fn lock(self: *Session, why: state.Saving) void {
        self.app.saving.set(why) catch {};
        if (!@import("builtin").is_test) std.log.warn("the session file is left as it is and nothing will be saved ({t})", .{why});
    }

    /// The file could not be taken in at all: nothing of it is shown, nothing
    /// is written, and nothing is fetched until the user says so, since the
    /// file may have said Offline Only.
    fn refuse(self: *Session, why: state.Saving) !geo.Camera {
        self.lock(why);
        try self.staysOffline();
        return state.App.home;
    }

    fn staysOffline(self: *Session) !void {
        try self.app.prefs.offline_only.set(true);
        self.app.offline_forced = true;
    }

    /// Remembers what the file holds now: all that is kept at this moment.
    fn noteFile(self: *Session) void {
        const app = self.app;
        app.in_file.set(.{
            .pins = app.tools.pins.field(.next_id).getUntracked() catch return,
            .places = app.world.book.field(.next_id).getUntracked() catch return,
            .saved = app.browse.saved.getUntracked() catch return,
        }) catch {};
    }

    fn mark(bytes: []const u8) Mark {
        var out: Mark = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &out, .{});
        return out;
    }

    /// Reads the last session into the app's signals. Where the main map should open.
    pub fn restore(self: *Session) !geo.Camera {
        var camera = state.App.home;
        const path = self.path orelse return camera;
        self.app.session_file = path;
        var bytes: [*c]u8 = null;
        var len: c.gsize = 0;
        var read_err: [*c]c.GError = null;
        if (c.g_file_get_contents(path, &bytes, &len, &read_err) == 0) {
            defer c.g_error_free(read_err);
            // No file, and no name pointing nowhere: a first run, with nothing to keep safe.
            const absent = c.g_error_matches(read_err, c.g_file_error_quark(), c.G_FILE_ERROR_NOENT) != 0 and
                c.g_file_test(path, c.G_FILE_TEST_IS_SYMLINK) == 0;
            if (absent) return camera;
            return self.refuse(.unreadable);
        }
        defer c.g_free(bytes);
        const text: []const u8 = bytes[0..len];
        self.on_disk = mark(text);
        const file = c.g_key_file_new();
        defer c.g_key_file_free(file);
        if (c.g_key_file_load_from_data(file, text.ptr, text.len, c.G_KEY_FILE_NONE, null) == 0) return self.refuse(.damaged);

        var check: Check = .{ .file = file };
        if (check.has(group, "data")) {
            const version = check.whole(group, "data") orelse return self.refuse(.damaged);
            if (version > data_version) return self.refuse(.newer);
            if (version < oldest_understood) return self.refuse(.damaged);
            check.current = true;
            check.guided = version >= 3;
            // This version ends every line it writes: a last line without its end was cut short.
            if (text.len == 0 or text[text.len - 1] != '\n') check.bad = true;
        }
        check.groups();

        if (check.has(group, "zoom") or check.has(group, "x") or check.has(group, "y")) {
            const x = check.real(group, "x");
            const y = check.real(group, "y");
            const zoom = check.real(group, "zoom");
            // Where the map stood is not something the user keeps: a view that
            // is not whole, or out of the world, opens at home.
            if (x != null and y != null and zoom != null) {
                camera = .{ .x = @floatCast(x.?), .y = @floatCast(y.?), .zoom = @floatCast(zoom.?) };
                if (std.math.isFinite(camera.x + camera.y + camera.zoom)) camera = self.app.map.world.limit(camera, .{});
                if (!std.math.isFinite(camera.x + camera.y + camera.zoom)) camera = state.App.home;
            }
        }
        if (check.flag(group, "readout")) |v| try self.app.show_readout.set(v);
        if (check.flag(group, "overview")) |v| try self.app.show_overview.set(v);
        if (check.flag(group, "trip")) |v| try self.app.trips.show.set(v);
        const p = &self.app.prefs;
        if (check.choice(prefs.Theme, "theme")) |v| try p.theme.set(v);
        if (check.choice(prefs.MapStyle, "map_style")) |v| try p.style.set(v);
        if (check.choice(prefs.Units, "units")) |v| try p.units.set(v);
        if (check.choice(prefs.Wheel, "wheel")) |v| try p.wheel.set(v);
        if (check.flag(group, "reduced_motion")) |v| try p.reduced_motion.set(v);
        const offline = check.flag(group, "offline_only");
        if (offline) |v| try p.offline_only.set(v);
        if (check.has(group, "cache_mb")) {
            // Outside what this version allows is brought inside; not a number is not understood.
            if (check.whole(group, "cache_mb")) |mb| try p.setCacheCap(@min(mb, prefs.Prefs.max_cache_mb));
        }
        if (check.flag(group, "sidebar")) |v| try self.app.show_sidebar.set(v);
        if (check.flag(group, "regions")) |v| try self.app.show_regions.set(v);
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
                } else {
                    // More places of other maps than can be carried along: writing would drop them.
                    check.bad = true;
                }
            }
            try self.app.browse.saved.set(set);
        } else if (check.has(group, "saved")) check.bad = true;
        {
            const book = bookFrom(&check);
            const pins = pinsFrom(&check);
            const lib = guidesFrom(&check, &pins, &book);
            try self.app.world.book.patch(book);
            try self.app.tools.restore(pins);
            try self.app.guides.restore(lib);
        }
        // What was read is what the file holds, whether or not this run goes on to write.
        self.noteFile();

        if (check.bad) {
            self.lock(.damaged);
            // The one switch that must not fall back to "fetch": not read, it is taken as on.
            if (offline == null) try self.staysOffline();
        } else if (!check.current) {
            // Older than the numbers and understood: kept aside before anything is written over it.
            if (!keepAside(path, text)) self.lock(.no_copy);
        }
        return camera;
    }

    /// Reads the file's values and remembers whether any was not understood.
    /// A key that is not there is no fault: older versions wrote fewer.
    const Check = struct {
        file: ?*c.GKeyFile,
        /// The file says it is of this version, so it must be all this version writes and no more.
        current: bool = false,
        /// The file is of the version that writes guides, so it says how many there are.
        guided: bool = false,
        bad: bool = false,
        pin_groups: usize = 0,
        place_groups: usize = 0,
        guide_groups: usize = 0,

        /// A check of a file already open, which says for itself which version wrote it.
        fn of(file: ?*c.GKeyFile) Check {
            const version = c.g_key_file_get_integer(file, group, "data", null);
            return .{ .file = file, .current = version >= oldest_understood and version <= data_version, .guided = version == data_version };
        }

        fn has(check: *const Check, at: [*:0]const u8, key: [*:0]const u8) bool {
            return c.g_key_file_has_key(check.file, at, key, null) != 0;
        }

        fn real(check: *Check, at: [*:0]const u8, key: [*:0]const u8) ?f64 {
            if (!check.has(at, key)) return null;
            var err: [*c]c.GError = null;
            const value = c.g_key_file_get_double(check.file, at, key, &err);
            if (err != null) {
                c.g_error_free(err);
                check.bad = true;
                return null;
            }
            return value;
        }

        fn flag(check: *Check, at: [*:0]const u8, key: [*:0]const u8) ?bool {
            if (!check.has(at, key)) return null;
            var err: [*c]c.GError = null;
            const value = c.g_key_file_get_boolean(check.file, at, key, &err);
            if (err != null) {
                c.g_error_free(err);
                check.bad = true;
                return null;
            }
            return value != 0;
        }

        /// A whole number written in plain digits. Anything else there is not understood.
        fn whole(check: *Check, at: [*:0]const u8, key: [*:0]const u8) ?u32 {
            if (!check.has(at, key)) return null;
            const raw = c.g_key_file_get_value(check.file, at, key, null);
            if (raw == null) {
                check.bad = true;
                return null;
            }
            defer c.g_free(raw);
            return std.fmt.parseInt(u32, std.mem.span(raw), 10) catch {
                check.bad = true;
                return null;
            };
        }

        /// A number of a pin or a save: there, above zero, and never as large as the limit.
        fn id(check: *Check, at: [*:0]const u8, key: [*:0]const u8) u32 {
            const value = check.whole(at, key) orelse 0;
            if (value == 0 or value >= id_limit) {
                check.bad = true;
                return 0;
            }
            return value;
        }

        /// A named choice, if it is there. A name this version does not know is not understood.
        fn choice(check: *Check, comptime E: type, key: [*:0]const u8) ?E {
            if (!check.has(group, key)) return null;
            const found = c.g_key_file_get_string(check.file, group, key, null);
            if (found != null) {
                defer c.g_free(found);
                if (std.meta.stringToEnum(E, std.mem.span(found))) |value| return value;
            }
            check.bad = true;
            return null;
        }

        /// Words, if they are there. Words that do not fit whole are not cut: they are not understood.
        fn words(check: *Check, at: [*:0]const u8, key: [*:0]const u8, into: anytype) void {
            if (!check.has(at, key)) return;
            const found = c.g_key_file_get_string(check.file, at, key, null);
            if (found == null) {
                check.bad = true;
                return;
            }
            defer c.g_free(found);
            const all = std.mem.span(found);
            if (all.len > into.bytes.len) check.bad = true;
            into.set(all);
        }

        /// Which entry a group is: `pin.3` is 3. Written any other way than this version writes it, null.
        fn entry(name: []const u8, comptime prefix: []const u8) ?usize {
            if (!std.mem.startsWith(u8, name, prefix)) return null;
            const digits = name[prefix.len..];
            if (digits.len == 0 or (digits.len > 1 and digits[0] == '0')) return null;
            for (digits) |d| if (!std.ascii.isDigit(d)) return null;
            return std.fmt.parseInt(usize, digits, 10) catch null;
        }

        /// Goes over every group: the pins and the saves must be numbered
        /// 0, 1, 2... with none left out and none past what fits, since they
        /// are read in that order up to the first one missing. A file of this
        /// version must hold nothing else than this version writes.
        fn groups(check: *Check) void {
            var count: c.gsize = 0;
            const names = c.g_key_file_get_groups(check.file, &count);
            defer c.g_strfreev(names);
            var pins: std.bit_set.IntegerBitSet(tools.max_pins) = .empty;
            var places: std.bit_set.IntegerBitSet(world.max_saved) = .empty;
            var lists: std.bit_set.IntegerBitSet(guides.max_guides) = .empty;
            for (names[0..count]) |raw| {
                const name = std.mem.span(raw);
                const kind: Kind = if (std.mem.eql(u8, name, group))
                    .maps
                else if (std.mem.eql(u8, name, book_group))
                    .book
                else if (std.mem.startsWith(u8, name, "pin.")) pin: {
                    const index = entry(name, "pin.") orelse std.math.maxInt(usize);
                    if (index < tools.max_pins) pins.set(index) else check.bad = true;
                    break :pin .pin;
                } else if (std.mem.startsWith(u8, name, "world.place.")) place: {
                    const index = entry(name, "world.place.") orelse std.math.maxInt(usize);
                    if (index < world.max_saved) places.set(index) else check.bad = true;
                    break :place .place;
                } else if (std.mem.eql(u8, name, guides_group))
                    .guides
                else if (std.mem.startsWith(u8, name, "guide.")) guide: {
                    const index = entry(name, "guide.") orelse std.math.maxInt(usize);
                    if (index < guides.max_guides) lists.set(index) else check.bad = true;
                    break :guide .guide;
                } else .other;
                if (!check.current) continue;
                if (kind == .other) {
                    check.bad = true;
                    continue;
                }
                var key_count: c.gsize = 0;
                const keys = c.g_key_file_get_keys(check.file, raw, &key_count, null);
                if (keys == null) continue;
                defer c.g_strfreev(keys);
                for (keys[0..key_count]) |key| {
                    if (!kind.writes(std.mem.span(key))) check.bad = true;
                }
            }
            check.pin_groups = pins.count();
            check.place_groups = places.count();
            check.guide_groups = lists.count();
            if (lists.findLastSet()) |last| if (last + 1 != check.guide_groups) {
                check.bad = true;
            };
            // None left out: the highest is the count less one.
            if (pins.findLastSet()) |last| if (last + 1 != check.pin_groups) {
                check.bad = true;
            };
            if (places.findLastSet()) |last| if (last + 1 != check.place_groups) {
                check.bad = true;
            };
        }

        const Kind = enum {
            maps,
            book,
            pin,
            place,
            guides,
            guide,
            other,

            /// Whether this version writes such a key in such a group.
            fn writes(kind: Kind, key: []const u8) bool {
                const names: []const []const u8 = switch (kind) {
                    .maps => &.{ "data", "x", "y", "zoom", "readout", "overview", "trip", "theme", "map_style", "units", "wheel", "reduced_motion", "offline_only", "cache_mb", "sidebar", "regions", "saved", "pin_next", "pins" },
                    .book => {
                        if (entry(key, "recent")) |index| return index < world.max_recents;
                        return std.mem.eql(u8, key, "place_next") or std.mem.eql(u8, key, "places");
                    },
                    .pin => &.{ "id", "lat", "lon", "name", "note", "address", "brought" },
                    .place => {
                        inline for (comptime std.meta.fieldNames(world.Facts)) |name| {
                            if (std.mem.eql(u8, key, "fact." ++ name)) return true;
                        }
                        for ([_][]const u8{ "id", "lat", "lon", "level", "osm", "name", "kind", "where", "address", "star" }) |name| {
                            if (std.mem.eql(u8, key, name)) return true;
                        }
                        return false;
                    },
                    .guides => &.{ "next", "count", "home", "work" },
                    .guide => {
                        // entry.<n>.id, entry.<n>.ref, entry.<n>.note
                        if (std.mem.startsWith(u8, key, "entry.")) {
                            const rest = key["entry.".len..];
                            const dot = std.mem.indexOfScalar(u8, rest, '.') orelse return false;
                            const index = entry(rest[0..dot], "") orelse return false;
                            if (index >= guides.max_entries) return false;
                            const what = rest[dot + 1 ..];
                            return std.mem.eql(u8, what, "id") or std.mem.eql(u8, what, "ref") or std.mem.eql(u8, what, "note");
                        }
                        for ([_][]const u8{ "id", "name", "symbol", "colour", "entry_next", "entries" }) |name| {
                            if (std.mem.eql(u8, key, name)) return true;
                        }
                        return false;
                    },
                    .other => return false,
                };
                for (names) |name| {
                    if (std.mem.eql(u8, key, name)) return true;
                }
                return false;
            }
        };

        /// A spot on the earth, both halves there and real. Never half a spot, never zero for a half not read.
        fn spot(check: *Check, at: [*:0]const u8) ?[2]f64 {
            const lat = check.real(at, "lat");
            const lon = check.real(at, "lon");
            if (lat != null and lon != null and std.math.isFinite(lat.? + lon.?) and @abs(lat.?) <= 90 and @abs(lon.?) <= 180) return .{ lat.?, lon.? };
            check.bad = true;
            return null;
        }

        /// The next number to give, which a file of this version always says
        /// and which is above every number in use.
        fn next(check: *Check, at: [*:0]const u8, key: [*:0]const u8, highest: u32) u32 {
            if (!check.current) return highest + 1;
            const value = check.id(at, key);
            if (value <= highest) check.bad = true;
            return @max(value, highest + 1);
        }

        /// How many there were when the file was written, where it says so:
        /// fewer now means the end of the file is gone.
        fn counted(check: *Check, at: [*:0]const u8, key: [*:0]const u8, found: usize) void {
            if (!check.current) return;
            if (check.whole(at, key)) |said| {
                if (said != found) check.bad = true;
            }
        }
    };

    /// A file's pins as they would be restored, for the tests.
    fn readPins(file: ?*c.GKeyFile) tools.Pins {
        var check = Check.of(file);
        return pinsFrom(&check);
    }

    fn readBook(file: ?*c.GKeyFile) world.Book {
        var check = Check.of(file);
        return bookFrom(&check);
    }

    /// Sees to it that a whole copy of the file as it is lies beside it: at
    /// `<path>.pre-w4.bak`, or, when another file already has that name, at
    /// `.pre-w4.bak.1`, `.2` and so on. A file already there is never replaced.
    /// True only once a copy has been read back and is these very bytes.
    fn keepAside(path: [*:0]const u8, bytes: []const u8) bool {
        var n: u32 = 0;
        while (n < 32) : (n += 1) {
            var tail: [24]u8 = undefined;
            const suffix = if (n == 0) backup_suffix else std.fmt.bufPrintSentinel(&tail, backup_suffix ++ ".{d}", .{n}, 0) catch return false;
            const aside = c.g_strconcat(path, suffix.ptr, @as(?*anyopaque, null));
            defer c.g_free(aside);
            // Somebody's copy already. This file's own, if it is the same; otherwise it keeps its name.
            if (same(aside, bytes)) return true;
            if (c.g_file_test(aside, c.G_FILE_TEST_EXISTS) != 0 or c.g_file_test(aside, c.G_FILE_TEST_IS_SYMLINK) != 0) {
                if (c.g_file_test(aside, c.G_FILE_TEST_IS_REGULAR) != 0 and c.g_file_test(aside, c.G_FILE_TEST_IS_SYMLINK) == 0) continue;
                // Not a file at all where the copy would go: nothing here is moved out of the way.
                return false;
            }
            return publish(aside, bytes);
        }
        return false;
    }

    /// Whether a plain file is there and is these very bytes.
    fn same(path: [*:0]const u8, bytes: []const u8) bool {
        if (c.g_file_test(path, c.G_FILE_TEST_IS_REGULAR) == 0 or c.g_file_test(path, c.G_FILE_TEST_IS_SYMLINK) != 0) return false;
        var found: [*c]u8 = null;
        var len: c.gsize = 0;
        if (c.g_file_get_contents(path, &found, &len, null) == 0) return false;
        defer c.g_free(found);
        return std.mem.eql(u8, found[0..len], bytes);
    }

    /// Puts the copy under its name whole or not at all, and never over a
    /// file that got that name meanwhile: it is written under a name of its
    /// own first and then given the second name, which fails if the name is
    /// taken. Whoever got there first wins; the copy counts if it is these bytes.
    fn publish(aside: [*:0]const u8, bytes: []const u8) bool {
        const unique = c.g_uuid_string_random();
        defer c.g_free(unique);
        const temp = c.g_strconcat(aside, ".", unique, @as(?*anyopaque, null));
        defer c.g_free(temp);
        if (c.g_file_set_contents_full(temp, bytes.ptr, @intCast(bytes.len), c.G_FILE_SET_CONTENTS_CONSISTENT | c.G_FILE_SET_CONTENTS_DURABLE, 0o600, null) == 0) return false;
        defer _ = std.c.unlink(temp);
        _ = std.c.link(temp, aside);
        return same(aside, bytes);
    }

    const book_group = "world";

    /// Saved pins: one group each. A pin that was not saved is not written.
    /// Each comes back with the number it was written with; a pin from before
    /// the numbers gets one in file order. A pin that cannot be taken whole
    /// is left out here and the file is marked as not understood.
    fn pinsFrom(check: *Check) tools.Pins {
        const file = check.file;
        var book: tools.Pins = .{};
        var highest: u32 = 0;
        var index: usize = 0;
        while (index < tools.max_pins) : (index += 1) {
            var group_buf: [24]u8 = undefined;
            const at = std.fmt.bufPrintSentinel(&group_buf, "pin.{d}", .{index}, 0) catch break;
            if (c.g_key_file_has_group(file, at.ptr) == 0) break;
            const where = check.spot(at.ptr) orelse continue;
            var pin: tools.Dropped = .{ .id = 0, .lat = where[0], .lon = where[1], .saved = true };
            if (check.current) pin.id = check.id(at.ptr, "id");
            check.words(at.ptr, "name", &pin.name);
            check.words(at.ptr, "note", &pin.note);
            check.words(at.ptr, "address", &pin.address);
            if (check.flag(at.ptr, "brought")) |brought| pin.brought = brought;
            // The same number twice names nobody.
            for (book.list.slice()) |other| {
                if (pin.id != 0 and other.id == pin.id) {
                    check.bad = true;
                    pin.id = 0;
                }
            }
            highest = @max(highest, pin.id);
            book.list.append(pin) catch {
                check.bad = true;
                break;
            };
        }
        check.counted(group, "pins", index);
        book.next_id = check.next(group, "pin_next", highest);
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
            if (pin.brought) c.g_key_file_set_boolean(file, at.ptr, "brought", 1);
        }
        // Said near the top of the file, so a file that lost its end is known for one.
        c.g_key_file_set_uint64(file, group, "pins", index);
    }

    /// Saved places around the world and the recent searches: one group for
    /// the list, one group per place. A save that cannot be taken whole is
    /// left out here, never guessed, and the file is marked as not understood.
    fn bookFrom(check: *Check) world.Book {
        const file = check.file;
        var book: world.Book = .{};
        var highest: u32 = 0;
        var index: usize = 0;
        while (index < world.max_recents) : (index += 1) {
            var key: [24]u8 = undefined;
            const name = std.fmt.bufPrintSentinel(&key, "recent{d}", .{index}, 0) catch break;
            var text: world.Text = .{};
            check.words(book_group, name.ptr, &text);
            if (text.len != 0) book.recents.append(text) catch break;
        }
        index = 0;
        while (index < world.max_saved) : (index += 1) {
            var group_buf: [24]u8 = undefined;
            const at = std.fmt.bufPrintSentinel(&group_buf, "world.place.{d}", .{index}, 0) catch break;
            if (c.g_key_file_has_group(file, at.ptr) == 0) break;
            const where = check.spot(at.ptr) orelse continue;
            var place: world.Place = .{ .lat = where[0], .lon = where[1], .level = 16 };
            // How close the map goes to it. One out of range, or none, is the usual closeness.
            if (check.real(at.ptr, "level")) |level| {
                if (std.math.isFinite(level) and level >= 2 and level <= 19) place.level = @floatCast(level);
            }
            if (check.has(at.ptr, "osm")) osm: {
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
                    if (kind) |osm_type| if (std.fmt.parseInt(u64, text[1..], 10)) |osm_id| {
                        place.osm = .{ .type = osm_type, .id = osm_id };
                        break :osm;
                    } else |_| {};
                }
                // Which place of OpenStreetMap this is cannot be read: without it this is another save.
                check.bad = true;
            }
            check.words(at.ptr, "name", &place.name);
            check.words(at.ptr, "kind", &place.kind);
            check.words(at.ptr, "where", &place.where);
            check.words(at.ptr, "address", &place.address);
            var entry: world.Saved = .{ .id = 0, .place = place };
            if (check.current) entry.id = check.id(at.ptr, "id");
            // Kept for a guide, Home or Work only. Not said, it has its star, as every save once had.
            if (check.flag(at.ptr, "star")) |starred| entry.starred = starred;
            inline for (comptime std.meta.fieldNames(world.Facts)) |name| check.words(at.ptr, "fact." ++ name, &@field(entry.facts, name));
            // One place saved twice is not something any version writes.
            const twice = for (book.saved.slice()) |other| {
                if (other.place.id() == entry.place.id()) break true;
            } else false;
            if (twice) {
                check.bad = true;
                continue;
            }
            for (book.saved.slice()) |other| {
                if (entry.id != 0 and other.id == entry.id) {
                    check.bad = true;
                    entry.id = 0;
                }
            }
            highest = @max(highest, entry.id);
            book.saved.append(entry) catch {
                check.bad = true;
                break;
            };
        }
        check.counted(book_group, "places", index);
        book.next_id = check.next(book_group, "place_next", highest);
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
        c.g_key_file_set_uint64(file, book_group, "places", book.saved.len);
        var recent: usize = 0;
        for (book.recents.slice()) |text| {
            if (text.len == 0) continue;
            var key: [24]u8 = undefined;
            const name = std.fmt.bufPrintSentinel(&key, "recent{d}", .{recent}, 0) catch break;
            recent += 1;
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
            if (!entry.starred) c.g_key_file_set_boolean(file, at.ptr, "star", 0);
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

    const guides_group = "guides";

    /// "p3" is pin 3, "s5" is kept place 5.
    fn refFrom(text: []const u8) ?guides.Ref {
        if (text.len < 2) return null;
        const kind: guides.Ref.Kind = switch (text[0]) {
            'p' => .pin,
            's' => .save,
            else => return null,
        };
        for (text[1..]) |d| if (!std.ascii.isDigit(d)) return null;
        const id = std.fmt.parseInt(u32, text[1..], 10) catch return null;
        return if (id == 0 or id >= id_limit) null else .{ .kind = kind, .id = id };
    }

    fn refText(buf: []u8, ref: guides.Ref) [:0]const u8 {
        return std.fmt.bufPrintSentinel(buf, "{c}{d}", .{ @as(u8, if (ref.kind == .pin) 'p' else 's'), ref.id }, 0) catch unreachable;
    }

    /// What a `ref=`, `home=` or `work=` points at, if it is there and points
    /// at a pin or a place this very file holds. One that points at nothing
    /// is not understood: writing would lose where it was meant to point.
    fn refAt(check: *Check, at: [*:0]const u8, key: [*:0]const u8, pins: *const tools.Pins, book: *const world.Book) ?guides.Ref {
        if (!check.has(at, key)) return null;
        const raw = c.g_key_file_get_string(check.file, at, key, null);
        if (raw != null) {
            defer c.g_free(raw);
            if (refFrom(std.mem.span(raw))) |ref| {
                const found = switch (ref.kind) {
                    .pin => for (pins.list.slice()) |pin| {
                        if (pin.id == ref.id) break true;
                    } else false,
                    .save => for (book.saved.slice()) |save| {
                        if (save.id == ref.id) break true;
                    } else false,
                };
                if (found) return ref;
            }
        }
        check.bad = true;
        return null;
    }

    /// Guides, Home and Work: one group for the whole, one per guide with its
    /// entries inside. An entry that cannot be taken whole is left out here
    /// and the file is marked as not understood.
    fn guidesFrom(check: *Check, pins: *const tools.Pins, book: *const world.Book) guides.Library {
        const file = check.file;
        var lib: guides.Library = .{};
        lib.home = refAt(check, guides_group, "home", pins, book);
        lib.work = refAt(check, guides_group, "work", pins, book);
        var highest: u32 = 0;
        var index: usize = 0;
        while (index < guides.max_guides) : (index += 1) {
            var group_buf: [24]u8 = undefined;
            const at = std.fmt.bufPrintSentinel(&group_buf, "guide.{d}", .{index}, 0) catch break;
            if (c.g_key_file_has_group(file, at.ptr) == 0) break;
            var guide: guides.Guide = .{ .id = check.id(at.ptr, "id") };
            for (lib.list.slice()) |other| {
                if (guide.id != 0 and other.id == guide.id) guide.id = 0;
            }
            if (guide.id == 0) {
                // Which guide this is cannot be known.
                check.bad = true;
                continue;
            }
            check.words(at.ptr, "name", &guide.name);
            if (guide.name.len == 0) check.bad = true;
            if (check.whole(at.ptr, "symbol")) |n| {
                if (n < guides.symbols.len) guide.symbol = @intCast(n) else check.bad = true;
            }
            if (check.whole(at.ptr, "colour")) |n| {
                if (n < guides.colours.len) guide.colour = @intCast(n) else check.bad = true;
            }
            var top: u32 = 0;
            var i: usize = 0;
            while (i < guides.max_entries) : (i += 1) {
                var key_buf: [40]u8 = undefined;
                const id_key = std.fmt.bufPrintSentinel(&key_buf, "entry.{d}.id", .{i}, 0) catch break;
                if (!check.has(at.ptr, id_key.ptr)) break;
                var one: guides.Entry = .{ .id = check.id(at.ptr, id_key.ptr), .ref = undefined };
                var ref_buf: [40]u8 = undefined;
                const ref_key = std.fmt.bufPrintSentinel(&ref_buf, "entry.{d}.ref", .{i}, 0) catch break;
                const ref = refAt(check, at.ptr, ref_key.ptr, pins, book) orelse {
                    check.bad = true;
                    continue;
                };
                one.ref = ref;
                var note_buf: [40]u8 = undefined;
                const note_key = std.fmt.bufPrintSentinel(&note_buf, "entry.{d}.note", .{i}, 0) catch break;
                check.words(at.ptr, note_key.ptr, &one.note);
                // The same number twice, or the same place twice in one guide, is nothing this version writes.
                const twice = one.id == 0 or guide.has(ref) != null or for (guide.entries.slice()) |other| {
                    if (other.id == one.id) break true;
                } else false;
                if (twice) {
                    check.bad = true;
                    continue;
                }
                top = @max(top, one.id);
                guide.entries.append(one) catch {
                    check.bad = true;
                    break;
                };
            }
            // Nothing of an entry beyond those read: a stray note or a slot after a gap
            // is something of the user's that writing the file again would erase.
            {
                var key_count: c.gsize = 0;
                const keys = c.g_key_file_get_keys(file, at.ptr, &key_count, null);
                if (keys != null) {
                    defer c.g_strfreev(keys);
                    for (keys[0..key_count]) |key| {
                        const name = std.mem.span(key);
                        if (!std.mem.startsWith(u8, name, "entry.")) continue;
                        const rest = name["entry.".len..];
                        const dot = std.mem.indexOfScalar(u8, rest, '.') orelse continue;
                        const slot = Check.entry(rest[0..dot], "") orelse std.math.maxInt(usize);
                        if (slot >= i) check.bad = true;
                    }
                }
            }
            // How many it had when written, so entries lost off the end are known to be lost.
            if (check.whole(at.ptr, "entries")) |said| {
                if (said != i) check.bad = true;
            } else check.bad = true;
            const next_entry = check.id(at.ptr, "entry_next");
            if (next_entry <= top) check.bad = true;
            guide.next_entry = @max(next_entry, top + 1);
            highest = @max(highest, guide.id);
            lib.list.append(guide) catch {
                check.bad = true;
                break;
            };
        }
        if (check.guided) {
            if (check.whole(guides_group, "count")) |said| {
                if (said != index) check.bad = true;
            } else check.bad = true;
            const next = check.id(guides_group, "next");
            if (next <= highest) check.bad = true;
            lib.next_id = @max(next, highest + 1);
        } else {
            // A file from before guides has none, and says nothing of them.
            if (index != 0 or lib.home != null or lib.work != null or c.g_key_file_has_group(file, guides_group) != 0) check.bad = true;
        }
        // A pin something points at is a saved pin; the file holds no other kind.
        return lib;
    }

    fn writeGuides(file: ?*c.GKeyFile, lib: *const guides.Library) void {
        var buf: [16]u8 = undefined;
        c.g_key_file_set_uint64(file, guides_group, "next", lib.next_id);
        c.g_key_file_set_uint64(file, guides_group, "count", lib.list.len);
        if (lib.home) |ref| c.g_key_file_set_string(file, guides_group, "home", refText(&buf, ref).ptr);
        if (lib.work) |ref| c.g_key_file_set_string(file, guides_group, "work", refText(&buf, ref).ptr);
        for (lib.list.slice(), 0..) |*guide, index| {
            var group_buf: [24]u8 = undefined;
            const at = std.fmt.bufPrintSentinel(&group_buf, "guide.{d}", .{index}, 0) catch break;
            c.g_key_file_set_uint64(file, at.ptr, "id", guide.id);
            put(file, at.ptr, "name", guide.name.text());
            c.g_key_file_set_uint64(file, at.ptr, "symbol", guide.symbol);
            c.g_key_file_set_uint64(file, at.ptr, "colour", guide.colour);
            c.g_key_file_set_uint64(file, at.ptr, "entry_next", guide.next_entry);
            c.g_key_file_set_uint64(file, at.ptr, "entries", guide.entries.len);
            for (guide.entries.slice(), 0..) |*one, i| {
                var key: [40]u8 = undefined;
                c.g_key_file_set_uint64(file, at.ptr, (std.fmt.bufPrintSentinel(&key, "entry.{d}.id", .{i}, 0) catch break).ptr, one.id);
                c.g_key_file_set_string(file, at.ptr, (std.fmt.bufPrintSentinel(&key, "entry.{d}.ref", .{i}, 0) catch break).ptr, refText(&buf, one.ref).ptr);
                put(file, at.ptr, (std.fmt.bufPrintSentinel(&key, "entry.{d}.note", .{i}, 0) catch break).ptr, one.note.text());
            }
        }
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

    /// Starts watching. Call once the main pane exists.
    pub fn watch(self: *Session) !void {
        if (self.path == null) return;
        self.view = try g.watch(self.app.owner, self, viewed, moved, false);
        self.edits = try g.ImmediateEffect.new(self.app.owner, self, edited);
    }

    /// Everything the user keeps or sets. It changes seldom, so it is heard at
    /// once and nothing of it is copied: a change only arms the timer. Heard
    /// in the same turn, a save made just before the window closes is written
    /// by `deinit`, which a watch waiting for the next turn would miss.
    fn edited(self: *Session) anyerror!void {
        const app = self.app;
        _ = try app.browse.saved.get();
        {
            var guard = try app.world.book.read();
            guard.deinit();
            var pins = try app.tools.pins.read();
            pins.deinit();
            var lib = try app.guides.store.read();
            lib.deinit();
        }
        _ = try app.show_readout.get();
        _ = try app.show_overview.get();
        _ = try app.trips.show.get();
        _ = try app.prefs.theme.get();
        _ = try app.prefs.style.get();
        _ = try app.prefs.units.get();
        _ = try app.prefs.wheel.get();
        _ = try app.prefs.reduced_motion.get();
        _ = try app.prefs.offline_only.get();
        _ = try app.prefs.cache_cap_mb.get();
        _ = try app.show_sidebar.get();
        _ = try app.show_regions.get();
        // The first run only learns what to hear.
        if (self.edits != null) self.arm();
    }

    /// Where the map stands changes every frame of a drag, so it waits for the turn's end.
    fn viewed(self: *Session) anyerror!?geo.Camera {
        return if (try self.app.panes[0].get()) |pane| try pane.camera.get() else null;
    }

    fn moved(self: *Session, _: ?geo.Camera, _: ??geo.Camera) anyerror!void {
        self.arm();
    }

    /// Arms one short timer per burst of changes; a drag writes the file once, not per frame.
    fn arm(self: *Session) void {
        if (self.timer == 0) self.timer = c.g_timeout_add(400, onTimer, self);
    }

    fn onTimer(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Session = @ptrCast(@alignCast(data.?));
        self.timer = 0;
        self.write();
        return 0;
    }

    /// Whether the file is still what this run last read or wrote.
    fn untouched(self: *const Session, path: [*:0]const u8) bool {
        var bytes: [*c]u8 = null;
        var len: c.gsize = 0;
        var err: [*c]c.GError = null;
        if (c.g_file_get_contents(path, &bytes, &len, &err) == 0) {
            defer c.g_error_free(err);
            const absent = c.g_error_matches(err, c.g_file_error_quark(), c.G_FILE_ERROR_NOENT) != 0 and
                c.g_file_test(path, c.G_FILE_TEST_IS_SYMLINK) == 0;
            return absent and self.on_disk == null;
        }
        defer c.g_free(bytes);
        const was = self.on_disk orelse return false;
        return std.mem.eql(u8, &mark(bytes[0..len]), &was);
    }

    fn write(self: *Session) void {
        const path = self.path orelse return;
        if (self.locked()) return;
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
        const saved = app.browse.saved.getUntracked() catch return;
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
        {
            var guard = app.guides.store.readUntracked() catch return;
            defer guard.deinit();
            writeGuides(file, guard.value);
        }

        // Another window of this app, or anybody, wrote the file since: what
        // they wrote is newer than what this run read, and is not written over.
        if (!self.untouched(path)) return self.lock(.changed_elsewhere);

        var size: c.gsize = 0;
        const data = c.g_key_file_to_data(file, &size, null);
        defer c.g_free(data);
        const dir = c.g_path_get_dirname(path);
        defer c.g_free(dir);
        _ = c.g_mkdir_with_parents(dir, 0o700);
        var err: [*c]c.GError = null;
        // Written beside the file and then put in its place, so the file is the old one or the new one, never part of either.
        if (c.g_file_set_contents(path, data, @intCast(size), &err) == 0) {
            if (!@import("builtin").is_test) std.log.warn("could not save the session: {s}", .{err.*.message});
            c.g_error_free(err);
            // Not a lock: the next change tries again, and the window says this one did not arrive.
            app.saving.set(.not_written) catch {};
            return;
        }
        self.on_disk = mark(data[0..size]);
        self.writes += 1;
        self.noteFile();
        if ((app.saving.getUntracked() catch .fine) == .not_written) app.saving.set(.fine) catch {};
    }
};

const geo = @import("../geo.zig");
const prefs = @import("../prefs.zig");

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
    // One that came with a guide says so in the file, and only that one.
    {
        var book = try kit.pins.getUntracked();
        for (book.list.items()) |*pin| {
            if (pin.id == cc) pin.brought = true;
        }
        try kit.pins.patch(book);
    }

    const file = c.g_key_file_new();
    defer c.g_key_file_free(file);
    Session.writePins(file, &try kit.pins.getUntracked());
    c.g_key_file_set_integer(file, "maps", "data", Session.data_version);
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
    try t.expect(!(try next.app.tools.pinById(b)).?.brought);
    try t.expect((try next.app.tools.pinById(cc)).?.brought);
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
    c.g_key_file_set_integer(file, "maps", "data", Session.data_version);
    const back = Session.readBook(file);
    try t.expectEqual(2, back.saved.len);
    try t.expectEqual(2, back.saved.slice()[0].id);
    try t.expectEqualStrings("Two", back.saved.slice()[0].place.name.text());
    try t.expectEqual(3, back.saved.slice()[1].id);
    try t.expectEqual(4, back.next_id);
    var whole = Session.Check.of(file);
    _ = Session.bookFrom(&whole);
    try t.expect(!whole.bad);
    // A file someone edited so two saves claim one number: which is which cannot be known.
    c.g_key_file_set_uint64(file, "world.place.1", "id", 2);
    var twice = Session.Check.of(file);
    _ = Session.bookFrom(&twice);
    try t.expect(twice.bad);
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
    try t.expect(!session.locked());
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
    try t.expect(!third.locked());
    try expectFile(aside, old_file);
    // That later file is kept too, under a name of its own.
    const second = c.g_strconcat(path, Session.backup_suffix ++ ".1", @as(?*anyopaque, null));
    defer c.g_free(second);
    defer gone(second);
    try expectFile(second, other);
}

test "a copy that is there but is not this file does not count: the file gets a whole copy of its own" {
    var dir_err: [*c]c.GError = null;
    const dir = c.g_dir_make_tmp("zkit-maps-test-XXXXXX", &dir_err) orelse return error.SkipZigTest;
    defer c.g_free(dir);
    const path = c.g_build_filename(dir, "session.ini", @as(?*anyopaque, null));
    defer c.g_free(path);
    const aside = c.g_strconcat(path, Session.backup_suffix, @as(?*anyopaque, null));
    defer c.g_free(aside);
    const second = c.g_strconcat(path, Session.backup_suffix ++ ".1", @as(?*anyopaque, null));
    defer c.g_free(second);
    defer {
        gone(second);
        gone(aside);
        gone(path);
        gone(dir);
    }
    try t.expect(c.g_file_set_contents(path, old_file.ptr, old_file.len, null) != 0);
    // An empty file where the copy would go, as a full disk once left it.
    try t.expect(c.g_file_set_contents(aside, "", 0, null) != 0);
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(path) };
    defer session.deinit();
    _ = try session.restore();
    try t.expect(!session.locked());
    try expectFile(aside, "");
    try expectFile(second, old_file);
    session.write();
    try t.expectEqual(1, session.writes);
    try expectFile(second, old_file);
}

test "a session file that is there but cannot be read is no first run: nothing is written over it" {
    var dir_err: [*c]c.GError = null;
    const dir = c.g_dir_make_tmp("zkit-maps-test-XXXXXX", &dir_err) orelse return error.SkipZigTest;
    defer c.g_free(dir);
    const path = c.g_build_filename(dir, "session.ini", @as(?*anyopaque, null));
    defer c.g_free(path);
    defer {
        _ = std.c.chmod(path, 0o600);
        gone(path);
        gone(dir);
    }
    try t.expect(c.g_file_set_contents(path, old_file.ptr, old_file.len, null) != 0);
    try t.expectEqual(0, std.c.chmod(path, 0));
    // Whoever may read everything (root) cannot make this happen.
    if (c.g_file_test(path, c.G_FILE_TEST_EXISTS) != 0 and Session.same(path, old_file)) return error.SkipZigTest;
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(path) };
    defer session.deinit();
    _ = try session.restore();
    try t.expect(session.locked());
    session.write();
    try t.expectEqual(0, session.writes);
    try t.expectEqual(0, std.c.chmod(path, 0o600));
    try expectFile(path, old_file);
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
    try t.expect(session.locked());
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

/// A folder of its own with a session file in it, and nothing left behind.
const Tmp = struct {
    dir: [*:0]u8,
    path: [*:0]u8,

    fn make(bytes: ?[]const u8) !Tmp {
        const dir = c.g_dir_make_tmp("zkit-maps-test-XXXXXX", null) orelse return error.SkipZigTest;
        const tmp: Tmp = .{ .dir = dir, .path = c.g_build_filename(dir, "session.ini", @as(?*anyopaque, null)) };
        if (bytes) |text| try t.expect(c.g_file_set_contents(tmp.path, text.ptr, @intCast(text.len), null) != 0);
        return tmp;
    }

    fn beside(tmp: Tmp, comptime suffix: [:0]const u8) [*:0]u8 {
        return c.g_strconcat(tmp.path, suffix.ptr, @as(?*anyopaque, null));
    }

    fn done(tmp: Tmp) void {
        _ = std.c.chmod(tmp.dir, 0o700);
        _ = std.c.chmod(tmp.path, 0o600);
        const names = c.g_dir_open(tmp.dir, 0, null);
        if (names != null) {
            while (c.g_dir_read_name(names)) |name| {
                const full = c.g_build_filename(tmp.dir, name, @as(?*anyopaque, null));
                defer c.g_free(full);
                gone(full);
            }
            c.g_dir_close(names);
        }
        gone(tmp.dir);
        c.g_free(tmp.path);
        c.g_free(tmp.dir);
    }

    /// How many things are in the folder.
    fn count(tmp: Tmp) usize {
        const names = c.g_dir_open(tmp.dir, 0, null) orelse return 0;
        defer c.g_dir_close(names);
        var n: usize = 0;
        while (c.g_dir_read_name(names) != null) n += 1;
        return n;
    }
};

/// A file of this version with two pins and one save, as this version writes it.
const new_file =
    \\[maps]
    \\data=2
    \\offline_only=false
    \\saved=
    \\pin_next=6
    \\pins=2
    \\
    \\[world]
    \\place_next=3
    \\places=1
    \\
    \\[world.place.0]
    \\id=2
    \\lat=48.85837
    \\lon=2.294481
    \\level=16
    \\osm=w5013364
    \\name=Eiffel Tower
    \\
    \\[pin.0]
    \\id=3
    \\lat=45.5231
    \\lon=-122.6765
    \\name=Bike rack
    \\
    \\[pin.1]
    \\id=5
    \\lat=48.8606
    \\lon=2.3376
    \\name=Louvre
    \\
;

/// A word said over and over.
inline fn times(comptime word: []const u8, comptime n: usize) *const [word.len * n]u8 {
    return comptime said: {
        @setEvalBranchQuota(100000);
        var out: [word.len * n]u8 = undefined;
        for (0..n) |i| @memcpy(out[i * word.len ..][0..word.len], word);
        const whole = out;
        break :said &whole;
    };
}

/// `text` with the first `old` replaced by `new`.
fn swapped(buf: []u8, text: []const u8, old: []const u8, new: []const u8) []const u8 {
    const at = std.mem.indexOf(u8, text, old) orelse unreachable;
    return std.fmt.bufPrint(buf, "{s}{s}{s}", .{ text[0..at], new, text[at + old.len ..] }) catch unreachable;
}

/// Opens a file that must not be understood: the app runs on, something is
/// changed and saved, and the file is the very same afterwards with nothing put beside it.
fn expectLeftAlone(bytes: []const u8, why: state.Saving) !void {
    const tmp = try Tmp.make(bytes);
    defer tmp.done();
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
    defer session.deinit();
    _ = try session.restore();
    try session.watch();
    try t.expectEqual(why, try r.app.saving.getUntracked());
    try t.expect(session.locked());
    try r.app.show_sidebar.set(!try r.app.show_sidebar.getUntracked());
    const pin = (try r.app.tools.drop(.{ .lat = 1, .lon = 2 })).?;
    try r.app.tools.setSaved(pin, true);
    try r.host.settle();
    session.write();
    session.deinit();
    try t.expectEqual(0, session.writes);
    try expectFile(tmp.path, bytes);
    try t.expectEqual(1, tmp.count());
}

test "a file that cannot be understood whole is never written over, and nothing is put beside it" {
    var buf: [2048]u8 = undefined;
    // Cut off in the middle of a line.
    try expectLeftAlone("[maps]\noffline_only=true\n[pin.0", .damaged);
    try expectLeftAlone("not a session file at all", .damaged);
    // An old file whose pin lost half of where it is.
    try expectLeftAlone("[maps]\noffline_only=true\n[pin.0]\nlat=47.1\n", .damaged);
    try expectLeftAlone("[pin.0]\nlat=47.1\nlon=east\n", .damaged);
    try expectLeftAlone("[pin.0]\nlat=97.1\nlon=6\n", .damaged);
    try expectLeftAlone("[world.place.0]\nlon=6\nname=Somewhere\n", .damaged);
    // One left out: the ones after it would never be read.
    try expectLeftAlone("[pin.1]\nlat=48.88\nlon=2.2\nname=Paris\n", .damaged);
    try expectLeftAlone("[pin.0]\nlat=1\nlon=2\n[pin.2]\nlat=48.88\nlon=2.2\n", .damaged);
    try expectLeftAlone("[world.place.1]\nlat=48.88\nlon=2.2\nname=Paris\n", .damaged);
    // More than fit, and names no version writes.
    try expectLeftAlone("[pin.64]\nlat=48.88\nlon=2.2\n", .damaged);
    try expectLeftAlone("[pin.01]\nlat=48.88\nlon=2.2\n", .damaged);
    try expectLeftAlone("[world.place.x]\nlat=48.88\nlon=2.2\n", .damaged);
    // Words that would have to be cut to fit.
    try expectLeftAlone("[pin.0]\nlat=1\nlon=2\nname=" ++ times("n", 81) ++ "\n", .damaged);
    // The same place saved twice; a place of OpenStreetMap that cannot be told.
    try expectLeftAlone("[world.place.0]\nlat=1\nlon=2\nosm=w7\nname=A\n[world.place.1]\nlat=1\nlon=2\nosm=w7\nname=A\n", .damaged);
    try expectLeftAlone("[world.place.0]\nlat=1\nlon=2\nosm=q7\nname=A\n", .damaged);
    // Settings that say something no version says.
    try expectLeftAlone("[maps]\noffline_only=perhaps\n", .damaged);
    try expectLeftAlone("[maps]\ntheme=plaid\n", .damaged);
    try expectLeftAlone("[maps]\ncache_mb=lots\n", .damaged);
    try expectLeftAlone("[maps]\nx=1\ny=2\nzoom=near\n", .damaged);
    try expectLeftAlone("[maps]\nsaved=" ++ times("n123456789,", 100) ++ "\n", .damaged);
    // Which version wrote it.
    try expectLeftAlone("[maps]\ndata=4\noffline_only=true\n[favorites]\ncustom=123\n", .newer);
    try expectLeftAlone("[maps]\ndata=oops\noffline_only=true\n", .damaged);
    try expectLeftAlone("[maps]\ndata=1\n", .damaged);
    try expectLeftAlone("[maps]\ndata=-2\n", .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "data=2\n", "data=1\n"), .damaged);
    // A file of this version must be all that this version writes.
    try expectLeftAlone("[maps]\ndata=2\npin_next=11\n[world]\nplace_next=1\n[pin.1]\nid=10\nlat=48.88\nlon=2.2\nname=Paris\n", .damaged);
    try expectLeftAlone("[maps]\ndata=2\npin_next=3\n[world]\nplace_next=1\n[pin.0]\nid=2\nlat=bad\nlon=6\nname=Station\n", .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "id=5\n", ""), .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "id=5\n", "id=3\n"), .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "id=5\n", "id=0\n"), .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "id=5\n", "id=five\n"), .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "id=5\n", "id=4294967295\n"), .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "pin_next=6\n", "pin_next=5\n"), .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "pin_next=6\n", ""), .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "pin_next=6\n", "pin_next=4294967295\n"), .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "place_next=3\n", "place_next=2\n"), .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "id=2\n", ""), .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "saved=\n", "saved=\nfuture_thing=1\n"), .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "name=Louvre\n", "name=Louvre\ncolour=red\n"), .damaged);
    try expectLeftAlone(swapped(&buf, new_file, "[world]\n", "[guides]\nfirst=1\n\n[world]\n"), .damaged);
    // Its end is gone: in the middle of the last line, or cleanly after the first pin.
    try expectLeftAlone(new_file[0 .. new_file.len - 1], .damaged);
    try expectLeftAlone(new_file[0..std.mem.indexOf(u8, new_file, "[pin.1]").?], .damaged);
    try expectLeftAlone(new_file[0..std.mem.indexOf(u8, new_file, "[world.place.0]").?], .damaged);
}

/// Opens a file that is in order, as it is or as an older version left it:
/// it is understood, written, and what was written is understood again and holds the same.
fn expectOpens(bytes: []const u8, pins: usize, saves: usize) !void {
    const tmp = try Tmp.make(bytes);
    defer tmp.done();
    for (0..3) |_| {
        var r: world.TestRig = undefined;
        try r.start();
        defer r.stop() catch unreachable;
        var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
        defer session.deinit();
        _ = try session.restore();
        try t.expectEqual(.fine, try r.app.saving.getUntracked());
        try t.expect(!r.app.offline_forced);
        try t.expectEqual(pins, (try r.app.tools.pins.getUntracked()).list.len);
        try t.expectEqual(saves, (try r.app.world.book.getUntracked()).saved.len);
        session.write();
        try t.expectEqual(1, session.writes);
    }
}

test "a file in order opens and is written: an empty one, a sparse one, each older kind, and this version's own" {
    try expectOpens("", 0, 0);
    try expectOpens("\n", 0, 0);
    try expectOpens("[maps]\n", 0, 0);
    try expectOpens("[maps]\nzoom=5\n", 0, 0);
    try expectOpens("[maps]\nx=1e99\ny=2\nzoom=3\n", 0, 0);
    try expectOpens("# a note someone left\n[maps]\noffline_only=true\n", 0, 0);
    // The first version: saved places of Portland by bare number, and nothing else.
    try expectOpens("[maps]\nx=-330\ny=60\nzoom=1.25\nreadout=true\noverview=false\nsaved=123,n5,w7,r9,\n", 0, 0);
    try expectOpens(old_file, 2, 2);
    // Keys and groups later versions dropped are no fault in an old file, nor is a save with little said of it.
    try expectOpens("[maps]\ntrip_way=5\nold_switch=true\n[trips]\nlast=1\n[world.place.0]\nlat=1\nlon=2\n[pin.0]\nlat=3\nlon=4\nid=9\n", 1, 1);
    try expectOpens("[maps]\ncache_mb=99999\n[world.place.0]\nlat=1\nlon=2\nlevel=40\nname=Far\n[world]\nrecent0=a\nrecent2=c\n", 0, 1);
    // What the version before this fix wrote: the numbers, but not how many.
    try expectOpens("[maps]\ndata=2\nsaved=\npin_next=4\n\n[world]\nplace_next=2\n\n[world.place.0]\nid=1\nlat=1\nlon=2\nlevel=16\nname=A\n\n[pin.0]\nid=2\nlat=3\nlon=4\n\n[pin.1]\nid=3\nlat=5\nlon=6\n", 2, 1);
    try expectOpens(new_file, 2, 1);
}

test "recent searches after a gap in their numbering are kept, and written without the gap" {
    const tmp = try Tmp.make("[world]\nrecent0=a\nrecent2=c\nrecent7=h\n");
    defer tmp.done();
    for (0..2) |_| {
        var r: world.TestRig = undefined;
        try r.start();
        defer r.stop() catch unreachable;
        var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
        defer session.deinit();
        _ = try session.restore();
        const book = try r.app.world.book.getUntracked();
        try t.expectEqual(3, book.recents.len);
        try t.expectEqualStrings("h", book.recents.slice()[2].text());
        session.write();
    }
}

test "a full book with the longest words is written and understood again" {
    const tmp = try Tmp.make(null);
    defer tmp.done();
    {
        var r: world.TestRig = undefined;
        try r.start();
        defer r.stop() catch unreachable;
        var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
        defer session.deinit();
        _ = try session.restore();
        for (0..tools.max_pins) |i| {
            const pin = (try r.app.tools.drop(.{ .lat = @floatFromInt(i), .lon = -179.5 })).?;
            try r.app.tools.rename(pin, times("é", 40));
            try r.app.tools.setNote(pin, times("n", 200));
            try r.app.tools.setSaved(pin, true);
        }
        var book = try r.app.world.book.getUntracked();
        for (0..world.max_saved) |i| {
            var place: world.Place = .{ .lat = -0.5 * @as(f64, @floatFromInt(i)), .lon = 179.5, .osm = .{ .type = .relation, .id = std.math.maxInt(u64) - i } };
            place.name.set(times("N", 160));
            place.where.set(times("w", 120));
            var entry: world.Saved = .{ .id = book.take(), .place = place };
            entry.facts.hours.set(times("h", 200));
            try book.saved.append(entry);
        }
        for (0..world.max_recents) |_| try book.recents.append(.from(times("r", 120)));
        try r.app.world.book.patch(book);
        session.write();
        try t.expectEqual(1, session.writes);
    }
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
    defer session.deinit();
    _ = try session.restore();
    try t.expectEqual(.fine, try r.app.saving.getUntracked());
    const pins = try r.app.tools.pins.getUntracked();
    try t.expectEqual(tools.max_pins, pins.list.len);
    try t.expectEqualStrings(times("n", 200), pins.list.slice()[tools.max_pins - 1].note.text());
    const book = try r.app.world.book.getUntracked();
    try t.expectEqual(world.max_saved, book.saved.len);
    try t.expectEqual(world.max_recents, book.recents.len);
    try t.expectEqualStrings(times("N", 160), book.saved.slice()[0].place.name.text());
    try t.expectEqual(std.math.maxInt(u64), book.saved.slice()[0].place.osm.?.id);
}

test "of a damaged file what can be read is shown, a pin is never moved, and Offline Only is on unless the file plainly says off" {
    const damaged = "[maps]\n{s}[pin.0]\nlat=45.5\nlon=-122.6\nname=Whole\n[pin.1]\nlat=47.1\nname=Half\n";
    inline for (.{ .{ "", true }, .{ "offline_only=false\n", false }, .{ "offline_only=true\n", true }, .{ "offline_only=\n", true } }) |case| {
        const tmp = try Tmp.make(std.fmt.comptimePrint(damaged, .{case[0]}));
        defer tmp.done();
        var r: world.TestRig = undefined;
        try r.start();
        defer r.stop() catch unreachable;
        var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
        defer session.deinit();
        _ = try session.restore();
        try t.expectEqual(.damaged, try r.app.saving.getUntracked());
        const pins = try r.app.tools.pins.getUntracked();
        try t.expectEqual(1, pins.list.len);
        try t.expectEqualStrings("Whole", pins.list.slice()[0].name.text());
        try t.expectEqual(-122.6, pins.list.slice()[0].lon);
        try t.expectEqual(case[1], try r.app.prefs.offline_only.getUntracked());
    }
    // Not understood at all: nothing is fetched until the user says so.
    const tmp = try Tmp.make("[maps]\ndata=7\noffline_only=false\n");
    defer tmp.done();
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
    defer session.deinit();
    _ = try session.restore();
    try t.expect(try r.app.prefs.offline_only.getUntracked());
    try t.expect(r.app.offline_forced);
}

test "a name that points nowhere is no first run either" {
    const tmp = try Tmp.make(null);
    defer tmp.done();
    const target = tmp.beside(".elsewhere");
    defer c.g_free(target);
    try t.expectEqual(0, std.c.symlink(target, tmp.path));
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
    defer session.deinit();
    _ = try session.restore();
    try t.expectEqual(.unreadable, try r.app.saving.getUntracked());
    session.write();
    try t.expectEqual(0, session.writes);
    try t.expect(c.g_file_test(tmp.path, c.G_FILE_TEST_IS_SYMLINK) != 0);
    try t.expect(c.g_file_test(target, c.G_FILE_TEST_EXISTS) == 0);
}

test "a save made in the very turn the app closes is written, and so is a setting" {
    const tmp = try Tmp.make(null);
    defer tmp.done();
    {
        var r: world.TestRig = undefined;
        try r.start();
        defer r.stop() catch unreachable;
        var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
        _ = try session.restore();
        try session.watch();
        try r.host.settle();
        // Watching alone is no change.
        try t.expectEqual(0, session.timer);
        const pin = (try r.app.tools.drop(.{ .lat = 45, .lon = 10 })).?;
        try r.app.tools.setSaved(pin, true);
        try r.app.world.open(.fromCoordinates(12, 13));
        try t.expect(try r.app.world.toggleSaved());
        // Closed before the turn ends.
        session.deinit();
        try t.expectEqual(1, session.writes);
        // After it has closed, a change reaches nobody.
        try r.app.prefs.units.set(.mi);
        try t.expectEqual(0, session.timer);
    }
    {
        var r: world.TestRig = undefined;
        try r.start();
        defer r.stop() catch unreachable;
        var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
        _ = try session.restore();
        try t.expectEqual(1, (try r.app.tools.pins.get()).list.len);
        try t.expectEqual(1, (try r.app.world.book.get()).saved.len);
        try session.watch();
        try r.host.settle();
        try r.app.prefs.units.set(.mi);
        session.deinit();
        try t.expectEqual(1, session.writes);
    }
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
    defer session.deinit();
    _ = try session.restore();
    try t.expectEqual(.mi, try r.app.prefs.units.getUntracked());
    try t.expectEqual(1, (try r.app.tools.pins.get()).list.len);
}

test "two windows on one file: the one that reads an older file never writes over the other's newer one" {
    const tmp = try Tmp.make(old_file);
    defer tmp.done();
    var a: world.TestRig = undefined;
    var b: world.TestRig = undefined;
    try a.start();
    defer a.stop() catch unreachable;
    try b.start();
    defer b.stop() catch unreachable;
    var first: Session = .{ .app = &a.app, .path = c.g_strdup(tmp.path) };
    defer first.deinit();
    var second: Session = .{ .app = &b.app, .path = c.g_strdup(tmp.path) };
    defer second.deinit();
    _ = try first.restore();
    _ = try second.restore();
    try a.app.tools.rename(1, "New pin name");
    first.write();
    try t.expectEqual(1, first.writes);
    try b.app.show_sidebar.set(false);
    second.write();
    try t.expectEqual(0, second.writes);
    try t.expectEqual(.changed_elsewhere, try b.app.saving.getUntracked());
    // The first goes on saving; the second stays out of it for good.
    try a.app.tools.rename(2, "Another");
    first.write();
    second.write();
    try t.expectEqual(2, first.writes);
    try t.expectEqual(0, second.writes);
    const now = c.g_key_file_new();
    defer c.g_key_file_free(now);
    try t.expect(c.g_key_file_load_from_file(now, tmp.path, c.G_KEY_FILE_NONE, null) != 0);
    const pins = Session.readPins(now);
    try t.expectEqualStrings("New pin name", pins.list.slice()[0].name.text());
    try t.expectEqualStrings("Another", pins.list.slice()[1].name.text());
    try t.expectEqual(.fine, try a.app.saving.getUntracked());
}

test "a file that appears, or goes, behind a window's back is not written over either" {
    // A first run; meanwhile another window writes the first file.
    const tmp = try Tmp.make(null);
    defer tmp.done();
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
    defer session.deinit();
    _ = try session.restore();
    try t.expectEqual(.fine, try r.app.saving.getUntracked());
    try t.expect(c.g_file_set_contents(tmp.path, new_file.ptr, new_file.len, null) != 0);
    session.write();
    try t.expectEqual(0, session.writes);
    try t.expectEqual(.changed_elsewhere, try r.app.saving.getUntracked());
    try expectFile(tmp.path, new_file);

    // A file read, then taken away by somebody: whoever did had a reason.
    const other = try Tmp.make(new_file);
    defer other.done();
    var r2: world.TestRig = undefined;
    try r2.start();
    defer r2.stop() catch unreachable;
    var session2: Session = .{ .app = &r2.app, .path = c.g_strdup(other.path) };
    defer session2.deinit();
    _ = try session2.restore();
    gone(other.path);
    session2.write();
    try t.expectEqual(0, session2.writes);
    try t.expectEqual(0, other.count());
}

test "a write that does not arrive is said, changes nothing, and is tried again" {
    const tmp = try Tmp.make(new_file);
    defer tmp.done();
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
    defer session.deinit();
    _ = try session.restore();
    // Nothing new may be made in the folder, so the file cannot be replaced.
    try t.expectEqual(0, std.c.chmod(tmp.dir, 0o500));
    const probe = tmp.beside(".probe");
    defer c.g_free(probe);
    if (c.g_file_set_contents(probe, "x", 1, null) != 0) return error.SkipZigTest;
    session.write();
    try t.expectEqual(0, session.writes);
    try t.expectEqual(.not_written, try r.app.saving.getUntracked());
    try t.expect(!session.locked());
    try expectFile(tmp.path, new_file);
    try t.expectEqual(1, tmp.count());
    try t.expectEqual(0, std.c.chmod(tmp.dir, 0o700));
    session.write();
    try t.expectEqual(1, session.writes);
    try t.expectEqual(.fine, try r.app.saving.getUntracked());
}

test "what the file holds is saved; a pin saved since says so only once it is written" {
    const tmp = try Tmp.make(new_file);
    defer tmp.done();
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
    defer session.deinit();
    _ = try session.restore();
    const read = try r.app.in_file.getUntracked();
    try t.expectEqual(6, read.pins);
    try t.expectEqual(3, read.places);
    const fresh = (try r.app.tools.drop(.{ .lat = 10, .lon = 20 })).?;
    try r.app.tools.setSaved(fresh, true);
    try t.expect(fresh >= read.pins);
    // The write does not arrive: the old pins are saved all the same, the new one is not yet.
    try t.expectEqual(0, std.c.chmod(tmp.dir, 0o500));
    const probe = tmp.beside(".probe");
    defer c.g_free(probe);
    if (c.g_file_set_contents(probe, "x", 1, null) != 0) return error.SkipZigTest;
    session.write();
    var saving = try r.app.saving.getUntracked();
    try t.expectEqual(.not_written, saving);
    try t.expectEqual(read.pins, (try r.app.in_file.getUntracked()).pins);
    try t.expectEqualStrings("\u{2605} Saved", std.mem.span(saving.savedLabel(true)));
    try t.expectEqualStrings("\u{2605} Not saved yet", std.mem.span(saving.savedLabel(fresh < read.pins)));
    try t.expectEqualStrings("Not saved yet", saving.keptWords(false, "Saved pin"));
    try t.expectEqual(0, std.c.chmod(tmp.dir, 0o700));
    session.write();
    saving = try r.app.saving.getUntracked();
    try t.expect(fresh < (try r.app.in_file.getUntracked()).pins);
    try t.expectEqualStrings("\u{2605} Saved", std.mem.span(saving.savedLabel(false)));
    // Under a lock a thing of the file is still saved, and a new one is kept here only.
    const locked: state.Saving = .damaged;
    try t.expectEqualStrings("\u{2605} Saved", std.mem.span(locked.savedLabel(true)));
    try t.expectEqualStrings("\u{2605} Not on disk", std.mem.span(locked.savedLabel(false)));
    try t.expectEqualStrings("Saved pin", locked.keptWords(true, "Saved pin"));
    try t.expectEqualStrings("Kept in this window only", locked.keptWords(false, "Saved pin"));
}

test "the copy of an old file: one already there and the same is enough, one that differs is kept and passed by, a name that is no file stops everything" {
    // The same already there: nothing more is made.
    {
        const tmp = try Tmp.make(old_file);
        defer tmp.done();
        const aside = tmp.beside(Session.backup_suffix);
        defer c.g_free(aside);
        try t.expect(c.g_file_set_contents(aside, old_file.ptr, old_file.len, null) != 0);
        try t.expect(Session.keepAside(tmp.path, old_file));
        try t.expectEqual(2, tmp.count());
    }
    // Two that differ already there: both stay, the third name gets the copy.
    {
        const tmp = try Tmp.make(old_file);
        defer tmp.done();
        const aside = tmp.beside(Session.backup_suffix);
        defer c.g_free(aside);
        const one = tmp.beside(Session.backup_suffix ++ ".1");
        defer c.g_free(one);
        const two = tmp.beside(Session.backup_suffix ++ ".2");
        defer c.g_free(two);
        try t.expect(c.g_file_set_contents(aside, "first", 5, null) != 0);
        try t.expect(c.g_file_set_contents(one, "", 0, null) != 0);
        try t.expect(Session.keepAside(tmp.path, old_file));
        try expectFile(aside, "first");
        try expectFile(one, "");
        try expectFile(two, old_file);
        // Nothing half made is left lying about.
        try t.expectEqual(4, tmp.count());
        // And again: the copy is found, not made once more.
        try t.expect(Session.keepAside(tmp.path, old_file));
        try t.expectEqual(4, tmp.count());
    }
    // A name that leads elsewhere where the copy would go: not followed, not replaced.
    {
        const tmp = try Tmp.make(old_file);
        defer tmp.done();
        const aside = tmp.beside(Session.backup_suffix);
        defer c.g_free(aside);
        const target = tmp.beside(".target");
        defer c.g_free(target);
        try t.expectEqual(0, std.c.symlink(target, aside));
        try t.expect(!Session.keepAside(tmp.path, old_file));
        try t.expect(c.g_file_test(target, c.G_FILE_TEST_EXISTS) == 0);
    }
}

test "an old file in a folder where no copy can be made is left alone" {
    const tmp = try Tmp.make(old_file);
    defer tmp.done();
    try t.expectEqual(0, std.c.chmod(tmp.dir, 0o500));
    const probe = tmp.beside(".probe");
    defer c.g_free(probe);
    if (c.g_file_set_contents(probe, "x", 1, null) != 0) return error.SkipZigTest;
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
    defer session.deinit();
    _ = try session.restore();
    try t.expectEqual(.no_copy, try r.app.saving.getUntracked());
    // What it holds is shown all the same.
    try t.expectEqual(2, (try r.app.tools.pins.getUntracked()).list.len);
    try t.expectEqual(0, std.c.chmod(tmp.dir, 0o700));
    session.write();
    try t.expectEqual(0, session.writes);
    try expectFile(tmp.path, old_file);
    try t.expectEqual(1, tmp.count());
}

/// A file of this version: two guides, Home on a pin, Work on a place kept without a star.
const guided_file =
    \\[maps]
    \\data=3
    \\saved=
    \\pin_next=6
    \\pins=2
    \\
    \\[world]
    \\place_next=4
    \\places=2
    \\
    \\[world.place.0]
    \\id=2
    \\lat=48.85837
    \\lon=2.294481
    \\level=16
    \\osm=w5013364
    \\name=Eiffel Tower
    \\
    \\[world.place.1]
    \\id=3
    \\lat=35.6586
    \\lon=139.7454
    \\level=16
    \\star=false
    \\name=Tokyo Tower
    \\
    \\[pin.0]
    \\id=3
    \\lat=45.5231
    \\lon=-122.6765
    \\name=Bike rack
    \\
    \\[pin.1]
    \\id=5
    \\lat=48.8606
    \\lon=2.3376
    \\name=Louvre
    \\
    \\[guides]
    \\next=3
    \\count=2
    \\home=p5
    \\work=s3
    \\
    \\[guide.0]
    \\id=1
    \\name=Paris
    \\symbol=0
    \\colour=0
    \\entry_next=4
    \\entries=2
    \\entry.0.id=1
    \\entry.0.ref=s2
    \\entry.0.note=go at night
    \\entry.1.id=3
    \\entry.1.ref=p3
    \\
    \\[guide.1]
    \\id=2
    \\name=東京 Later
    \\symbol=1
    \\colour=1
    \\entry_next=1
    \\entries=0
    \\
;

test "guides, Home and Work are read as written: each entry its own number, place and note" {
    const tmp = try Tmp.make(guided_file);
    defer tmp.done();
    var before: guides.Library = undefined;
    for (0..3) |pass| {
        var r: world.TestRig = undefined;
        try r.start();
        defer r.stop() catch unreachable;
        var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
        defer session.deinit();
        _ = try session.restore();
        try t.expectEqual(.fine, try r.app.saving.getUntracked());
        var lib = try r.app.guides.store.getUntracked();
        if (pass != 0) try t.expectEqualDeep(before, lib);
        before = lib;
        try t.expectEqual(2, lib.list.len);
        try t.expectEqual(3, lib.next_id);
        try t.expect(lib.home.?.eql(.{ .kind = .pin, .id = 5 }));
        try t.expect(lib.work.?.eql(.{ .kind = .save, .id = 3 }));
        const paris = lib.find(1).?;
        try t.expectEqualStrings("Paris", paris.name.text());
        try t.expectEqual(4, paris.next_entry);
        try t.expectEqual(3, paris.entries.slice()[1].id);
        try t.expect(paris.entries.slice()[1].ref.eql(.{ .kind = .pin, .id = 3 }));
        try t.expectEqualStrings("go at night", paris.entries.slice()[0].note.text());
        try t.expectEqualStrings("東京 Later", lib.find(2).?.name.text());
        // Home is the Louvre pin by its number, whatever its place in the list.
        try t.expectEqualStrings("Louvre", (try r.app.guides.shown(lib.home.?)).?.name.text());
        // Work's place is kept with no star, and is not one of the Saved.
        const book = try r.app.world.book.getUntracked();
        try t.expect(book.saved.slice()[0].starred);
        try t.expect(!book.saved.slice()[1].starred);
        session.write();
        try t.expectEqual(1, session.writes);
    }
}

test "drop three pins, discard the first, make the second Home: after a restart Home is still the second" {
    const tmp = try Tmp.make(null);
    defer tmp.done();
    var home: guides.Ref = undefined;
    {
        var r: world.TestRig = undefined;
        try r.start();
        defer r.stop() catch unreachable;
        var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
        defer session.deinit();
        _ = try session.restore();
        try session.watch();
        const kit = &r.app.tools;
        const a = (try kit.drop(.{ .lat = 45.52, .lon = -122.68 })).?;
        const b = (try kit.drop(.{ .lat = 48.86, .lon = 2.34 })).?;
        const cc = (try kit.drop(.{ .lat = 35.68, .lon = 139.77 })).?;
        try kit.rename(b, "B");
        try kit.rename(cc, "C");
        try kit.setSaved(cc, true);
        try kit.remove(a);
        // Naming it Home is what keeps it; and that alone is a change to write.
        try r.host.settle();
        try t.expect(try r.app.guides.set(.home, .{ .pin = b }));
        home = (try r.app.guides.store.getUntracked()).home.?;
    }
    for (0..2) |_| {
        var r: world.TestRig = undefined;
        try r.start();
        defer r.stop() catch unreachable;
        var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
        defer session.deinit();
        _ = try session.restore();
        try t.expectEqual(.fine, try r.app.saving.getUntracked());
        const now = (try r.app.guides.store.getUntracked()).home.?;
        try t.expect(now.eql(home));
        const shown = (try r.app.guides.shown(now)).?;
        try t.expectEqualStrings("B", shown.name.text());
        try t.expectEqual(48.86, shown.lat);
        session.write();
    }
}

test "a file whose guides cannot be taken whole is never written over" {
    var buf: [4096]u8 = undefined;
    // Pointing at a pin or a place the file does not hold.
    try expectLeftAlone(swapped(&buf, guided_file, "entry.1.ref=p3\n", "entry.1.ref=p4\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "entry.0.ref=s2\n", "entry.0.ref=s9\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "home=p5\n", "home=p50\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "work=s3\n", "work=the office\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "entry.1.ref=p3\n", ""), .damaged);
    // Numbers missing, repeated, or already spent.
    try expectLeftAlone(swapped(&buf, guided_file, "entry.1.id=3\n", "entry.1.id=1\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "entry.1.ref=p3\n", "entry.1.ref=s2\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "entry_next=4\n", "entry_next=3\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "id=2\nname=東京", "id=1\nname=東京"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "next=3\ncount", "next=2\ncount"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "next=3\ncount", "count"), .damaged);
    // Fewer than it says it has: the end is gone.
    try expectLeftAlone(swapped(&buf, guided_file, "count=2\n", "count=3\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "entries=2\n", "entries=3\n"), .damaged);
    try expectLeftAlone(guided_file[0..std.mem.indexOf(u8, guided_file, "[guide.1]").?], .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "[guide.1]", "[guide.2]"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "entry.1.id=3\nentry.1.ref=p3\n", "entry.2.id=3\nentry.2.ref=p3\n"), .damaged);
    // A slot past the count said, and a note belonging to no entry (#1407).
    try expectLeftAlone(swapped(&buf, guided_file, "entry.1.ref=p3\n", "entry.1.ref=p3\nentry.3.id=4\nentry.3.ref=s2\nentry.3.note=keep this\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "entries=0\n", "entries=0\nentry.0.note=keep this\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "entry.1.ref=p3\n", "entry.1.ref=p3\nentry.5.note=keep this\n"), .damaged);
    // Things no version writes.
    try expectLeftAlone(swapped(&buf, guided_file, "symbol=1\n", "symbol=77\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "name=Paris\n", ""), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "name=Paris\n", "name=Paris\nshared=true\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "star=false\n", "star=perhaps\n"), .damaged);
    try expectLeftAlone(swapped(&buf, guided_file, "entry.0.note=go at night\n", "entry.0.note=go at night\nentry.0.colour=red\n"), .damaged);
    // Guides in a file that says it is from before guides.
    try expectLeftAlone(swapped(&buf, guided_file, "data=3\n", "data=2\n"), .damaged);
    // A later version still.
    try expectLeftAlone(swapped(&buf, guided_file, "data=3\n", "data=4\n"), .newer);
}

test "full guides with the longest notes are written and understood again" {
    const tmp = try Tmp.make(null);
    defer tmp.done();
    var before: guides.Library = undefined;
    {
        var r: world.TestRig = undefined;
        try r.start();
        defer r.stop() catch unreachable;
        var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
        defer session.deinit();
        _ = try session.restore();
        const all = &r.app.guides;
        for (0..guides.max_guides) |n| {
            const id = (try all.create(times("é", 40))).?;
            for (0..guides.max_entries) |i| {
                var place: world.Place = .{ .lat = @floatFromInt(i), .lon = 10, .osm = .{ .type = .node, .id = 1000 + i } };
                place.name.set("P");
                try t.expect(try all.add(id, .{ .place = place }));
                if (n == 0) try all.setNote(id, @intCast(i + 1), times("n", 200));
            }
        }
        before = try all.store.getUntracked();
        session.write();
        try t.expectEqual(1, session.writes);
    }
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
    defer session.deinit();
    _ = try session.restore();
    try t.expectEqual(.fine, try r.app.saving.getUntracked());
    try t.expectEqualDeep(before, try r.app.guides.store.getUntracked());
    try t.expectEqual(guides.max_entries, (try r.app.world.book.getUntracked()).saved.len);
}
