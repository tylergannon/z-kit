const std = @import("std");
const LatLon = @import("types.zig").LatLon;

pub const TrackPoint = struct {
    at: LatLon,
    elapsed_s: f64, // Seconds from the start of the recording or simulation.
};

/// Interpolates a recorded or synthetic track with samples ordered by
/// elapsed_s. Requests outside the track clamp to its first or last fix.
pub fn playbackPoint(track: []const TrackPoint, elapsed_s: f64) ?LatLon {
    if (track.len == 0 or !std.math.isFinite(elapsed_s)) return null;
    var lo: usize = 0;
    var hi = track.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (track[mid].elapsed_s <= elapsed_s) lo = mid + 1 else hi = mid;
    }
    if (lo == 0) return track[0].at;
    if (lo == track.len) return track[lo - 1].at;
    const left = track[lo - 1];
    const right = track[lo];
    const t = (elapsed_s - left.elapsed_s) / (right.elapsed_s - left.elapsed_s);
    const delta_lon = @mod(right.at.lon - left.at.lon + 180, 360) - 180;
    return .{
        .lat = left.at.lat + (right.at.lat - left.at.lat) * t,
        .lon = @mod(left.at.lon + delta_lon * t + 180, 360) - 180,
    };
}

/// Writes GPX 1.1 to a caller-owned writer. Supply the track's Unix start
/// time to include UTC timestamps. Caller controls flushing and file lifetime.
pub fn writeGpx(w: *std.Io.Writer, name: []const u8, track: []const TrackPoint, unix_start_s: ?u64) !void {
    const max_unix_ms: u64 = 253402300799999; // Last millisecond of UTC year 9999.
    const start = unix_start_s orelse 0;
    if (start > max_unix_ms / 1000) return error.InvalidTimestamp;
    if (!std.unicode.utf8ValidateSlice(name)) return error.InvalidTrackName;
    var codepoints = (try std.unicode.Utf8View.init(name)).iterator();
    while (codepoints.nextCodepoint()) |cp| {
        if ((cp < 0x20 and cp != 9 and cp != 10 and cp != 13) or cp == 0xfffe or cp == 0xffff) {
            return error.InvalidTrackName;
        }
    }
    var prev: f64 = 0;
    for (track) |fix| {
        if (!fix.at.valid() or !std.math.isFinite(fix.elapsed_s) or fix.elapsed_s < prev) return error.InvalidTrackPoint;
        prev = fix.elapsed_s;
        const max_elapsed_ms: f64 = @floatFromInt(max_unix_ms - start * 1000);
        if (unix_start_s != null and @round(fix.elapsed_s * 1000) > max_elapsed_ms) return error.InvalidTimestamp;
    }

    try w.writeAll(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" ++
            "<gpx xmlns=\"http://www.topografix.com/GPX/1/1\" version=\"1.1\" creator=\"Z-Kit Maps\">\n<trk><name>",
    );
    for (name) |byte| switch (byte) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        '\'' => try w.writeAll("&apos;"),
        else => try w.writeByte(byte),
    };
    try w.writeAll("</name><trkseg>\n");
    for (track) |fix| {
        try w.print("<trkpt lat=\"{d:.8}\" lon=\"{d:.8}\">", .{ fix.at.lat, fix.at.lon });
        if (unix_start_s != null) {
            const millis = start * 1000 + @as(u64, @intFromFloat(@round(fix.elapsed_s * 1000)));
            const epoch: std.time.epoch.EpochSeconds = .{ .secs = millis / 1000 };
            const yd = epoch.getEpochDay().calculateYearDay();
            const md = yd.calculateMonthDay();
            const time = epoch.getDaySeconds();
            try w.print("<time>{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z</time>", .{
                yd.year,                md.month.numeric(),        @as(u8, md.day_index) + 1,
                time.getHoursIntoDay(), time.getMinutesIntoHour(), time.getSecondsIntoMinute(),
                millis % 1000,
            });
        }
        try w.writeAll("</trkpt>\n");
    }
    try w.writeAll("</trkseg></trk>\n</gpx>\n");
}
