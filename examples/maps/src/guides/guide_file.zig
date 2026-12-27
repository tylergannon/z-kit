//! One guide as a file of its own, to hand to somebody or carry to another
//! computer: its name, symbol, colour, and each place in order with all that
//! was known about it and the note the guide has on it.
//!
//! Nothing here touches the app. Writing takes what to write; reading gives
//! back the whole guide or the one reason it cannot be taken, and a file is
//! taken whole or not at all: a place without half its coordinates, a count
//! that does not match, a key nobody wrote, each makes the file a broken one.
const std = @import("std");
const c = @import("c");
const guides = @import("guides.zig");
const world = @import("../places/world.zig");
const tools = @import("../points/tools.zig");

pub const format = 1;
pub const extension = ".zkguide";
const head = "guide";
const tail = "end";
/// More than any guide this app writes comes to. A larger file is not one.
const max_bytes = 512 * 1024;

pub const Item = struct {
    note: guides.Note = .{},
    what: What,

    pub const What = union(enum) {
        /// A place of the world, with what was known of it.
        place: world.Saved,
        /// A pin somebody dropped: where, and what they called it.
        pin: tools.Dropped,
    };
};

/// A guide as read from a file, before any of it is kept.
pub const Staged = struct {
    name: guides.Name = .{},
    symbol: u8 = 0,
    colour: u8 = 0,
    items: [guides.max_entries]Item = undefined,
    len: u8 = 0,

    pub fn list(staged: *const Staged) []const Item {
        return staged.items[0..staged.len];
    }
};

pub const Problem = enum {
    /// The file could not be opened or read.
    unreadable,
    /// It is some other kind of file.
    not_a_guide,
    /// A later version wrote it.
    newer,
    /// It is a guide file, and part of it is missing or makes no sense.
    damaged,
    /// It lists more places than a guide holds.
    too_many,

    pub fn words(problem: Problem) [:0]const u8 {
        return switch (problem) {
            .unreadable => "That file could not be opened. Nothing was changed.",
            .not_a_guide => "That file is not a guide from Maps. Nothing was changed.",
            .newer => "That guide was made by a newer version of Maps. Nothing was changed.",
            .damaged => "That guide file is incomplete or damaged: part of it is missing or cannot be understood. Nothing was changed.",
            .too_many => "That guide file lists more places than a guide holds. Nothing was changed.",
        };
    }
};

pub const Read = union(enum) {
    ok: Staged,
    problem: Problem,
};

fn put(file: ?*c.GKeyFile, at: [*:0]const u8, key: [*:0]const u8, text: []const u8) void {
    var buf: [256]u8 = undefined;
    if (text.len == 0 or text.len >= buf.len) return;
    @memcpy(buf[0..text.len], text);
    buf[text.len] = 0;
    c.g_key_file_set_string(file, at, key, &buf);
}

/// The file's bytes for a guide. The caller frees them with `g_free`.
pub fn bytes(staged: *const Staged, len: *usize) [*c]u8 {
    const file = c.g_key_file_new();
    defer c.g_key_file_free(file);
    c.g_key_file_set_integer(file, head, "format", format);
    put(file, head, "name", staged.name.text());
    c.g_key_file_set_integer(file, head, "symbol", staged.symbol);
    c.g_key_file_set_integer(file, head, "colour", staged.colour);
    c.g_key_file_set_integer(file, head, "places", staged.len);
    for (staged.list(), 0..) |*item, i| {
        var group: [24]u8 = undefined;
        const at = (std.fmt.bufPrintSentinel(&group, "place.{d}", .{i}, 0) catch unreachable).ptr;
        switch (item.what) {
            .place => |*saved| {
                const place = &saved.place;
                c.g_key_file_set_string(file, at, "what", "place");
                c.g_key_file_set_double(file, at, "lat", place.lat);
                c.g_key_file_set_double(file, at, "lon", place.lon);
                c.g_key_file_set_double(file, at, "level", place.level);
                if (place.osm) |osm| {
                    var ref: [32]u8 = undefined;
                    const text = std.fmt.bufPrintSentinel(&ref, "{c}{d}", .{ @as(u8, switch (osm.type) {
                        .node => 'n',
                        .way => 'w',
                        .relation => 'r',
                    }), osm.id }, 0) catch unreachable;
                    c.g_key_file_set_string(file, at, "osm", text.ptr);
                }
                put(file, at, "name", place.name.text());
                put(file, at, "kind", place.kind.text());
                put(file, at, "where", place.where.text());
                put(file, at, "address", place.address.text());
                put(file, at, "quarter", place.quarter.text());
                inline for (comptime std.meta.fieldNames(world.Facts)) |name| put(file, at, "fact." ++ name, @field(saved.facts, name).text());
            },
            .pin => |*pin| {
                c.g_key_file_set_string(file, at, "what", "pin");
                c.g_key_file_set_double(file, at, "lat", pin.lat);
                c.g_key_file_set_double(file, at, "lon", pin.lon);
                put(file, at, "name", pin.name.text());
                // The pin's own note is not written: it is shown nowhere in the guide,
                // so it is not handed to whoever gets the file.
                put(file, at, "address", pin.address.text());
            },
        }
        put(file, at, "note", item.note.text());
    }
    // Said again at the very end, so a file that lost its last lines is known for one.
    c.g_key_file_set_integer(file, tail, "places", staged.len);
    var size: c.gsize = 0;
    const data = c.g_key_file_to_data(file, &size, null);
    len.* = size;
    return data;
}

