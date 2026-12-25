//! Its own file because one place decides whether the session file may be written, and which version it is.
//!
//! Owns `data_version`, the lock, the copy set aside and the timer: one change
//! at a time. What is in the file is `settings.zig` and `kept.zig`, read through `check.zig`.
//!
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
//! The window then says so (`App.saving.now`), and the file stays as it was, byte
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
const Saving = @import("saving.zig").Saving;
const state = @import("../state.zig");
const checks = @import("check.zig");
const settings = @import("settings.zig");
const kept = @import("kept.zig");
const Check = checks.Check;
const group = checks.group;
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
    /// Saved places of other maps, carried along.
    elsewhere: kept.Elsewhere = .{},
    /// The file as this run last read or wrote it; null while there is none.
    /// A file that is no longer this was changed by somebody else.
    on_disk: ?Mark = null,

    const Mark = [std.crypto.hash.sha2.Sha256.digest_length]u8;

    /// What `data=` says in a file this version wrote. 2 was the first with
    /// numbers; 3 adds guides, Home and Work, and places kept without a star.
    /// A 2 is read as it is: it is a 3 with none of those in it.
    pub const data_version = 3;
    const oldest_understood = 2;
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
        if (self.edits) |listener| listener.deinit();
        if (self.view) |listener| listener.deinit();
        self.edits = null;
        self.view = null;
        if (self.timer != 0) {
            _ = c.g_source_remove(self.timer);
            self.timer = 0;
            self.write();
        }
        if (self.app.saving.path == @as(?[*:0]const u8, self.path)) self.app.saving.path = null;
        if (self.path) |path| c.g_free(path);
        self.path = null;
    }

    /// True while this run writes nothing over the file.
    pub fn locked(self: *const Session) bool {
        return (self.app.saving.now.getUntracked() catch return true).locks();
    }

    /// From here on this run writes nothing. The window says why.
    fn lock(self: *Session, why: Saving) void {
        self.app.saving.now.set(why) catch {};
        if (!@import("builtin").is_test) std.log.warn("the session file is left as it is and nothing will be saved ({t})", .{why});
    }

    /// The file could not be taken in at all: nothing of it is shown, nothing
    /// is written, and nothing is fetched until the user says so, since the
    /// file may have said Offline Only.
    fn refuse(self: *Session, why: Saving) !geo.Camera {
        self.lock(why);
        try self.staysOffline();
        return state.App.home;
    }

    fn staysOffline(self: *Session) !void {
        try self.app.prefs.offline_only.set(true);
        self.app.saving.offline_forced = true;
    }

    /// Remembers what the file holds now: all that is kept at this moment.
    fn noteFile(self: *Session) void {
        const app = self.app;
        app.saving.in_file.set(.{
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
        self.app.saving.path = path;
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

        if (settings.view(&check, self.app.map.world)) |stood| camera = stood;
        const offline = try settings.read(&check, self.app);
        try kept.read(&check, self.app, &self.elsewhere);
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

    /// A check of a file already open, which says for itself which version wrote it.
    fn checkOf(file: ?*c.GKeyFile) Check {
        const version = c.g_key_file_get_integer(file, group, "data", null);
        return .{ .file = file, .current = version >= oldest_understood and version <= data_version, .guided = version == data_version };
    }

    /// A file's pins as they would be restored, for the tests.
    fn readPins(file: ?*c.GKeyFile) tools.Pins {
        var check = checkOf(file);
        return kept.pinsFrom(&check);
    }

    fn readBook(file: ?*c.GKeyFile) world.Book {
        var check = checkOf(file);
        return kept.bookFrom(&check);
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
        try kept.track(app);
        try settings.track(app);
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
        settings.write(file, app) catch return;
        kept.write(file, app, &self.elsewhere) catch return;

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
            app.saving.now.set(.not_written) catch {};
            return;
        }
        self.on_disk = mark(data[0..size]);
        self.writes += 1;
        self.noteFile();
        if ((app.saving.now.getUntracked() catch .fine) == .not_written) app.saving.now.set(.fine) catch {};
    }
};

const geo = @import("../geo.zig");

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
    kept.writePins(file, &try kit.pins.getUntracked());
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
    kept.writeBook(file, &book);
    c.g_key_file_set_integer(file, "maps", "data", Session.data_version);
    const back = Session.readBook(file);
    try t.expectEqual(2, back.saved.len);
    try t.expectEqual(2, back.saved.slice()[0].id);
    try t.expectEqualStrings("Two", back.saved.slice()[0].place.name.text());
    try t.expectEqual(3, back.saved.slice()[1].id);
    try t.expectEqual(4, back.next_id);
    var whole = Session.checkOf(file);
    _ = kept.bookFrom(&whole);
    try t.expect(!whole.bad);
    // A file someone edited so two saves claim one number: which is which cannot be known.
    c.g_key_file_set_uint64(file, "world.place.1", "id", 2);
    var twice = Session.checkOf(file);
    _ = kept.bookFrom(&twice);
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
fn expectLeftAlone(bytes: []const u8, why: Saving) !void {
    const tmp = try Tmp.make(bytes);
    defer tmp.done();
    var r: world.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    var session: Session = .{ .app = &r.app, .path = c.g_strdup(tmp.path) };
    defer session.deinit();
    _ = try session.restore();
    try session.watch();
    try t.expectEqual(why, try r.app.saving.now.getUntracked());
    try t.expect(session.locked());
    try r.app.layout.sidebar.set(!try r.app.layout.sidebar.getUntracked());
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
        try t.expectEqual(.fine, try r.app.saving.now.getUntracked());
        try t.expect(!r.app.saving.offline_forced);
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
    try t.expectEqual(.fine, try r.app.saving.now.getUntracked());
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
        try t.expectEqual(.damaged, try r.app.saving.now.getUntracked());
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
    try t.expect(r.app.saving.offline_forced);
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
    try t.expectEqual(.unreadable, try r.app.saving.now.getUntracked());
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
    try b.app.layout.sidebar.set(false);
    second.write();
    try t.expectEqual(0, second.writes);
    try t.expectEqual(.changed_elsewhere, try b.app.saving.now.getUntracked());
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
    try t.expectEqual(.fine, try a.app.saving.now.getUntracked());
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
    try t.expectEqual(.fine, try r.app.saving.now.getUntracked());
    try t.expect(c.g_file_set_contents(tmp.path, new_file.ptr, new_file.len, null) != 0);
    session.write();
    try t.expectEqual(0, session.writes);
    try t.expectEqual(.changed_elsewhere, try r.app.saving.now.getUntracked());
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
    try t.expectEqual(.not_written, try r.app.saving.now.getUntracked());
    try t.expect(!session.locked());
    try expectFile(tmp.path, new_file);
    try t.expectEqual(1, tmp.count());
    try t.expectEqual(0, std.c.chmod(tmp.dir, 0o700));
    session.write();
    try t.expectEqual(1, session.writes);
    try t.expectEqual(.fine, try r.app.saving.now.getUntracked());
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
    const read = try r.app.saving.in_file.getUntracked();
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
    var saving = try r.app.saving.now.getUntracked();
    try t.expectEqual(.not_written, saving);
    try t.expectEqual(read.pins, (try r.app.saving.in_file.getUntracked()).pins);
    try t.expectEqualStrings("\u{2605} Saved", std.mem.span(saving.savedLabel(true)));
    try t.expectEqualStrings("\u{2605} Not saved yet", std.mem.span(saving.savedLabel(fresh < read.pins)));
    try t.expectEqualStrings("Not saved yet", saving.keptWords(false, "Saved pin"));
    try t.expectEqual(0, std.c.chmod(tmp.dir, 0o700));
    session.write();
    saving = try r.app.saving.now.getUntracked();
    try t.expect(fresh < (try r.app.saving.in_file.getUntracked()).pins);
    try t.expectEqualStrings("\u{2605} Saved", std.mem.span(saving.savedLabel(false)));
    // Under a lock a thing of the file is still saved, and a new one is kept here only.
    const locked: Saving = .damaged;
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
    try t.expectEqual(.no_copy, try r.app.saving.now.getUntracked());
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
        try t.expectEqual(.fine, try r.app.saving.now.getUntracked());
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
        try t.expectEqual(.fine, try r.app.saving.now.getUntracked());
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
    try t.expectEqual(.fine, try r.app.saving.now.getUntracked());
    try t.expectEqualDeep(before, try r.app.guides.store.getUntracked());
    try t.expectEqual(guides.max_entries, (try r.app.world.book.getUntracked()).saved.len);
}
