// Hand-written black-box expectation trace for the issue editor UI.
// Five views: title, status, attention, assignee, review. Expected values are
// literals worked out by hand; only d.Command types are used from domain.
// review exists only for the visible selected issue with the inspector open, and
// only when its content is non-null: "Saving" | rejection tag | idle: null if done,
// else owner bytes (even "") or "Claim today"/"Claim" by urgency.
const std = @import("std");
const d = @import("domain");
const t = std.testing;

const TITLE = "title";
const STATUS = "status";
const ATTN = "attention";
const ASSIGNEE = "assignee";
const REVIEW = "review";

fn ap(h: anytype, c: d.Command) !void {
    try h.apply(c);
}

fn rows(h: anytype, want: []const u64) !void {
    try t.expectEqual(want.len, h.count());
    for (want, 0..) |id, i| try t.expectEqual(id, h.idAt(i));
}

fn txt(h: anytype, id: u64, name: []const u8, want: ?[]const u8) !void {
    const got = h.text(id, name);
    if (want) |w| {
        try t.expect(got != null);
        try t.expectEqualStrings(w, got.?);
        try t.expect(h.serial(id, name) != null);
    } else {
        try t.expect(got == null);
        try t.expect(h.serial(id, name) == null);
    }
}

fn row(h: anytype, id: u64, title: []const u8, status: []const u8, attn: ?[]const u8, who: []const u8) !void {
    try txt(h, id, TITLE, title);
    try txt(h, id, STATUS, status);
    try txt(h, id, ATTN, attn);
    try txt(h, id, ASSIGNEE, who);
}

fn rv(h: anytype, id: u64, want: ?[]const u8) !void {
    try txt(h, id, REVIEW, want);
}

fn ser(h: anytype, id: u64, name: []const u8) !u64 {
    return h.serial(id, name) orelse error.MissingWidget;
}

