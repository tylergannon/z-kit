const proof = @import("proof.zig");
const Task = struct { done: bool = false };

// Keep the return type compatible to isolate the parameter mismatch.
fn finish(task: *Task) anyerror!Task {
    task.done = true;
    return task.*;
}

test "do not pass a mutable helper to the value boundary" {
    var tracked: Task = .{};
    _ = try proof.replace(Task, &tracked, finish);
}
