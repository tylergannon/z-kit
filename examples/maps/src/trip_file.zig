//! Reads and writes the trip file on disk. The text format itself is in trip.zig.
//!
//! The file lives beside the session file. `ZKIT_MAPS_TRIP=<path>` moves it and
//! `ZKIT_MAPS_TRIP=none` turns it off; with `ZKIT_MAPS_STATE=none` and no trip
//! path given there is no trip file either.
//!
//! Beside the trip file sits a draft, `<trip file>.draft`: the trip as it
//! stands, written a moment after each change, so closing the app loses
//! nothing. Save and Reopen still mean the trip file. The draft names the trip
//! file it grew from (`base=`, a number made from that file's bytes); when the
//! trip file on disk is no longer that one, the file is newer news than the
//! draft and is what opens.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const trip = @import("trip.zig");

pub const Error = error{ NoFile, Unreadable, NotATrip, WriteFailed };

/// Where the trip is kept, or null when saving is switched off. Free with `g_free`.
pub fn defaultPath() ?[*:0]u8 {
    const chosen = c.g_getenv("ZKIT_MAPS_TRIP");
    if (chosen != null) return if (std.mem.eql(u8, std.mem.span(chosen), "none")) null else c.g_strdup(chosen);
    const session = c.g_getenv("ZKIT_MAPS_STATE");
    if (session != null) {
        if (std.mem.eql(u8, std.mem.span(session), "none")) return null;
        const dir = c.g_path_get_dirname(session);
        defer c.g_free(dir);
        return c.g_build_filename(dir, "trip.zktrip", @as(?*anyopaque, null));
    }
    return c.g_build_filename(c.g_get_user_state_dir(), "z-kit-maps", "trip.zktrip", @as(?*anyopaque, null));
}

pub fn load(path: [*:0]const u8) Error!trip.Trip {
    var bytes: [*c]u8 = null;
    var len: c.gsize = 0;
    var err: [*c]c.GError = null;
    if (c.g_file_get_contents(path, &bytes, &len, &err) == 0) {
        defer c.g_error_free(err);
        return if (c.g_error_matches(err, c.g_file_error_quark(), c.G_FILE_ERROR_NOENT) != 0) error.NoFile else error.Unreadable;
    }
    defer c.g_free(bytes);
    return trip.parseFile(bytes[0..len]);
}

/// Writes the trip file. Returns the number that names what was written, for the draft.
pub fn save(path: [*:0]const u8, value: *const trip.Trip) Error!u64 {
    var buf: [trip.file_capacity]u8 = undefined;
    const bytes = trip.writeFile(&buf, value) catch return error.WriteFailed;
    try put(path, bytes);
    return std.hash.Wyhash.hash(0, bytes) | 1;
}

fn put(path: [*:0]const u8, bytes: []const u8) Error!void {
    const dir = c.g_path_get_dirname(path);
    defer c.g_free(dir);
    _ = c.g_mkdir_with_parents(dir, 0o700);
    // glib writes a temporary file and renames it, so a crash never leaves half a trip.
    if (c.g_file_set_contents(path, bytes.ptr, @intCast(bytes.len), null) == 0) return error.WriteFailed;
}

/// The number naming the trip file as it is on disk now (0: there is none).
pub fn baseOf(path: [*:0]const u8) u64 {
    var bytes: [*c]u8 = null;
    var len: c.gsize = 0;
    if (c.g_file_get_contents(path, &bytes, &len, null) == 0) return 0;
    defer c.g_free(bytes);
    return std.hash.Wyhash.hash(0, bytes[0..len]) | 1;
}

/// The trip to start with, and the number naming the trip file as it was found (0: there is none).
pub const Opened = struct { trip: ?trip.Trip, base: u64 };

/// What to open at the start: the draft, when it grew from the trip file that
/// is on disk now; otherwise the trip file. A draft is never an error: one
/// that cannot be read is as good as none.
pub fn open(path: [*:0]const u8) Error!Opened {
    var base: u64 = 0;
    var from_file: Error!trip.Trip = error.NoFile;
    var bytes: [*c]u8 = null;
    var len: c.gsize = 0;
    if (c.g_file_get_contents(path, &bytes, &len, null) != 0) {
        defer c.g_free(bytes);
        base = std.hash.Wyhash.hash(0, bytes[0..len]) | 1;
        from_file = trip.parseFile(bytes[0..len]);
    } else if (c.g_file_test(path, c.G_FILE_TEST_EXISTS) != 0) from_file = error.Unreadable;
    if (draftOf(path)) |found| if (found.base == base) return .{ .trip = found.trip, .base = base };
    const value = from_file catch |err| switch (err) {
        error.NoFile => return .{ .trip = null, .base = base },
        else => return err,
    };
    return .{ .trip = value, .base = base };
}

