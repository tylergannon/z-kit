//! Ordinary Zig. Compiled directly and separately processed by the proof.
const Task = @import("list").Task;

pub fn complete(task: *Task) void {
    task.done = true;
    task.points = task.points +| 1;
}

pub fn reset(task: *Task) void {
    task.done = false;
    task.points = 0;
}

pub fn toggle(task: *Task) void {
    task.done = !task.done;
    task.points = task.points -| 1;
}
