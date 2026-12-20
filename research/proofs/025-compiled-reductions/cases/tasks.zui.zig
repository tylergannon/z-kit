pub const Flags = struct { urgent: bool = false };
pub const Task = struct {
    done: bool = false,
    flags: Flags = .{},
    title: []const u8 = "",
};

fn qualifies(task: *const Task) bool {
    return task.done and task.flags.urgent;
}

pub fn countUrgent(tasks: []const Task) usize {
    var count: usize = 0;
    for (tasks) |*task| {
        if (qualifies(task)) count += 1;
    }
    return count;
}

fn complete(task: *Task) void {
    task.done = true;
}

pub fn finish(task: *Task) void {
    complete(task);
}

pub fn toggle(task: *Task) void {
    task.done = !task.done;
}

pub fn mark(task: *Task, urgent: bool) void {
    task.flags.urgent = urgent;
}

pub fn rename(task: *Task, title: []const u8) void {
    task.title = title;
}
