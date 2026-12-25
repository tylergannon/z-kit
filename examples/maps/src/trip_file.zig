//! Reads and writes the trip file on disk. The text format itself is in trip.zig.
//!
//! The file lives beside the session file. `ZKIT_MAPS_TRIP=<path>` moves it and
//! `ZKIT_MAPS_TRIP=none` turns it off; with `ZKIT_MAPS_STATE=none` and no trip
//! path given there is no trip file either.
const std = @import("std");
const c = @import("c");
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

pub fn save(path: [*:0]const u8, value: *const trip.Trip) Error!void {
    var buf: [trip.file_capacity]u8 = undefined;
    const bytes = trip.writeFile(&buf, value) catch return error.WriteFailed;
    const dir = c.g_path_get_dirname(path);
    defer c.g_free(dir);
    _ = c.g_mkdir_with_parents(dir, 0o700);
    // glib writes a temporary file and renames it, so a crash never leaves half a trip.
    if (c.g_file_set_contents(path, bytes.ptr, @intCast(bytes.len), null) == 0) return error.WriteFailed;
}
