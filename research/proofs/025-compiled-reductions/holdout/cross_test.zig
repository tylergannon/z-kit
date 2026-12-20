const std = @import("std");
const t = std.testing;
const app = @import("app");
const p = @import("plain");

test "changing the first sample affects every comparison" {
    var samples: [129]p.Sample = @splat(.{ .value = 2 });
    var shadow = samples;
    var plan = try app.Plan.init(t.allocator, &samples);
    defer plan.deinit();
    try t.expectEqual(0, plan.total);
    for (0..1024) |j| {
        const i = if (j % 2 == 0) 0 else j % samples.len;
        const before = plan.total;
        p.write(&shadow[i], j % 11);
        app.write(&plan, &samples[i], j % 11);
        const w = plan.flush();
        try t.expectEqual(p.aboveFirst(&shadow), plan.total);
        try t.expectEqual(@as(usize, @intFromBool(before != plan.total)), w.published);
        if (!app.incremental) try t.expectEqual(samples.len, w.rows);
    }
    try t.expectEqualDeep(shadow, samples);
    try t.expect(!app.incremental);
}
