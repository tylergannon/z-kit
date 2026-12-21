pub const Task = struct { done: bool = false, urgent: bool = false };

pub fn finish(task: *Task) void {
    task.done = true;
}

pub fn toggle(task: *Task) void {
    task.done = !task.done;
}

pub fn countDone(tasks: []const Task) usize {
    var count: usize = 0;
    for (tasks) |*task| {
        if (task.done) count += 1;
    }
    return count;
}

pub fn countUrgentDone(tasks: []const Task) usize {
    var count: usize = 0;
    for (tasks) |*task| {
        if (task.done and task.urgent) count += 1;
    }
    return count;
}
