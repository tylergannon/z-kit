//! Negative fixture. Stock Zig does not forward field writes to a proxy.
const Task = @import("domain.zig").Task;
const Store = @import("proxy.zig").Store(Task);

test "untransformed assignment cannot silently modify the task" {
    const host: Store = .{ .id = 1, .value = .{} };
    var task = host.proxy();
    task.done = true;
}
