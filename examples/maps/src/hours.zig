//! Reads the common forms of OpenStreetMap `opening_hours` and answers "open now?".
//!
//! Understood: `24/7`, `Mo-Fr 07:00-17:00; Sa,Su 08:00-16:00`, several time ranges
//! in a day, ranges that run past midnight, and `off`. A later rule replaces an
//! earlier one for the days it names. Anything else (months, holidays, sunrise,
//! week numbers, comments) makes the whole value `unknown`: the app then shows the
//! raw text and never guesses.
const std = @import("std");

/// A moment in the map's local week. Monday is day 0.
pub const Moment = struct {
    day: u8 = 0,
    minute: u16 = 0,
};

pub const Status = union(enum) {
    unknown,
    always_open,
    /// Open now; closes at this minute of `day`.
    open: Moment,
    /// Closed now; next opens at this moment.
    closed: Moment,
    /// Closed every day this week.
    closed_all_week,
};

const Span = struct { from: u16, to: u16 }; // minutes; `to` may pass 1440 into the next day
const Day = struct {
    spans: [4]Span = undefined,
    len: u8 = 0,
};
/// Splits on ";" (a rule that replaces a day's hours) and on a comma that is
/// followed by a new day name after some times (a rule that adds to them).
const RuleIterator = struct {
    text: []const u8,
    at: usize = 0,
    additional: bool = false,

    const Found = struct { rule: []const u8, additional: bool };

    fn next(it: *RuleIterator) ?Found {
        if (it.at > it.text.len) return null;
        const start = it.at;
        const this_additional = it.additional;
        var seen_digit = false;
        var i = start;
        while (i < it.text.len) : (i += 1) {
            const ch = it.text[i];
            if (std.ascii.isDigit(ch)) seen_digit = true;
            if (ch == ';') {
                it.additional = false;
                break;
            }
            if (ch == ',' and seen_digit) {
                const rest = std.mem.trimStart(u8, it.text[i + 1 ..], " ");
                if (rest.len != 0 and std.ascii.isAlphabetic(rest[0])) {
                    it.additional = true;
                    break;
                }
            }
        }
        it.at = i + 1;
        return .{ .rule = std.mem.trim(u8, it.text[start..i], " "), .additional = this_additional };
    }
};