/// Writes a guide to a file, whole or not at all. False when it could not be written.
pub fn write(staged: *const Staged, path: [*:0]const u8) bool {
    var len: usize = 0;
    const data = bytes(staged, &len);
    defer c.g_free(data);
    // Written beside the file and then put in its place: the file is the old one or the new one.
    return c.g_file_set_contents(path, data, @intCast(len), null) != 0;
}

const Reader = struct {
    file: ?*c.GKeyFile,
    bad: bool = false,

    fn has(r: *const Reader, at: [*:0]const u8, key: [*:0]const u8) bool {
        return c.g_key_file_has_key(r.file, at, key, null) != 0;
    }

    /// A number that must be there and be a number.
    fn real(r: *Reader, at: [*:0]const u8, key: [*:0]const u8) f64 {
        var err: [*c]c.GError = null;
        const value = c.g_key_file_get_double(r.file, at, key, &err);
        if (err != null) {
            c.g_error_free(err);
            r.bad = true;
            return 0;
        }
        if (!std.math.isFinite(value)) r.bad = true;
        return value;
    }

    /// A whole number that must be there, no larger than `most`.
    fn whole(r: *Reader, at: [*:0]const u8, key: [*:0]const u8, most: u32) u32 {
        const raw = c.g_key_file_get_value(r.file, at, key, null);
        if (raw == null) {
            r.bad = true;
            return 0;
        }
        defer c.g_free(raw);
        const value = std.fmt.parseInt(u32, std.mem.span(raw), 10) catch {
            r.bad = true;
            return 0;
        };
        if (value > most) r.bad = true;
        return @min(value, most);
    }

    /// Words, if they are there. Words that do not fit were not written by this app.
    fn words(r: *Reader, at: [*:0]const u8, key: [*:0]const u8, into: anytype) void {
        if (!r.has(at, key)) return;
        const raw = c.g_key_file_get_string(r.file, at, key, null);
        if (raw == null) {
            r.bad = true;
            return;
        }
        defer c.g_free(raw);
        const text = std.mem.span(raw);
        if (text.len > into.bytes.len or !std.unicode.utf8ValidateSlice(text)) {
            r.bad = true;
            return;
        }
        into.set(text);
    }

    /// Every key of a group is one this version writes.
    fn only(r: *Reader, at: [*:0]const u8, known: []const []const u8) void {
        var count: c.gsize = 0;
        const keys = c.g_key_file_get_keys(r.file, at, &count, null);
        if (keys == null) return;
        defer c.g_strfreev(keys);
        for (keys[0..count]) |key| {
            const name = std.mem.span(key);
            const found = for (known) |one| {
                if (std.mem.eql(u8, one, name)) break true;
            } else false;
            if (!found) r.bad = true;
        }
    }
};

const place_keys = [_][]const u8{ "what", "lat", "lon", "level", "osm", "name", "kind", "where", "address", "quarter", "note" } ++ fact_keys;
const pin_keys = [_][]const u8{ "what", "lat", "lon", "name", "pin_note", "address", "note" };
const fact_keys = blk: {
    const names = std.meta.fieldNames(world.Facts);
    var out: [names.len][]const u8 = undefined;
    for (names, &out) |name, *slot| slot.* = "fact." ++ name;
    break :blk out;
};

