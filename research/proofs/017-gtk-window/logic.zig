//! Helpers with no GTK in them, so they can be tested without a display.
const std = @import("std");

/// True when `text` contains `query`, ignoring ASCII case. An empty query
/// matches everything.
pub fn matches(text: []const u8, query: []const u8) bool {
    if (query.len > text.len) return false;
    for (0..text.len - query.len + 1) |at| {
        if (std.ascii.eqlIgnoreCase(text[at..][0..query.len], query)) return true;
    }
    return false;
}

pub fn upper(text: []u8) void {
    for (text) |*byte| byte.* = std.ascii.toUpper(byte.*);
}

/// A byte that continues a UTF-8 character instead of starting one.
fn continues(byte: u8) bool {
    return byte & 0xC0 == 0x80;
}

/// GTK counts text positions in characters. Zig slices count bytes.
pub fn chars(text: []const u8) c_int {
    var n: c_int = 0;
    for (text) |byte| n += @intFromBool(!continues(byte));
    return n;
}

/// The one replacement that turns `old` into `new`: remove `removed`
/// characters at `start`, then insert `inserted` there. Positions are in
/// characters. `inserted` is a slice of `new`.
pub const Edit = struct { start: c_int, removed: c_int, inserted: []const u8 };

/// Null when the two texts are equal.
pub fn diff(old: []const u8, new: []const u8) ?Edit {
    if (std.mem.eql(u8, old, new)) return null;
    const shorter = @min(old.len, new.len);
    var head: usize = 0;
    while (head < shorter and old[head] == new[head]) head += 1;
    // Never cut a character in half.
    while (head > 0 and ((head < old.len and continues(old[head])) or (head < new.len and continues(new[head])))) head -= 1;
    var tail: usize = 0;
    while (tail < shorter - head and old[old.len - 1 - tail] == new[new.len - 1 - tail]) tail += 1;
    while (tail > 0 and continues(old[old.len - tail])) tail -= 1;
    return .{
        .start = chars(old[0..head]),
        .removed = chars(old[head .. old.len - tail]),
        .inserted = new[head .. new.len - tail],
    };
}

/// Where a position ends up after `edit`, so the program can check what the
/// toolkit did with the cursor. A position inside the removed text moves to
/// the end of the inserted text.
pub fn follow(position: c_int, edit: Edit) c_int {
    if (position <= edit.start) return position;
    const added = chars(edit.inserted);
    if (position >= edit.start + edit.removed) return position - edit.removed + added;
    return edit.start + added;
}

const adjectives = [_][]const u8{ "red", "green", "blue", "amber", "violet", "grey", "pale", "dark", "bright", "quiet" };
const nouns = [_][]const u8{ "pear", "plum", "apple", "cherry", "quince", "fig", "lemon", "melon", "peach", "olive", "grape" };

/// A title a person can filter on: "red pear 0", "green plum 1", ...
pub fn makeTitle(gpa: std.mem.Allocator, id: u32) ![:0]u8 {
    return gpa.printSentinel("{s} {s} {d}", .{ adjectives[id % adjectives.len], nouns[id % nouns.len], id }, 0);
}

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

test "an empty query matches everything and case is ignored" {
    try expect(matches("red pear 0", ""));
    try expect(matches("red pear 0", "PEAR"));
    try expect(!matches("red pear 0", "plum"));
}

test "equal texts need no edit" {
    try expectEqual(@as(?Edit, null), diff("same", "same"));
}

test "typing one letter at the end is one insert" {
    const e = diff("HELL", "HELLo").?;
    try expectEqual(@as(c_int, 4), e.start);
    try expectEqual(@as(c_int, 0), e.removed);
    try expectEqualStrings("o", e.inserted);
}

test "upper-casing the last letter replaces one character" {
    const e = diff("HELLo", "HELLO").?;
    try expectEqual(@as(c_int, 4), e.start);
    try expectEqual(@as(c_int, 1), e.removed);
    try expectEqualStrings("O", e.inserted);
}

test "a change in the middle keeps both ends" {
    const e = diff("red pear", "red plum").?;
    try expectEqual(@as(c_int, 5), e.start);
    try expectEqual(@as(c_int, 3), e.removed);
    try expectEqualStrings("lum", e.inserted);
}

test "a repeated letter is not counted in both ends" {
    const e = diff("aa", "a").?;
    try expectEqual(@as(c_int, 1), e.removed);
    try expectEqualStrings("", e.inserted);
}

test "positions are characters and a character is never cut" {
    // é is C3 A9 and è is C3 A8: one shared byte, which must not be kept.
    const e = diff("caf\xC3\xA9 au lait", "caf\xC3\xA8 au lait").?;
    try expectEqual(@as(c_int, 3), e.start);
    try expectEqual(@as(c_int, 1), e.removed);
    try expectEqualStrings("\xC3\xA8", e.inserted);
    try expectEqual(@as(c_int, 4), chars("caf\xC3\xA9"));
}

test "a cursor follows text inserted before it and stays put otherwise" {
    const e = diff("red pear", "dark red pear").?;
    try expectEqual(@as(c_int, 8), follow(3, e));
    try expectEqual(@as(c_int, 0), follow(0, e));
    const cut = diff("red pear", "red").?;
    try expectEqual(@as(c_int, 3), follow(6, cut));
}

test "titles" {
    const t = try makeTitle(std.testing.allocator, 12);
    defer std.testing.allocator.free(t);
    try expectEqualStrings("blue plum 12", t);
}
