const std = @import("std");
const Task = @import("list").Task;
const domain = @import("domain.zig");
const values = @import("values");
const replace = @import("boundary").replace;

test "generated value helpers agree on every Task and commit only changes" {
    inline for (.{ "complete", "reset", "toggle" }) |name| {
        for (0..256) |points| {
            for ([_]bool{ false, true }) |done| {
                const before: Task = .{ .done = done, .points = @intCast(points) };
                var expected = before;
                @field(domain, name)(&expected);
                var tracked = before;
                const changed = try replace(Task, &tracked, @field(values, name));
                try std.testing.expectEqual(expected, tracked);
                try std.testing.expectEqual(!std.meta.eql(before, expected), changed);
            }
        }
    }
}