/// Reads a guide from the bytes of a file.
pub fn parse(text: []const u8) Read {
    if (text.len > max_bytes) return .{ .problem = .not_a_guide };
    // A heading or a key said twice: the reader below would quietly take the
    // later one, and what the file means would not be what it says.
    const repeated = repeats(text);
    const file = c.g_key_file_new();
    defer c.g_key_file_free(file);
    if (c.g_key_file_load_from_data(file, text.ptr, text.len, c.G_KEY_FILE_NONE, null) == 0) {
        // Not a file of this shape at all, unless it starts as a guide does and then breaks off.
        return .{ .problem = if (std.mem.startsWith(u8, text, "[" ++ head ++ "]")) .damaged else .not_a_guide };
    }
    if (c.g_key_file_has_group(file, head) == 0 or c.g_key_file_has_key(file, head, "format", null) == 0) return .{ .problem = .not_a_guide };
    var r: Reader = .{ .file = file };
    const version = r.whole(head, "format", std.math.maxInt(u32));
    if (r.bad or version == 0) return .{ .problem = .damaged };
    if (version > format) return .{ .problem = .newer };
    if (repeated) return .{ .problem = .damaged };
    // This version ends every line it writes: a last line without its end was cut short.
    if (text.len == 0 or text[text.len - 1] != '\n') return .{ .problem = .damaged };

    var out: Staged = .{};
    r.only(head, &.{ "format", "name", "symbol", "colour", "places" });
    r.words(head, "name", &out.name);
    out.symbol = @intCast(r.whole(head, "symbol", guides.symbols.len - 1));
    out.colour = @intCast(r.whole(head, "colour", guides.colours.len - 1));
    const said = blk: {
        const raw = c.g_key_file_get_value(file, head, "places", null);
        if (raw == null) return .{ .problem = .damaged };
        defer c.g_free(raw);
        break :blk std.fmt.parseInt(u32, std.mem.span(raw), 10) catch return .{ .problem = .damaged };
    };
    if (said > guides.max_entries) return .{ .problem = .too_many };
    if (out.name.len == 0) r.bad = true;

    // Every group is the heading or one of the places said, and no other.
    var groups: c.gsize = 0;
    const names = c.g_key_file_get_groups(file, &groups);
    defer c.g_strfreev(names);
    if (groups != said + 2) return .{ .problem = .damaged };
    // The last lines are there and say the same.
    if (c.g_key_file_has_group(file, tail) == 0) return .{ .problem = .damaged };
    r.only(tail, &.{"places"});
    if (r.whole(tail, "places", guides.max_entries) != said or r.bad) return .{ .problem = .damaged };
    // And they are the last lines: nothing was added after them.
    var last: [32]u8 = undefined;
    const ending = std.fmt.bufPrint(&last, "\n[" ++ tail ++ "]\nplaces={d}\n", .{said}) catch unreachable;
    if (!std.mem.endsWith(u8, text, ending)) return .{ .problem = .damaged };

    for (0..said) |i| {
        var group: [24]u8 = undefined;
        const at = (std.fmt.bufPrintSentinel(&group, "place.{d}", .{i}, 0) catch unreachable).ptr;
        if (c.g_key_file_has_group(file, at) == 0) return .{ .problem = .damaged };
        const what = c.g_key_file_get_string(file, at, "what", null);
        if (what == null) return .{ .problem = .damaged };
        defer c.g_free(what);
        const lat = r.real(at, "lat");
        const lon = r.real(at, "lon");
        if (@abs(lat) > 90 or @abs(lon) > 180) r.bad = true;
        var item: Item = undefined;
        if (std.mem.eql(u8, std.mem.span(what), "place")) {
            r.only(at, &place_keys);
            var saved: world.Saved = .{ .id = 0, .place = .{ .lat = lat, .lon = lon }, .starred = false };
            const place = &saved.place;
            if (r.has(at, "level")) {
                const level = r.real(at, "level");
                if (level < 2 or level > 19) r.bad = true else place.level = @floatCast(level);
            }
            if (r.has(at, "osm")) {
                var ref: world.Str(32) = .{};
                r.words(at, "osm", &ref);
                const raw = ref.text();
                const kind: ?world.OsmType = if (raw.len < 2) null else switch (raw[0]) {
                    'n' => .node,
                    'w' => .way,
                    'r' => .relation,
                    else => null,
                };
                const number = if (raw.len < 2) null else std.fmt.parseInt(u64, raw[1..], 10) catch null;
                if (kind != null and number != null) place.osm = .{ .type = kind.?, .id = number.? } else r.bad = true;
            }
            r.words(at, "name", &place.name);
            r.words(at, "kind", &place.kind);
            r.words(at, "where", &place.where);
            r.words(at, "address", &place.address);
            r.words(at, "quarter", &place.quarter);
            inline for (comptime std.meta.fieldNames(world.Facts)) |name| r.words(at, "fact." ++ name, &@field(saved.facts, name));
            item = .{ .what = .{ .place = saved } };
        } else if (std.mem.eql(u8, std.mem.span(what), "pin")) {
            r.only(at, &pin_keys);
            var pin: tools.Dropped = .{ .id = 0, .lat = lat, .lon = lon, .saved = true };
            r.words(at, "name", &pin.name);
            r.words(at, "pin_note", &pin.note);
            r.words(at, "address", &pin.address);
            item = .{ .what = .{ .pin = pin } };
        } else return .{ .problem = .damaged };
        r.words(at, "note", &item.note);
        if (r.bad) return .{ .problem = .damaged };
        // One place twice in one guide is not something this app writes.
        for (out.list()) |*other| if (same(other, &item)) return .{ .problem = .damaged };
        out.items[out.len] = item;
        out.len += 1;
    }
    if (r.bad) return .{ .problem = .damaged };
    return .{ .ok = out };
}

