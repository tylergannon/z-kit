const proof = @import("proof.zig");

const Task = struct {
    title: struct { bytes: []u8 },
};

fn edit(task: Task) error{Rejected}!Task {
    task.title.bytes[0] = 'X';
    return error.Rejected;
}

test "reject a nested mutable slice at the replacement boundary" {
    var title = [_]u8{'A'};
    var tracked: Task = .{ .title = .{ .bytes = &title } };
    _ = try proof.replace(Task, &tracked, edit);
}
