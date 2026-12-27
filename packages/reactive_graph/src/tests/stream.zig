//! Checks ordered sample delivery through stream closure.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;
const Text = @import("../testing/payload.zig").Text;

test "stream preserves every sample through one coalesced wake and a terminal close" {
    const Reader = struct {
        stream: g.Stream(Text),
        count: usize = 0,
        runs: usize = 0,
        closed: bool = false,
        fn drain(self: *@This()) !void {
            self.runs += 1;
            while (try self.stream.next()) |sample| {
                var text = sample;
                defer text.deinit();
                try t.expectEqual(@as(u8, @intCast(self.count)), text.s[0]);
                self.count += 1;
            }
            self.closed = try self.stream.closed();
        }
    };
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    var r = Reader{ .stream = try .new(root) };
    _ = try g.RenderEffect.new(root, &r, Reader.drain);
    for (0..100) |i| try r.stream.send(try Text.init(t.allocator, &.{@intCast(i)}));
    try r.stream.close();
    try t.expectError(error.Closed, r.stream.send(try Text.init(t.allocator, "late")));
    try rt.executor.runUntilIdle();
    try t.expectEqual(100, r.count);
    try t.expect(r.closed);
    try t.expectEqual(2, r.runs);
}
