const d = @import("domain");

pub fn title(issue: *const d.Issue, _: *const d.Context) ?[]const u8 {
    return issue.title;
}

pub fn status(issue: *const d.Issue, _: *const d.Context) ?[]const u8 {
    return if (issue.flags.done) "Done" else "Open";
}

pub fn attention(issue: *const d.Issue, _: *const d.Context) ?[]const u8 {
    if (issue.flags.done) return null;
    return if (issue.flags.urgent) "Urgent" else null;
}

pub fn assignee(issue: *const d.Issue, _: *const d.Context) ?[]const u8 {
    return issue.owner orelse "Unassigned";
}

pub fn review(issue: *const d.Issue, context: *const d.Context) ?[]const u8 {
    if (!context.inspector_open or context.selected != issue.id or !d.visible(issue, context)) {
        return null;
    }

    return switch (issue.save) {
        .saving => "Saving",
        .rejected => |reason| @tagName(reason),
        .idle => if (issue.flags.done)
            null
        else
            issue.owner orelse (if (issue.flags.urgent) "Claim today" else "Claim"),
    };
}
