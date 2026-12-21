//! No GTK here. The store version of the state and the control must agree
//! after every command, and both must do what `PASS.md` says.
const std = @import("std");
const S = @import("state_store");
const P = @import("state_plain");
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

fn same(s: *S.State, p: *P.State) !void {
    try expectEqual(P.count(p), S.count(s));
    for (0..P.count(p)) |i| {
        const key = P.keyAt(p, i);
        try expectEqual(key, S.keyAt(s, i));
        try expectEqualStrings(P.titleOf(p, key).?, S.titleOf(s, key).?);
    }
    try expectEqual(P.selected(p), S.selected(s));
    try expectEqualStrings(P.note(p), S.note(s));
    try expectEqualStrings(P.query(p), S.query(s));
}

test "the store version and the control agree after every one of 3,000 commands" {
    const a = std.testing.allocator;
    var s: S.State = undefined;
    try S.init(&s, a, 40);
    defer S.deinit(&s);
    var p: P.State = undefined;
    try P.init(&p, a, 40);
    defer P.deinit(&p);
    try same(&s, &p);

    const queries = [_][]const u8{ "", "pear", "edit", "re", "1", "zzz", "E" };
    const notes = [_][]const u8{ "", "abc", "Red Pear", "x" };
    var seed: u64 = 18;
    for (0..3000) |_| {
        seed = seed *% 6364136223846793005 +% 1442695040888963407;
        const pick: usize = @intCast((seed >> 33) % 97);
        switch (pick % 12) {
            0 => {
                try S.setNote(&s, notes[pick % notes.len], pick % 2 == 0);
                try P.setNote(&p, notes[pick % notes.len], pick % 2 == 0);
            },
            1 => {
                try S.setQuery(&s, queries[pick % queries.len]);
                try P.setQuery(&p, queries[pick % queries.len]);
            },
            2, 3 => {
                S.selectNext(&s);
                P.selectNext(&p);
            },
            4 => {
                try S.edit(&s);
                try P.edit(&p);
            },
            5 => {
                try S.append(&s);
                try P.append(&p);
            },
            6 => {
                S.remove(&s);
                P.remove(&p);
            },
            7, 8 => {
                S.move(&s);
                P.move(&p);
            },
            9 => {
                try S.several(&s);
                try P.several(&p);
            },
            10 => {
                try S.bothEnds(&s);
                try P.bothEnds(&p);
            },
            else => {
                const key: ?u32 = if (P.count(&p) == 0 or pick % 5 == 0) null else P.keyAt(&p, pick % P.count(&p));
                S.select(&s, key);
                P.select(&p, key);
            },
        }
        try same(&s, &p);
    }
    try expectEqual(@as(usize, 0), s.core.stats.stale);
}

fn expectRows(s: *S.State, ids: []const u32) !void {
    try expectEqual(ids.len, S.count(s));
    for (ids, 0..) |id, i| try expectEqual(id, S.keyAt(s, i));
}

test "the commands do what the pass lines say, worked out by hand for 8 rows" {
    var s: S.State = undefined;
    try S.init(&s, std.testing.allocator, 8);
    defer S.deinit(&s);
    try expectEqualStrings("blue apple 2", S.titleOf(&s, 2).?);

    // Nothing selected: Edit, Remove and Move do nothing, and the edit count stays.
    try S.edit(&s);
    S.remove(&s);
    S.move(&s);
    try expectRows(&s, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });

    for (0..3) |_| S.selectNext(&s);
    try expectEqual(@as(?u32, 2), S.selected(&s));
    try S.edit(&s);
    try expectEqualStrings("blue apple 2 (edit 1)", S.titleOf(&s, 2).?);
    try S.edit(&s);
    try expectEqualStrings("blue apple 2 (edit 2)", S.titleOf(&s, 2).?);

    S.move(&s);
    try expectRows(&s, &.{ 0, 1, 3, 4, 5, 2, 6, 7 });
    S.move(&s);
    try expectRows(&s, &.{ 0, 1, 3, 4, 5, 6, 7, 2 });
    S.move(&s);
    try expectRows(&s, &.{ 0, 1, 3, 4, 5, 6, 7, 2 });

    // Removing the last row moves the selection to the row before it.
    S.remove(&s);
    try expectRows(&s, &.{ 0, 1, 3, 4, 5, 6, 7 });
    try expectEqual(@as(?u32, 7), S.selected(&s));

    // A hidden selected row: Select next goes to the first shown row.
    try S.setQuery(&s, "PLUM");
    S.selectNext(&s);
    try expectEqual(@as(?u32, 1), S.selected(&s));
    S.selectNext(&s);
    try expectEqual(@as(?u32, 1), S.selected(&s));

    // Removing the only shown row leaves nothing selected.
    S.remove(&s);
    try expectEqual(@as(?u32, null), S.selected(&s));

    try S.setQuery(&s, "");
    S.selectNext(&s);
    try S.bothEnds(&s);
    try expectRows(&s, &.{ 3, 4, 5, 6, 7, 8 });
    try expectEqual(@as(?u32, 3), S.selected(&s));
    try S.several(&s);
    try expectRows(&s, &.{ 3, 4, 5, 6, 7, 8, 9, 10 });
    try expectEqualStrings("amber cherry 3 (edit 3)", S.titleOf(&s, 3).?);
    try expectEqualStrings("red grape 10", S.titleOf(&s, 10).?);

    try S.setNote(&s, "Red Pear", true);
    try expectEqualStrings("RED PEAR", S.note(&s));
    try S.setNote(&s, "", false);
    try expectEqualStrings("", S.note(&s));
}