pub const Week = struct {
    days: [7]Day = @splat(.{}),
    always: bool = false,

    pub fn parse(raw: []const u8) ?Week {
        var week: Week = .{};
        const text = std.mem.trim(u8, raw, " ");
        if (text.len == 0) return null;
        if (std.mem.eql(u8, text, "24/7")) return .{ .always = true };
        var rules: RuleIterator = .{ .text = text };
        while (rules.next()) |found| {
            const rule = found.rule;
            if (rule.len == 0) continue;
            // Split "days times": the day part is everything before the first digit or "off".
            var split: usize = 0;
            while (split < rule.len and !std.ascii.isDigit(rule[split])) split += 1;
            var day_part = std.mem.trim(u8, rule[0..split], " ");
            const time_part = std.mem.trim(u8, rule[split..], " ");
            var off = false;
            for ([_][]const u8{ "off", "closed" }) |word| {
                if (std.mem.endsWith(u8, day_part, word) and time_part.len == 0) {
                    off = true;
                    day_part = std.mem.trim(u8, day_part[0 .. day_part.len - word.len], " ");
                }
            }
            var chosen: [7]bool = @splat(day_part.len == 0);
            if (day_part.len != 0) {
                var items = std.mem.splitScalar(u8, day_part, ',');
                while (items.next()) |item_raw| {
                    const item = std.mem.trim(u8, item_raw, " ");
                    if (item.len == 2) {
                        chosen[dayIndex(item) orelse return null] = true;
                    } else if (item.len == 5 and item[2] == '-') {
                        const first = dayIndex(item[0..2]) orelse return null;
                        const last = dayIndex(item[3..5]) orelse return null;
                        var d = first;
                        while (true) : (d = (d + 1) % 7) {
                            chosen[d] = true;
                            if (d == last) break;
                        }
                    } else return null;
                }
            }
            var day: Day = .{};
            if (!off) {
                if (time_part.len == 0) return null;
                var spans = std.mem.splitScalar(u8, time_part, ',');
                while (spans.next()) |span_raw| {
                    const span = std.mem.trim(u8, span_raw, " ");
                    const dash = std.mem.indexOfScalar(u8, span, '-') orelse return null;
                    const from = clock(span[0..dash]) orelse return null;
                    var to = clock(span[dash + 1 ..]) orelse return null;
                    if (from >= 1440) return null;
                    if (to <= from) to += 1440;
                    if (day.len == day.spans.len) return null;
                    day.spans[day.len] = .{ .from = from, .to = to };
                    day.len += 1;
                }
            }
            for (chosen, &week.days) |yes, *slot| if (yes) {
                if (!found.additional) {
                    slot.* = day;
                    continue;
                }
                // "Mo-Su 09:00-14:30, We-Mo 17:00-21:00": the second rule adds hours.
                for (day.spans[0..day.len]) |span| {
                    if (slot.len == slot.spans.len) return null;
                    slot.spans[slot.len] = span;
                    slot.len += 1;
                }
            };
        }
        return week;
    }

    pub fn status(week: *const Week, now: Moment) Status {
        if (week.always) return .always_open;
        const minute = now.minute;
        // A span that started yesterday may still be running after midnight.
        const yesterday = week.days[(now.day + 6) % 7];
        for (yesterday.spans[0..yesterday.len]) |span| {
            if (span.to > 1440 and minute < span.to - 1440) return .{ .open = .{ .day = now.day, .minute = span.to - 1440 } };
        }
        const today = week.days[now.day];
        for (today.spans[0..today.len]) |span| {
            if (minute >= span.from and minute < span.to) {
                if (span.to > 1440) return .{ .open = .{ .day = (now.day + 1) % 7, .minute = span.to - 1440 } };
                // Midnight closing that the next day's midnight opening continues is not a close.
                if (span.to == 1440 and span.from == 0) {
                    var all = true;
                    for (week.days) |d| {
                        if (!(d.len == 1 and d.spans[0].from == 0 and d.spans[0].to == 1440)) all = false;
                    }
                    if (all) return .always_open;
                }
                return .{ .open = .{ .day = now.day, .minute = span.to } };
            }
        }
        var best: ?u16 = null;
        for (today.spans[0..today.len]) |span| {
            if (span.from > minute and (best == null or span.from < best.?)) best = span.from;
        }
        if (best) |from| return .{ .closed = .{ .day = now.day, .minute = from } };
        for (1..8) |ahead| {
            const d: u8 = @intCast((now.day + ahead) % 7);
            const day = week.days[d];
            var first: ?u16 = null;
            for (day.spans[0..day.len]) |span| {
                if (first == null or span.from < first.?) first = span.from;
            }
            if (first) |from| return .{ .closed = .{ .day = d, .minute = from } };
        }
        return .closed_all_week;
    }
};

fn dayIndex(code: []const u8) ?u8 {
    const codes = [_][]const u8{ "Mo", "Tu", "We", "Th", "Fr", "Sa", "Su" };
    for (codes, 0..) |c, i| if (std.mem.eql(u8, code, c)) return @intCast(i);
    return null;
}

fn clock(text: []const u8) ?u16 {
    const t = std.mem.trim(u8, text, " ");
    if (t.len != 5 or t[2] != ':') return null;
    const h = std.fmt.parseInt(u16, t[0..2], 10) catch return null;
    const m = std.fmt.parseInt(u16, t[3..5], 10) catch return null;
    if (h > 24 or m > 59 or (h == 24 and m != 0)) return null;
    return h * 60 + m;
}

const day_names = [_][]const u8{ "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" };

fn writeClock(buf: []u8, minute: u16) []const u8 {
    const h24 = (minute / 60) % 24;
    const m = minute % 60;
    const h12 = if (h24 % 12 == 0) 12 else h24 % 12;
    const half: []const u8 = if (h24 < 12) "AM" else "PM";
    return if (m == 0)
        std.mem.print(buf, "{d} {s}", .{ h12, half }) catch ""
    else
        std.mem.print(buf, "{d}:{d:0>2} {s}", .{ h12, m, half }) catch "";
}