pub fn run(gpa: std.mem.Allocator, harness: anytype) !void {
    _ = gpa;
    const h = harness;
    try rows(h, &.{});
    // Three issues: no owner, named owner, valid empty owner. Nothing selected.
    try ap(h, .{ .insert = .{ .title = "Fix login" } });
    try ap(h, .{ .insert = .{ .title = "Write docs", .owner = "ana" } });
    try ap(h, .{ .insert = .{ .title = "Ship build", .owner = "" } });
    try rows(h, &.{ 1, 2, 3 });
    try row(h, 1, "Fix login", "Open", null, "Unassigned");
    try row(h, 2, "Write docs", "Open", null, "ana");
    try row(h, 3, "Ship build", "Open", null, "");
    try rv(h, 1, null);
    try rv(h, 2, null);
    try rv(h, 3, null);
    const title1 = try ser(h, 1, TITLE);
    try t.expect(title1 != try ser(h, 2, TITLE) and title1 != try ser(h, 1, STATUS));
    // Selection alone is not enough; the inspector must be open too.
    try ap(h, .{ .select = 1 });
    try rv(h, 1, null);
    try ap(h, .{ .set_inspector_open = true });
    try rv(h, 1, "Claim");
    try rv(h, 2, null);
    var rv1 = try ser(h, 1, REVIEW);
    try ap(h, .{ .set_urgent = .{ .id = 1, .urgent = true } }); // text change, same widget
    try row(h, 1, "Fix login", "Open", "Urgent", "Unassigned");
    try rv(h, 1, "Claim today");
    try t.expectEqual(rv1, try ser(h, 1, REVIEW));
    // Walk the selection to see the other idle contents.
    try ap(h, .{ .select = 2 });
    try rv(h, 1, null);
    try rv(h, 2, "ana");
    try ap(h, .{ .select = 3 });
    try rv(h, 2, null);
    try rv(h, 3, "");
    try ap(h, .{ .select = 1 });
    try rv(h, 3, null);
    try rv(h, 1, "Claim today");
    try t.expect(rv1 != try ser(h, 1, REVIEW));
    rv1 = try ser(h, 1, REVIEW);
    // Reorder keeps incarnations.
    try ap(h, .{ .move = .{ .id = 1, .to = 2 } });
    try rows(h, &.{ 2, 3, 1 });
    try t.expectEqual(title1, try ser(h, 1, TITLE));
    try t.expectEqual(rv1, try ser(h, 1, REVIEW));
    // Tickets 1 and 2 in flight; stale/settled acks ignored.
    try ap(h, .{ .submit = 1 });
    try rv(h, 1, "Saving");
    try t.expectEqual(rv1, try ser(h, 1, REVIEW));
    try ap(h, .{ .submit = 2 });
    try ap(h, .{ .select = 2 });
    try rv(h, 2, "Saving");
    try rv(h, 1, null);
    try ap(h, .{ .acknowledge = .{ .id = 1, .ticket = 2, .result = .{ .rejected = .conflict } } }); // wrong ticket
    try ap(h, .{ .acknowledge = .{ .id = 2, .ticket = 2, .result = .{ .rejected = .invalid_title } } });
    try rv(h, 2, "invalid_title");
    try ap(h, .{ .acknowledge = .{ .id = 2, .ticket = 2, .result = .accepted } }); // already settled
    try rv(h, 2, "invalid_title");
    try ap(h, .{ .select = 1 });
    try rv(h, 1, "Saving");
    try rv(h, 2, null);
    rv1 = try ser(h, 1, REVIEW);
    // Same-length in-place rename retires ticket 1; its late ack is ignored.
    try ap(h, .{ .rename = .{ .id = 1, .title = "Fix logon" } });
    try row(h, 1, "Fix logon", "Open", "Urgent", "Unassigned");
    try rv(h, 1, "Claim today");
    try t.expectEqual(title1, try ser(h, 1, TITLE));
    try t.expectEqual(rv1, try ser(h, 1, REVIEW));
    try ap(h, .{ .acknowledge = .{ .id = 1, .ticket = 1, .result = .{ .rejected = .unavailable } } });
    try rv(h, 1, "Claim today");
    // Case-sensitive query; hidden widgets come back as new incarnations.
    try ap(h, .{ .set_query = "fix" });
    try rows(h, &.{});
    try rv(h, 1, null);
    try ap(h, .{ .set_query = "log" });
    try rows(h, &.{1});
    try txt(h, 2, TITLE, null);
    try rv(h, 1, "Claim today");
    try t.expect(rv1 != try ser(h, 1, REVIEW));
    try ap(h, .{ .set_query = "Write" });
    try rows(h, &.{2});
    try rv(h, 1, null);
    try rv(h, 2, null);
    try ap(h, .{ .set_query = "" });
    try rows(h, &.{ 2, 3, 1 });
    try rv(h, 1, "Claim today");
    try t.expect(title1 != try ser(h, 1, TITLE));
    // Done: a rejection still shows; idle+done selected issue has no review.
    try ap(h, .{ .set_done = .{ .id = 2, .done = true } });
    try row(h, 2, "Write docs", "Done", null, "ana");
    try ap(h, .{ .select = 2 });
    try rv(h, 2, "invalid_title");
    try ap(h, .{ .set_done = .{ .id = 3, .done = true } });
    try ap(h, .{ .select = 3 });
    try row(h, 3, "Ship build", "Done", null, "");
    try rv(h, 3, null);
    try ap(h, .{ .set_done = .{ .id = 3, .done = false } });
    try rv(h, 3, "");
    try ap(h, .{ .set_done = .{ .id = 3, .done = true } });
    try rv(h, 3, null);
    try ap(h, .{ .select = 1 });
    // Filters, and an owner set to the empty string (beats urgency).
    try ap(h, .{ .set_filter = .open });
    try rows(h, &.{1});
    try ap(h, .{ .set_filter = .done });
    try rows(h, &.{ 2, 3 });
    try rv(h, 1, null);
    try ap(h, .{ .set_filter = .unassigned });
    try rows(h, &.{1});
    try ap(h, .{ .set_owner = .{ .id = 1, .owner = "" } });
    try rows(h, &.{});
    try ap(h, .{ .set_filter = .all });
    try rows(h, &.{ 2, 3, 1 });
    try row(h, 1, "Fix logon", "Open", "Urgent", "");
    try rv(h, 1, "");
    // Delete a pending issue, ack while gone, undo restores idle + selection.
    try ap(h, .{ .submit = 1 });
    try rv(h, 1, "Saving"); // ticket 3
    const title1c = try ser(h, 1, TITLE);
    try ap(h, .{ .delete = 1 });
    try rows(h, &.{ 2, 3 });
    try ap(h, .{ .acknowledge = .{ .id = 1, .ticket = 3, .result = .accepted } });
    try ap(h, .{ .undo_delete = {} });
    try rows(h, &.{ 2, 3, 1 });
    try row(h, 1, "Fix logon", "Open", "Urgent", "");
    try rv(h, 1, "");
    try t.expect(title1c != try ser(h, 1, TITLE));
    try ap(h, .{ .acknowledge = .{ .id = 1, .ticket = 3, .result = .{ .rejected = .conflict } } });
    try rv(h, 1, "");
    // Undo keeps a settled rejection and the original position.
    try ap(h, .{ .delete = 2 });
    try rows(h, &.{ 3, 1 });
    try ap(h, .{ .undo_delete = {} });
    try ap(h, .{ .undo_delete = {} }); // empty history: no change
    try rows(h, &.{ 2, 3, 1 });
    try ap(h, .{ .select = 2 });
    try rv(h, 2, "invalid_title");
    // Undo does not steal a newer selection.
    try ap(h, .{ .select = 1 });
    try ap(h, .{ .delete = 1 });
    try ap(h, .{ .select = 2 });
    try ap(h, .{ .undo_delete = {} });
    try rows(h, &.{ 2, 3, 1 });
    try rv(h, 1, null);
    try rv(h, 2, "invalid_title");
    try t.expectError(error.UnknownIssue, h.apply(.{ .rename = .{ .id = 99, .title = "x" } }));
    try t.expectError(error.InvalidPosition, h.apply(.{ .move = .{ .id = 2, .to = 3 } }));
    try rows(h, &.{ 2, 3, 1 });
    try ap(h, .{ .move = .{ .id = 1, .to = 0 } });
    try rows(h, &.{ 1, 2, 3 });
    // Inspector closed hides review; a length-changing rename clears the rejection.
    try ap(h, .{ .set_inspector_open = false });
    try rv(h, 2, null);
    try ap(h, .{ .rename = .{ .id = 2, .title = "Write the docs" } });
    try ap(h, .{ .set_inspector_open = true });
    try row(h, 2, "Write the docs", "Done", null, "ana");
    try rv(h, 2, null);
    try ap(h, .{ .set_done = .{ .id = 2, .done = false } });
    try rv(h, 2, "ana");
    // Growth: 20 more rows; existing incarnations survive.
    const title1d = try ser(h, 1, TITLE);
    const rv2 = try ser(h, 2, REVIEW);
    var buf: [16]u8 = undefined;
    var n: u64 = 4;
    while (n <= 23) : (n += 1) {
        try ap(h, .{ .insert = .{ .title = try std.fmt.bufPrint(&buf, "Task {d:0>2}", .{n}) } });
    }
    try t.expectEqual(@as(usize, 23), h.count());
    try t.expectEqual(@as(u64, 4), h.idAt(3));
    try t.expectEqual(@as(u64, 23), h.idAt(22));
    try t.expectEqual(title1d, try ser(h, 1, TITLE));
    try t.expectEqual(rv2, try ser(h, 2, REVIEW));
    try row(h, 4, "Task 04", "Open", null, "Unassigned");
    try row(h, 23, "Task 23", "Open", null, "Unassigned");
    try ap(h, .{ .select = 23 });
    try rv(h, 23, "Claim");
    try rv(h, 2, null);
    try ap(h, .{ .set_urgent = .{ .id = 23, .urgent = true } });
    try rv(h, 23, "Claim today");
    try ap(h, .{ .set_query = "Task" });
    try ap(h, .{ .complete_visible = {} });
    try ap(h, .{ .set_query = "" });
    try t.expectEqual(@as(usize, 23), h.count());
    try row(h, 23, "Task 23", "Done", null, "Unassigned");
    try rv(h, 23, null);
    try row(h, 1, "Fix logon", "Open", "Urgent", "");
    try row(h, 2, "Write the docs", "Open", null, "ana");
}