/// Whether any heading comes twice, or any key twice under one heading.
fn repeats(text: []const u8) bool {
    var groups: [guides.max_entries + 4]u64 = undefined;
    var group_count: usize = 0;
    var keys: [64]u64 = undefined;
    var key_count: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const name, const seen, const count = if (line[0] == '[') blk: {
            key_count = 0;
            break :blk .{ line, &groups, &group_count };
        } else blk: {
            const cut = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            break :blk .{ std.mem.trim(u8, line[0..cut], " \t"), &keys, &key_count };
        };
        const hash = std.hash.Wyhash.hash(0, name);
        for (seen[0..count.*]) |other| if (other == hash) return true;
        // More than this app ever writes is counted as wrong by the reader itself.
        if (count.* == seen.len) return true;
        seen[count.*] = hash;
        count.* += 1;
    }
    return false;
}

/// Whether two items of a file are the same place or the same pin.
fn same(a: *const Item, b: *const Item) bool {
    return switch (a.what) {
        .place => |*one| switch (b.what) {
            .place => |*other| one.place.id() == other.place.id(),
            .pin => false,
        },
        // Two pins alike are still two pins: one spot may hold two of them.
        .pin => false,
    };
}

/// Two pins are taken for one only when they stand on the very same spot and are called the same.
pub fn samePin(a: *const tools.Dropped, b: *const tools.Dropped) bool {
    return a.lat == b.lat and a.lon == b.lon and std.mem.eql(u8, a.name.text(), b.name.text());
}

/// Reads a guide from a file.
pub fn read(path: [*:0]const u8) Read {
    var data: [*c]u8 = null;
    var len: c.gsize = 0;
    if (c.g_file_get_contents(path, &data, &len, null) == 0) return .{ .problem = .unreadable };
    defer c.g_free(data);
    return parse(data[0..len]);
}

const t = std.testing;

