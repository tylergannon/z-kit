const std = @import("std");
const t = std.testing;
const plain = @import("plain");
const done = @import("done");
const urgent = @import("urgent");

test "both plans work independently on their own copy" {
    try t.expect(done.incremental and urgent.incremental);
    var reference = [_]plain.Task{ .{ .urgent = true }, .{} };
    var a = reference;
    var b = reference;
    var first = try done.Plan.init(t.allocator, &a);
    defer first.deinit();
    var second = try urgent.Plan.init(t.allocator, &b);
    defer second.deinit();
    for (0..reference.len) |i| {
        plain.finish(&reference[i]);
        done.finish(&first, &a[i]);
        urgent.finish(&second, &b[i]);
        _ = first.flush();
        _ = second.flush();
        try t.expectEqual(plain.countDone(&reference), first.total);
        try t.expectEqual(plain.countUrgentDone(&reference), second.total);
    }
}

// Negative controls outside Q025's one-plan contract. Observe the failure
// of each composition strategy, without changing the frozen implementations.
test "one write, repeated assignment and repeated toggle on shared storage" {
    const Attempt = enum { once, repeat_finish, repeat_toggle };
    inline for (std.meta.tags(Attempt)) |attempt| {
        var rows = [_]plain.Task{.{ .urgent = true }};
        var reference = rows;
        var all = try done.Plan.init(t.allocator, &rows);
        defer all.deinit();
        var subset = try urgent.Plan.init(t.allocator, &rows);
        defer subset.deinit();

        if (attempt == .repeat_toggle) {
            plain.toggle(&reference[0]);
            urgent.toggle(&subset, &rows[0]);
            done.toggle(&all, &rows[0]);
        } else {
            plain.finish(&reference[0]);
            urgent.finish(&subset, &rows[0]);
            if (attempt == .repeat_finish) done.finish(&all, &rows[0]);
        }
        const a = all.flush();
        const b = subset.flush();
        try t.expectEqual(1, plain.countDone(&reference));
        try t.expectEqual(1, plain.countUrgentDone(&reference));
        if (attempt == .repeat_toggle) {
            try t.expect(!rows[0].done);
            try t.expectEqual(0, all.total);
            try t.expectEqual(0, subset.total);
        } else {
            try t.expectEqualDeep(reference, rows);
            try t.expectEqual(0, a.rows);
            try t.expectEqual(1, b.rows);
            try t.expectEqual(0, all.total);
            try t.expectEqual(1, subset.total);
        }
        std.debug.print("{s} (done, urgent done) = ({d}, {d}) vs Zig (1, 1)\n", .{
            @tagName(attempt), all.total, subset.total,
        });
    }
}
