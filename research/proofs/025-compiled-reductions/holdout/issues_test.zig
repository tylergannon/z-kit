const std = @import("std");
const t = std.testing;
const app = @import("app");
const p = @import("plain");

test "conditional issue dependencies switch even when output stays equal" {
    var tickets: [101]p.Ticket = @splat(.{});
    var shadow = tickets;
    var plan = try app.Plan.init(t.allocator, &tickets);
    defer plan.deinit();
    try t.expectEqual(0, plan.total);
    for (0..1024) |j| {
        const i = j % tickets.len;
        const e = !shadow[i].escalated;
        p.escalate(&shadow[i], e);
        app.escalate(&plan, &tickets[i], e);
        const switch_work = plan.flush();
        if (app.incremental) try t.expectEqual(1, switch_work.rows);
        try t.expectEqual(p.pending(&shadow), plan.total);
        const a = !shadow[i].assigned;
        p.assign(&shadow[i], a);
        app.assign(&plan, &tickets[i], a);
        const assigned = plan.flush();
        if (app.incremental) try t.expectEqual(@as(usize, @intFromBool(e)), assigned.rows);
        try t.expectEqual(p.pending(&shadow), plan.total);
        const b = !shadow[i].reopened;
        p.reopen(&shadow[i], b);
        app.reopen(&plan, &tickets[i], b);
        const reopened = plan.flush();
        if (app.incremental) try t.expectEqual(@as(usize, @intFromBool(!e)), reopened.rows);
        try t.expectEqual(p.pending(&shadow), plan.total);
    }
    try t.expectEqualDeep(shadow, tickets);
    try t.expect(app.incremental);
}