fn sample() Staged {
    var out: Staged = .{ .symbol = 3, .colour = 4 };
    out.name.set("\u{6771}\u{4EAC} \u{00B7} Tokyo & caf\u{00E9}s");
    var tower: world.Saved = .{ .id = 0, .starred = false, .place = .{ .lat = 35.6586, .lon = 139.7454, .level = 17, .osm = .{ .type = .way, .id = 66101 } } };
    tower.place.name.set("\u{6771}\u{4EAC}\u{30BF}\u{30EF}\u{30FC}");
    tower.place.kind.set("Attraction");
    tower.place.where.set("Minato, Tokyo, Japan");
    tower.place.address.set("4-2-8 Shibakoen");
    tower.facts.hours.set("Mo-Su 09:00-23:00");
    tower.facts.phone.set("+81 3-3433-5111");
    out.items[0] = .{ .what = .{ .place = tower } };
    out.items[0].note.set("\u{5915}\u{66AE}\u{308C}\u{306B} \u{2014} at dusk; \u{0645}\u{0633}\u{0627}\u{0621}");
    var pin: tools.Dropped = .{ .id = 0, .lat = 35.6590123456789, .lon = 139.7001, .saved = true };
    pin.name.set("Bench = quiet; #1 [best]");
    pin.address.set("1 Dogenzaka");
    out.items[1] = .{ .what = .{ .pin = pin } };
    out.items[1].note.set("  two spaces kept  ");
    out.items[2] = .{ .what = .{ .place = .{ .id = 0, .starred = false, .place = .fromCoordinates(-33.85, 151.21) } } };
    out.items[2].note.set("line one");
    out.len = 3;
    return out;
}

fn asText(staged: *const Staged, buf: []u8) []const u8 {
    var len: usize = 0;
    const data = bytes(staged, &len);
    defer c.g_free(data);
    @memcpy(buf[0..len], data[0..len]);
    return buf[0..len];
}

test "a guide written is the guide read: name, look, order, every word of every place, notes in any script" {
    const out = sample();
    var buf: [8192]u8 = undefined;
    const written = asText(&out, &buf);
    const back = parse(written).ok;
    try t.expectEqualStrings(out.name.text(), back.name.text());
    try t.expectEqual(3, back.symbol);
    try t.expectEqual(4, back.colour);
    try t.expectEqual(3, back.len);
    for (out.list(), back.list()) |*was, *now| {
        try t.expectEqualStrings(was.note.text(), now.note.text());
        switch (was.what) {
            .place => |*saved| {
                try t.expect(same(was, now));
                const got = &now.what.place;
                try t.expectEqual(saved.place.lat, got.place.lat);
                try t.expectEqual(saved.place.lon, got.place.lon);
                try t.expectEqual(saved.place.level, got.place.level);
                try t.expectEqual(saved.place.osm, got.place.osm);
                inline for (.{ "name", "kind", "where", "address", "quarter" }) |field| try t.expectEqualStrings(@field(saved.place, field).text(), @field(got.place, field).text());
                inline for (comptime std.meta.fieldNames(world.Facts)) |field| try t.expectEqualStrings(@field(saved.facts, field).text(), @field(got.facts, field).text());
                try t.expect(!got.starred);
            },
            .pin => |*pin| {
                const got = &now.what.pin;
                try t.expect(samePin(pin, got));
                try t.expectEqual(pin.lat, got.lat);
                try t.expectEqual(pin.lon, got.lon);
                try t.expectEqualStrings(pin.name.text(), got.name.text());
                try t.expectEqualStrings("", got.note.text());
                try t.expectEqualStrings(pin.address.text(), got.address.text());
                try t.expect(got.saved);
            },
        }
    }
    // Written again from what was read, it is the same file.
    var again: [8192]u8 = undefined;
    try t.expectEqualStrings(written, asText(&back, &again));
    // An empty guide is a guide.
    var empty: Staged = .{};
    empty.name.set("Empty");
    try t.expectEqual(0, parse(asText(&empty, &again)).ok.len);
}

fn swapped(buf: []u8, whole: []const u8, old: []const u8, new: []const u8) []const u8 {
    const at = std.mem.indexOf(u8, whole, old) orelse std.debug.panic("the text to swap is not in the file: {s}\n{s}", .{ old, whole });
    return std.fmt.bufPrint(buf, "{s}{s}{s}", .{ whole[0..at], new, whole[at + old.len ..] }) catch unreachable;
}

