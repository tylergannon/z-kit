//! Its own file so there is one strict reader of the session file, and one list of what may be in it.
//!
//! Every value is read through `Check`, which remembers whether anything was
//! not understood; `session.zig` decides from that whether the file may be
//! written. A new saved key is added to `Kind.writes` here by whoever holds
//! `Session.data_version`, and to one of the two codecs: `settings.zig` or `kept.zig`.
const std = @import("std");
const c = @import("c");
const world = @import("../places/world.zig");
const tools = @import("../points/tools.zig");
const guides = @import("../guides/guides.zig");

/// The groups of the file that stand for a whole, not for one pin, place or guide.
pub const group = "maps";
pub const book_group = "world";
pub const guides_group = "guides";
/// No number of a pin or a save is ever this large.
pub const id_limit = 1 << 31;

/// Reads the file's values and remembers whether any was not understood.
/// A key that is not there is no fault: older versions wrote fewer.
pub const Check = struct {
    file: ?*c.GKeyFile,
    /// The file says it is of this version, so it must be all this version writes and no more.
    current: bool = false,
    /// The file is of the version that writes guides, so it says how many there are.
    guided: bool = false,
    bad: bool = false,
    pin_groups: usize = 0,
    place_groups: usize = 0,
    guide_groups: usize = 0,

    pub fn has(check: *const Check, at: [*:0]const u8, key: [*:0]const u8) bool {
        return c.g_key_file_has_key(check.file, at, key, null) != 0;
    }

    pub fn real(check: *Check, at: [*:0]const u8, key: [*:0]const u8) ?f64 {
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

    pub fn flag(check: *Check, at: [*:0]const u8, key: [*:0]const u8) ?bool {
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
    pub fn whole(check: *Check, at: [*:0]const u8, key: [*:0]const u8) ?u32 {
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
    pub fn id(check: *Check, at: [*:0]const u8, key: [*:0]const u8) u32 {
        const value = check.whole(at, key) orelse 0;
        if (value == 0 or value >= id_limit) {
            check.bad = true;
            return 0;
        }
        return value;
    }

    /// A named choice, if it is there. A name this version does not know is not understood.
    pub fn choice(check: *Check, comptime E: type, key: [*:0]const u8) ?E {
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
    pub fn words(check: *Check, at: [*:0]const u8, key: [*:0]const u8, into: anytype) void {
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
    pub fn entry(name: []const u8, comptime prefix: []const u8) ?usize {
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
    pub fn groups(check: *Check) void {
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
    pub fn spot(check: *Check, at: [*:0]const u8) ?[2]f64 {
        const lat = check.real(at, "lat");
        const lon = check.real(at, "lon");
        if (lat != null and lon != null and std.math.isFinite(lat.? + lon.?) and @abs(lat.?) <= 90 and @abs(lon.?) <= 180) return .{ lat.?, lon.? };
        check.bad = true;
        return null;
    }

    /// The next number to give, which a file of this version always says
    /// and which is above every number in use.
    pub fn next(check: *Check, at: [*:0]const u8, key: [*:0]const u8, highest: u32) u32 {
        if (!check.current) return highest + 1;
        const value = check.id(at, key);
        if (value <= highest) check.bad = true;
        return @max(value, highest + 1);
    }

    /// How many there were when the file was written, where it says so:
    /// fewer now means the end of the file is gone.
    pub fn counted(check: *Check, at: [*:0]const u8, key: [*:0]const u8, found: usize) void {
        if (!check.current) return;
        if (check.whole(at, key)) |said| {
            if (said != found) check.bad = true;
        }
    }
};
