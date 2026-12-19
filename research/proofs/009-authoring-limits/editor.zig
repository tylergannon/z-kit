//! Domain code for an ordinary editor. No signal types or borrowed data.
const std = @import("std");
const t = std.testing;
const app = @import("app");

pub const Title = struct {
    bytes: [48]u8 = @splat(0),
    len: u8 = 0,

    pub fn init(source: []const u8) Title {
        var result = Title{ .len = @intCast(source.len) };
        @memcpy(result.bytes[0..source.len], source);
        return result;
    }

    pub fn text(self: *const Title) []const u8 {
        return self.bytes[0..self.len];
    }
};

pub const Issue = struct {
    title: Title,
    flags: struct { done: bool = false } = .{},
    owner: ?u32 = null,
    submission: union(enum) { clean, saving: u32, rejected: Title } = .clean,
};

fn begin(issue: *Issue, title: Title, request: u32) void {
    issue.title = title;
    issue.submission = .{ .saving = request };
}

// Reference behavior chosen for this probe. A response describes a particular
// submitted draft, even when the user has returned to the same spelling.
fn complete(issue: *Issue, request: u32, rejection: ?Title) bool {
    if (issue.submission != .saving or issue.submission.saving != request) return false;
    issue.submission = if (rejection) |why| .{ .rejected = why } else .clean;
    return true;
}

test "matching store, item, inspector and draft bytes cannot identify the submission" {
    const board = try app.App.create(t.allocator, .values);
    defer board.destroy();
    _ = try board.commit(null);
    var issue = Issue{ .title = Title.init("First") };
    begin(&issue, Title.init("Review"), 1);
    const first = board.capture().?;
    const sent = issue.title;
    begin(&issue, Title.init("Reviewed"), 2);
    begin(&issue, Title.init("Review"), 3);
    const last = board.capture().?;
    // A and C even have equal input. The same rejection for both must
    // produce opposite decisions. The board remains live throughout.
    try t.expectEqualDeep(first, last);
    try t.expectEqualDeep(sent, issue.title);
    const reason = Title.init("Already taken");
    var old_reply = issue;
    var new_reply = issue;
    try t.expect(!complete(&old_reply, 1, reason));
    try t.expect(complete(&new_reply, 3, reason));
    try t.expect(old_reply.submission == .saving);
    try t.expectEqualStrings(reason.text(), new_reply.submission.rejected.text());
}

test "even a private draft with no pointers loses independent edits on whole-value commit" {
    var current = Issue{ .title = Title.init("First") };
    var draft = current;
    draft.title = Title.init("Renamed");
    // A second edit in the same thread, while the title editor is open.
    current.flags.done = true;
    current.owner = 17;
    const before_save = current;
    current = draft;
    try t.expect(!current.flags.done and current.owner == null);
    // Control: merge the title intent with the current document.
    current = before_save;
    current.title = draft.title;
    try t.expect(current.flags.done and current.owner.? == 17);
    try t.expectEqualStrings("Renamed", current.title.text());
}
