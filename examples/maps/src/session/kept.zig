//! Its own file, and one file, because what the user keeps is read and checked together.
//!
//! How stars, pins, places of the world and guides are written in the
//! session file and read back. Guides, Home and Work point at pins and places
//! by number, so the three are read in one go and a number that names nothing
//! is not understood. Do not split this by feature. The keys are listed in
//! `check.zig`; the file's version is `Session.data_version`.
const std = @import("std");
const c = @import("c");
const mapdata = @import("../portland/mapdata.zig");
const world = @import("../places/world.zig");
const tools = @import("../points/tools.zig");
const guides = @import("../guides/guides.zig");
const state = @import("../state.zig");
const checks = @import("check.zig");
const Check = checks.Check;
const group = checks.group;
const book_group = checks.book_group;
const guides_group = checks.guides_group;
const id_limit = checks.id_limit;

/// Saved places this map file does not contain, kept word for word so a
/// smaller or older map never erases them from the session file.
pub const Elsewhere = struct { bytes: [1024]u8 = undefined, len: usize = 0 };

/// Reads all of it into the app. What cannot be taken whole marks the check.
pub fn read(check: *Check, app: *state.App, elsewhere: *Elsewhere) !void {
    const saved = c.g_key_file_get_string(check.file, group, "saved", null);
    if (saved != null) {
        defer c.g_free(saved);
        var set: mapdata.PlaceSet = .empty;
        var ids = std.mem.tokenizeScalar(u8, std.mem.span(saved), ',');
        // Saved places are stored by OpenStreetMap element ("n123", "w456"), so
        // they survive a refreshed map and never depend on list order.
        while (ids.next()) |id| {
            if (resolve(app.map, id)) |place| {
                set.set(place);
            } else if (elsewhere.len + id.len + 1 <= elsewhere.bytes.len) {
                const kept = std.mem.print(elsewhere.bytes[elsewhere.len..], "{s},", .{id}) catch unreachable;
                elsewhere.len += kept.len;
            } else {
                // More places of other maps than can be carried along: writing would drop them.
                check.bad = true;
            }
        }
        try app.browse.saved.set(set);
    } else if (check.has(group, "saved")) check.bad = true;
    {
        const book = bookFrom(check);
        const pins = pinsFrom(check);
        const lib = guidesFrom(check, &pins, &book);
        try app.world.book.patch(book);
        try app.tools.restore(pins);
        try app.guides.restore(lib);
    }
}

pub fn track(app: *state.App) !void {
    _ = try app.browse.saved.get();
    {
        var guard = try app.world.book.read();
        guard.deinit();
        var pins = try app.tools.pins.read();
        pins.deinit();
        var lib = try app.guides.store.read();
        lib.deinit();
    }
}

pub fn write(file: ?*c.GKeyFile, app: *state.App, elsewhere: *const Elsewhere) !void {
    const saved = try app.browse.saved.getUntracked();
    var buf: [mapdata.max_places * 22 + 1025]u8 = undefined;
    var len: usize = 0;
    for (app.map.places, 0..) |place, i| {
        if (!saved.isSet(i)) continue;
        len += (place.key.write(buf[len..]) catch break).len;
        buf[len] = ',';
        len += 1;
    }
    @memcpy(buf[len..][0..elsewhere.len], elsewhere.bytes[0..elsewhere.len]);
    len += elsewhere.len;
    buf[len] = 0;
    c.g_key_file_set_string(file, group, "saved", &buf);
    {
        var guard = try app.world.book.readUntracked();
        defer guard.deinit();
        writeBook(file, guard.value);
    }
    {
        var guard = try app.tools.pins.readUntracked();
        defer guard.deinit();
        writePins(file, guard.value);
    }
    {
        var guard = try app.guides.store.readUntracked();
        defer guard.deinit();
        writeGuides(file, guard.value);
    }
}

/// Saved pins: one group each. A pin that was not saved is not written.
/// Each comes back with the number it was written with; a pin from before
/// the numbers gets one in file order. A pin that cannot be taken whole
/// is left out here and the file is marked as not understood.
pub fn pinsFrom(check: *Check) tools.Pins {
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

pub fn writePins(file: ?*c.GKeyFile, book: *const tools.Pins) void {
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
pub fn bookFrom(check: *Check) world.Book {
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

pub fn writeBook(file: ?*c.GKeyFile, book: *const world.Book) void {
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

fn resolve(map: *const mapdata.Map, text: []const u8) ?mapdata.PlaceIndex {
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
