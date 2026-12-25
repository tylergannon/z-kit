//! Keeps `App.now` at the current time in Portland, where every place on this map
//! is. Open/closed lines derive from that signal, so they change on their own as
//! the minutes pass.
//!
//! `ZKIT_MAPS_NOW="Fri 19:30"` pins the time, for screenshots and tests.
const std = @import("std");
const c = @import("c");
const state = @import("../state.zig");
const hours = @import("hours.zig");

pub const Clock = struct {
    app: *state.App,
    zone: ?*c.GTimeZone,
    fixed: ?hours.Moment,
    timer: c.guint = 0,

    /// `clock` must stay at this address until `deinit`: the timer points at it.
    pub fn start(clock: *Clock, app: *state.App) !void {
        const pinned = c.g_getenv("ZKIT_MAPS_NOW");
        clock.* = .{
            .app = app,
            // Null when the system has no time zone data. Then no time is published
            // and the app shows plain hours instead of guessing "open".
            .zone = c.g_time_zone_new_identifier("America/Los_Angeles"),
            .fixed = if (pinned != null) parse(std.mem.span(pinned)) else null,
        };
        try clock.tick();
        if (clock.fixed == null and clock.zone != null) clock.timer = c.g_timeout_add_seconds(15, onTimer, clock);
    }

    pub fn deinit(clock: *Clock) void {
        if (clock.timer != 0) _ = c.g_source_remove(clock.timer);
        if (clock.zone) |zone| c.g_time_zone_unref(zone);
        clock.* = undefined;
    }

    fn read(clock: *const Clock) ?hours.Moment {
        if (clock.fixed) |moment| return moment;
        const zone = clock.zone orelse return null;
        const time = c.g_date_time_new_now(zone) orelse return null;
        defer c.g_date_time_unref(time);
        return .{
            .day = @intCast(c.g_date_time_get_day_of_week(time) - 1),
            .minute = @intCast(c.g_date_time_get_hour(time) * 60 + c.g_date_time_get_minute(time)),
        };
    }

    fn tick(clock: *Clock) !void {
        const now = clock.read();
        if (!std.meta.eql(try clock.app.browse.now.getUntracked(), now)) try clock.app.browse.now.set(now);
    }

    fn onTimer(data: ?*anyopaque) callconv(.c) c.gboolean {
        const clock: *Clock = @ptrCast(@alignCast(data.?));
        clock.tick() catch |err| std.log.err("maps clock: {t}", .{err});
        return 1;
    }
};

/// "Fri 19:30" → a moment. Null for anything else.
pub fn parse(text: []const u8) ?hours.Moment {
    const names = [_][]const u8{ "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" };
    if (text.len < 8 or text[3] != ' ') return null;
    const day = for (names, 0..) |name, i| {
        if (std.ascii.eqlIgnoreCase(name, text[0..3])) break i;
    } else return null;
    const colon = std.mem.indexOfScalar(u8, text[4..], ':') orelse return null;
    const hour = std.fmt.parseInt(u16, text[4..][0..colon], 10) catch return null;
    const minute = std.fmt.parseInt(u16, text[4..][colon + 1 ..], 10) catch return null;
    if (hour > 23 or minute > 59) return null;
    return .{ .day = @intCast(day), .minute = hour * 60 + minute };
}

test "a pinned time parses, nonsense does not" {
    try std.testing.expectEqual(hours.Moment{ .day = 4, .minute = 19 * 60 + 30 }, parse("Fri 19:30").?);
    try std.testing.expectEqual(null, parse("Friday evening"));
    try std.testing.expectEqual(null, parse("Fri 25:00"));
}