/// One line for a place card: "Open · Closes 6 PM". Null when the hours are not understood.
pub fn describe(buf: []u8, raw: []const u8, now: Moment) ?struct { open: bool, text: []const u8 } {
    const week = Week.parse(raw) orelse return null;
    var time: [16]u8 = undefined;
    return switch (week.status(now)) {
        .unknown => null,
        .always_open => .{ .open = true, .text = "Open 24 hours" },
        .open => |until| .{ .open = true, .text = std.mem.print(buf, "Open \u{00B7} Closes {s}", .{writeClock(&time, until.minute)}) catch return null },
        .closed => |next| .{
            .open = false,
            .text = (if (next.day == now.day and next.minute > now.minute)
                std.mem.print(buf, "Closed \u{00B7} Opens {s}", .{writeClock(&time, next.minute)})
            else
                std.mem.print(buf, "Closed \u{00B7} Opens {s} {s}", .{ day_names[next.day], writeClock(&time, next.minute) })) catch return null,
        },
        .closed_all_week => .{ .open = false, .text = "Closed" },
    };
}

fn expectLine(expected: ?[]const u8, raw: []const u8, day: u8, hour: u16, minute: u16) !void {
    var buf: [64]u8 = undefined;
    const got = describe(&buf, raw, .{ .day = day, .minute = hour * 60 + minute });
    if (expected) |text| try std.testing.expectEqualStrings(text, got.?.text) else try std.testing.expect(got == null);
}

test "open and closed lines" {
    const weekdays = "Mo-Fr 07:00-17:00; Sa,Su 08:00-16:00";
    try expectLine("Open \u{00B7} Closes 5 PM", weekdays, 1, 14, 30);
    try expectLine("Closed \u{00B7} Opens 7 AM", weekdays, 1, 6, 0);
    try expectLine("Closed \u{00B7} Opens Sat 8 AM", weekdays, 4, 18, 0);
    try expectLine("Open 24 hours", "24/7", 3, 3, 0);
    try expectLine("Open 24 hours", "Mo-Su 00:00-24:00", 3, 3, 0);
    try expectLine("Open \u{00B7} Closes 9 PM", "10:00-21:00", 6, 20, 59);
    try expectLine("Closed \u{00B7} Opens Mon 10 AM", "10:00-21:00", 6, 21, 0);
}

test "past midnight, split days and days off" {
    const bar = "Mo-Th 16:00-00:00; Fr,Sa 16:00-02:30; Su off";
    try expectLine("Open \u{00B7} Closes 2:30 AM", bar, 4, 23, 0);
    try expectLine("Open \u{00B7} Closes 2:30 AM", bar, 5, 1, 0); // still Friday's night
    try expectLine("Closed \u{00B7} Opens 4 PM", bar, 5, 3, 0);
    try expectLine("Closed \u{00B7} Opens Mon 4 PM", bar, 6, 12, 0);
    try expectLine("Open \u{00B7} Closes 12 AM", bar, 0, 22, 0);
    const lunch = "Tu-Su 11:00-14:00,17:00-21:00";
    try expectLine("Closed \u{00B7} Opens 5 PM", lunch, 2, 15, 0);
    try expectLine("Closed \u{00B7} Opens Tue 11 AM", lunch, 0, 12, 0);
    // A later rule replaces an earlier one for its days.
    try expectLine("Closed \u{00B7} Opens Tue 9 AM", "Mo-Su 09:00-17:00; Mo off", 0, 10, 0);
}

test "a comma before a new day adds hours instead of replacing them" {
    const brunch_and_dinner = "Mo-Su 09:00-14:30, We-Mo 17:00-21:00";
    try expectLine("Open \u{00B7} Closes 9 PM", brunch_and_dinner, 4, 18, 30);
    try expectLine("Closed \u{00B7} Opens 5 PM", brunch_and_dinner, 4, 15, 0);
    // Tuesday has brunch only.
    try expectLine("Closed \u{00B7} Opens Wed 9 AM", brunch_and_dinner, 1, 18, 30);
    try expectLine("Open \u{00B7} Closes 2:30 PM", brunch_and_dinner, 1, 10, 0);
}

test "never guess" {
    try expectLine(null, "sunrise-sunset", 1, 12, 0);
    try expectLine(null, "Mo-Fr 07:00-17:00; PH off", 1, 12, 0);
    try expectLine(null, "Apr-Oct: Mo-Su 10:00-18:00", 1, 12, 0);
    try expectLine(null, "Mo-Fr 07:00+", 1, 12, 0);
    try expectLine(null, "", 1, 12, 0);
}
