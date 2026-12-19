//! This file compiles as ordinary Zig and is independently checked by 007.
const Task = @import("list").Task;

pub fn toggle(task: *Task) void {
    task.done = !task.done;
}

pub fn increment(task: *Task) void {
    task.points = task.points +| 1;
}
