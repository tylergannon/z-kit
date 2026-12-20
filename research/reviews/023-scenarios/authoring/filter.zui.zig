const d = @import("domain");
const Task = d.Task;

fn visible(task: *const Task) bool {
    return task.done and task.flags.urgent;
}

pub fn direct(rows: []Task, i: usize) bool {
    return visible(&rows[i]);
}

pub fn copied(rows: []Task, i: usize) bool {
    var draft = rows[i];
    return visible(&draft);
}

fn complete(task: *Task) void {
    task.done = true;
}

pub fn finish(task: *Task) void {
    complete(task);
}

pub fn urgent(task: *Task) void {
    task.flags.urgent = true;
}

pub fn rename(task: *Task, title: []const u8) void {
    task.title = title;
}
