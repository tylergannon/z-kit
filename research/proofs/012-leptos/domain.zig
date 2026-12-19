// Sparse logical IDs. Removing a key leaves its backing value available for undo.
// Nonzero titles stand for interned labels. Zero denotes a closed inspector.
pub const Task = struct { present: bool = false, title: u16 = 1 };
pub const Model = struct { tasks: []Task, selected: usize = 0 };

// Ordinary value helper, outside the component transform.
pub fn score(task: Task) u16 {
    return task.title +| 1;
}
