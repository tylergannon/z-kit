const Task = @import("list").Task;

// Both halves pass the real single-location checker from proof 007.
pub fn debit(task: *Task) void {
    task.points = task.points -| 1;
}

pub fn credit(task: *Task) void {
    task.points = task.points +| 1;
}
