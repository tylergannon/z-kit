const std = @import("std");
const t = std.testing;
const p = @import("plain");
const app = @import("app");

fn check(plan: *app.Plan, rows: []const p.Task, shadow: []const p.Task, expected: ?usize) !void {
    const old = plan.total;
    const work = plan.flush();
    const total = p.countUrgent(shadow);
    try t.expectEqual(total, plan.total);
    try t.expectEqual(@as(usize, @intFromBool(old != total)), work.published);
    if (expected) |n| try t.expectEqual(n, work.rows);
    try t.expectEqual(rows.len, shadow.len);
    for (rows, shadow) |r, s| {
        try t.expectEqual(s.done, r.done);
        try t.expectEqual(s.flags.urgent, r.flags.urgent);
        try t.expectEqualStrings(s.title, r.title);
    }
}

test "500k tasks, hidden branch, changing masks, batch, drafts and unrelated events" {
    try t.expect(app.incremental);
    const a = t.allocator;
    const rows = try a.alloc(p.Task, 500000);
    defer a.free(rows);
    @memset(rows, .{});
    const ref = try a.dupe(p.Task, rows);
    defer a.free(ref);
    var plan = try app.Plan.init(a, rows);
    defer plan.deinit();
    try t.expectEqual(0, plan.total);
    var draft = p.Task{};
    app.finish(&plan, &draft);
    try t.expect(draft.done);
    app.rename(&plan, &rows[9], "milk");
    p.rename(&ref[9], "milk");
    app.mark(&plan, &rows[8], true);
    p.mark(&ref[8], true);
    try check(&plan, rows, ref, 0);
    app.finish(&plan, &rows[9]);
    p.finish(&ref[9]);
    try check(&plan, rows, ref, 1);
    app.mark(&plan, &rows[9], true);
    p.mark(&ref[9], true);
    try check(&plan, rows, ref, 1);
    app.toggle(&plan, &rows[9]);
    p.toggle(&ref[9]);
    try check(&plan, rows, ref, 1);
    app.mark(&plan, &rows[9], false);
    p.mark(&ref[9], false);
    try check(&plan, rows, ref, 0);
    for (0..100) |i| {
        app.finish(&plan, &rows[i]);
        app.finish(&plan, &rows[i]);
        p.finish(&ref[i]);
    }
    try check(&plan, rows, ref, 100);
    try check(&plan, rows, ref, 0);
}

test "relocate, swap-remove, reorder and reactivate hidden task" {
    const a = t.allocator;
    const old = try a.alloc(p.Task, 3);
    var freed = false;
    defer if (!freed) a.free(old);
    @memset(old, .{});
    var ref: [4]p.Task = @splat(.{});
    var plan = try app.Plan.init(a, old);
    defer plan.deinit();
    app.finish(&plan, &old[2]);
    p.finish(&ref[2]);
    try check(&plan, old, ref[0..3], 1);
    var rows: [4]p.Task = undefined;
    @memcpy(rows[0..3], old);
    a.free(old);
    freed = true;
    rows[3] = .{ .done = true, .flags = .{ .urgent = true } };
    ref[3] = rows[3];
    try plan.append(&rows);
    try check(&plan, &rows, &ref, 1);
    rows[0] = rows[3];
    ref[0] = ref[3];
    plan.swapRemove(rows[0..3], 0);
    try check(&plan, rows[0..3], ref[0..3], 0);
    std.mem.swap(p.Task, &rows[2], &rows[1]);
    std.mem.swap(p.Task, &ref[2], &ref[1]);
    plan.swap(2, 1);
    try check(&plan, rows[0..3], ref[0..3], 0);
    app.mark(&plan, &rows[1], true);
    p.mark(&ref[1], true);
    try check(&plan, rows[0..3], ref[0..3], 1);
}

test "4096 mixed transactions with independent shadow, including empty and slot reuse" {
    var rows: [513]p.Task = undefined;
    var ref: [513]p.Task = undefined;
    var n: usize = 0;
    var plan = try app.Plan.init(t.allocator, rows[0..0]);
    defer plan.deinit();
    var prng = std.Random.DefaultPrng.init(0x25012026);
    const rand = prng.random();
    for (0..4096) |_| {
        const op = rand.uintLessThan(u8, 10);
        if (n == 0 or (op < 3 and n < rows.len)) {
            rows[n] = .{ .done = rand.boolean(), .flags = .{ .urgent = rand.boolean() } };
            ref[n] = rows[n];
            n += 1;
            try plan.append(rows[0..n]);
            try check(&plan, rows[0..n], ref[0..n], 1);
        } else {
            const i = rand.uintLessThan(usize, n);
            if (op == 3) {
                n -= 1;
                rows[i] = rows[n];
                ref[i] = ref[n];
                plan.swapRemove(rows[0..n], i);
                try check(&plan, rows[0..n], ref[0..n], 0);
            } else if (op == 4) {
                const j = rand.uintLessThan(usize, n);
                std.mem.swap(p.Task, &rows[i], &rows[j]);
                std.mem.swap(p.Task, &ref[i], &ref[j]);
                plan.swap(i, j);
                try check(&plan, rows[0..n], ref[0..n], 0);
            } else {
                const edits = 1 + rand.uintLessThan(usize, 20);
                for (0..edits) |_| {
                    const j = rand.uintLessThan(usize, n);
                    const b = rand.boolean();
                    if (rand.boolean()) {
                        app.toggle(&plan, &rows[j]);
                        p.toggle(&ref[j]);
                    } else {
                        app.mark(&plan, &rows[j], b);
                        p.mark(&ref[j], b);
                    }
                }
                try check(&plan, rows[0..n], ref[0..n], null);
            }
        }
    }
}
