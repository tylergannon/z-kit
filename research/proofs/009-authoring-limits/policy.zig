const Task = @import("list").Task;

// Imagine this module belongs to the app, outside the component compiler.
pub fn urgent(task: Task) bool {
    return task.points >= 5;
}

pub fn open(task: Task) bool {
    return !task.done;
}