const DraftFile = struct { trip: trip.Trip, base: u64 };

fn draftOf(path: [*:0]const u8) ?DraftFile {
    const beside = c.g_strconcat(path, ".draft", @as(?*anyopaque, null));
    defer c.g_free(beside);
    var bytes: [*c]u8 = null;
    var len: c.gsize = 0;
    if (c.g_file_get_contents(beside, &bytes, &len, null) == 0) return null;
    defer c.g_free(bytes);
    return parseDraft(bytes[0..len]);
}

fn parseDraft(bytes: []const u8) ?DraftFile {
    const value = trip.parseFile(bytes) catch return null;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "base=")) continue;
        return .{ .trip = value, .base = std.fmt.parseInt(u64, std.mem.trimEnd(u8, line[5..], "\r"), 10) catch return null };
    }
    return null;
}

fn writeDraft(buf: []u8, value: *const trip.Trip, base: u64) ![]const u8 {
    const body = try trip.writeFile(buf, value);
    const tail = try std.fmt.bufPrint(buf[body.len..], "base={d}\n", .{base});
    return buf[0 .. body.len + tail.len];
}

/// Writes the draft beside the trip file at `path`.
pub fn saveDraft(path: [*:0]const u8, value: *const trip.Trip, base: u64) void {
    var buf: [trip.file_capacity + 32]u8 = undefined;
    const bytes = writeDraft(&buf, value, base) catch return;
    const beside = c.g_strconcat(path, ".draft", @as(?*anyopaque, null));
    defer c.g_free(beside);
    put(beside, bytes) catch |err| std.log.warn("the trip draft was not written: {t}", .{err});
}

/// Keeps the draft up to date: one write a moment after a burst of changes to
/// the trip, and one at the end if a change is still waiting. The map moving
/// about is not a change to the trip and writes nothing.
pub const Draft = struct {
    trips: *trip.Trips,
    /// Owned. Null when saving is switched off.
    path: ?[*:0]u8,
    timer: c.guint = 0,
    listener: ?g.ImmediateEffect = null,

    pub fn init(trips: *trip.Trips) Draft {
        return .{ .trips = trips, .path = defaultPath() };
    }

    /// Call after the first trip is open, so opening it is not itself written back.
    pub fn watch(self: *Draft, owner: g.Owner) !void {
        if (self.path == null) return;
        self.listener = try g.ImmediateEffect.new(owner, self, changed);
    }

    pub fn deinit(self: *Draft) void {
        if (self.listener) |listener| listener.deinit();
        self.listener = null;
        if (self.timer != 0) {
            _ = c.g_source_remove(self.timer);
            self.timer = 0;
            self.write();
        }
        if (self.path) |path| c.g_free(path);
    }

    // Track the active document without copying it. Arm synchronously so
    // shutdown can flush even when the executor gets no further turn.
    fn changed(self: *Draft) anyerror!void {
        const doc = try self.trips.current.get() orelse return;
        var guard = try doc.store.read();
        guard.deinit();
        if (self.listener == null) return; // initial subscription
        if (self.timer == 0) self.timer = c.g_timeout_add(400, onTimer, self);
    }

    fn onTimer(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Draft = @ptrCast(@alignCast(data.?));
        self.timer = 0;
        self.write();
        return 0;
    }

    fn write(self: *Draft) void {
        const path = self.path orelse return;
        const doc = (self.trips.current.getUntracked() catch return) orelse return;
        const value = doc.store.getUntracked() catch return;
        saveDraft(path, &value, self.trips.file_base);
    }
};

test "a draft carries the trip, the road chosen and the trip file it grew from" {
    var value: trip.Trip = .{ .name = trip.text(trip.Name, "Paris"), .mode = .{ .driving = .{} }, .way = .{ .road = 77, .visits = 5 } };
    try value.stops.append(.{ .id = 1, .place = trip.Stop.no_place, .spot = true, .lat = 48.85837, .lon = 2.294481, .label = trip.text(trip.Label, "Eiffel Tower") });
    var buf: [trip.file_capacity + 32]u8 = undefined;
    const back = parseDraft(try writeDraft(&buf, &value, 991)).?;
    try std.testing.expectEqual(991, back.base);
    try std.testing.expectEqual(77, back.trip.way.road);
    try std.testing.expectEqual(.driving, std.meta.activeTag(back.trip.mode));
    try std.testing.expectEqualStrings("Eiffel Tower", back.trip.stops.slice()[0].label.slice());
    // A trip file is not a draft: it names no file it grew from.
    try std.testing.expect(parseDraft(try trip.writeFile(&buf, &value)) == null);
}
