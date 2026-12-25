//! Checks subscription invariants once the outermost computation has returned.
const std = @import("std");
const g = @import("../root.zig");

pub fn expectIdle(source: g.Observer, expected: usize) !void {
    const node = source.get();
    try std.testing.expectEqual(expected, node.subscribers.count());
    // No tracking depth may leave a membership bit behind, even on rollback.
    try std.testing.expectEqual(0, node.source_marks);
}
