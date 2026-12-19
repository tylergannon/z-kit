//! Negative fixture. The ordinary helper requires the address of a Task.
const Task = @import("domain.zig").Task;
const Store = @import("proxy.zig").Store(Task);

test "cannot pass a proxy address to an ordinary mutator" {
    const host: Store = .{ .id = 1, .value = .{} };
    var task = host.proxy();
    try Task.finish(&task);
}