test "a file that is not a whole guide is refused, and the reason is the right one" {
    const out = sample();
    var buf: [8192]u8 = undefined;
    const good = asText(&out, &buf);
    var scratch: [8192]u8 = undefined;
    const problem = struct {
        fn problem(bytes_in: []const u8) !Problem {
            return switch (parse(bytes_in)) {
                .ok => error.TakenWhole,
                .problem => |why| why,
            };
        }
    }.problem;
    // Other files.
    try t.expectEqual(.not_a_guide, try problem(""));
    try t.expectEqual(.not_a_guide, try problem("hello"));
    try t.expectEqual(.not_a_guide, try problem("[maps]\ndata=3\n"));
    try t.expectEqual(.not_a_guide, try problem("\x00\x01\x02\xff"));
    try t.expectEqual(.not_a_guide, try problem("[guide]\nname=No format\n"));
    // A later version.
    try t.expectEqual(.newer, try problem(swapped(&scratch, good, "format=1\n", "format=2\n")));
    // Cut short, at every byte but the whole: never taken, never a crash.
    for (1..good.len) |n| {
        const why = try problem(good[0..n]);
        try t.expect(why == .damaged or why == .not_a_guide);
    }
    // Part of it wrong.
    for ([_][2][]const u8{
        .{ "format=1\n", "format=0\n" },
        .{ "format=1\n", "format=one\n" },
        .{ "places=3\n", "places=2\n" },
        .{ "places=3\n", "places=4\n" },
        .{ "places=3\n", "" },
        .{ "places=3\n", "places=-1\n" },
        .{ "symbol=3\n", "symbol=6\n" },
        .{ "colour=4\n", "" },
        .{ "colour=4\n", "colour=red\n" },
        .{ "[place.1]\n", "[place.7]\n" },
        .{ "what=pin\n", "what=shop\n" },
        .{ "what=pin\n", "" },
        .{ "lat=35.6586\n", "" },
        .{ "lat=35.6586\n", "lat=north\n" },
        // A key said twice: the later one is not quietly taken (#1445).
        .{ "lat=35.6586\n", "lat=35.6586\nlat=-77\n" },
        .{ "symbol=3\n", "symbol=3\nsymbol=3\n" },
        .{ "lat=35.6586\n", "lat=91\n" },
        .{ "lat=35.6586\n", "lat=nan\n" },
        .{ "lon=139.74539999999999\n", "lon=181\n" },
        .{ "osm=w66101\n", "osm=x66101\n" },
        .{ "osm=w66101\n", "osm=w\n" },
        .{ "level=17\n", "level=40\n" },
        .{ "kind=Attraction\n", "kind=Attraction\nstar=true\n" },
        .{ "address=1 Dogenzaka\n", "address=1 Dogenzaka\nlevel=3\n" },
        .{ "[place.2]\n", "[extra]\nkey=1\n[place.2]\n" },
        .{ "[end]\nplaces=3\n", "" },
        .{ "[end]\nplaces=3\n", "[end]\nplaces=2\n" },
        .{ "[end]\nplaces=3\n", "[end]\nplaces=3\nmore=1\n" },
        .{ "[end]\nplaces=3\n", "[end]\nplaces=3\n[place.0]\nquarter=Late\n" },
    }) |case| {
        try t.expectEqual(.damaged, try problem(swapped(&scratch, good, case[0], case[1])));
    }
    // The name gone, or longer than a name is.
    var nameless: [8192]u8 = undefined;
    const name_line = good[std.mem.indexOf(u8, good, "name=").?..];
    try t.expectEqual(.damaged, try problem(swapped(&nameless, good, name_line[0 .. std.mem.indexOfScalar(u8, name_line, '\n').? + 1], "")));
    // Two pins alike on one spot are two pins, written and read as two, and
    // the pin's own note is not in the file at all.
    var twins = sample();
    twins.items[1].what.pin.note.set("private");
    twins.items[2] = twins.items[1];
    twins.items[2].note.set("the right-hand one");
    const twin_text = asText(&twins, &scratch);
    try t.expect(std.mem.indexOf(u8, twin_text, "private") == null);
    const twin_read = parse(twin_text);
    try t.expectEqual(3, twin_read.ok.len);
    try t.expectEqualStrings("the right-hand one", twin_read.ok.items[2].note.text());
    // The same place twice.
    var twice = sample();
    twice.items[2] = twice.items[0];
    try t.expectEqual(.damaged, try problem(asText(&twice, &scratch)));
    // More places than a guide holds, said plainly.
    try t.expectEqual(.too_many, try problem(swapped(&scratch, good, "places=3\n", "places=33\n")));
    // A file that is not there.
    try t.expectEqual(.unreadable, read("/nonexistent/z-kit-maps/none.zkguide").problem);
}
