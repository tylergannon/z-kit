const d = @import("domain");
const Task = d.Task;

fn rename(task: *Task, text: []const u8) void {
    task.title = text;
}

pub fn edit(task: *Task, text: []const u8) void {
    rename(task, text);
}

pub fn remember(task: *Task, text: []const u8) void {
    const before = task.title;
    rename(task, text);
    task.note = before;
}

pub fn swap(a: *Task, b: *Task) void {
    const saved = a.title;
    rename(a, b.title);
    rename(b, saved);
}

pub fn copied(rows: []Task, i: usize, text: []const u8) void {
    var draft = rows[i];
    rename(&rows[i], text);
    const old = draft.title;
    rename(&draft, text);
    rows[i].note = old;
}

pub fn cycle(task: *Task, text: []const u8) void {
    const saved = task.title;
    rename(task, text);
    task.note = task.title;
    rename(task, saved);
}

pub fn replaceAll(rows: []Task, text: []const u8) void {
    for (rows) |*row| {
        const old = row.title;
        rename(row, text);
        row.note = old;
    }
}

pub fn width(task: *const Task, primary: bool) usize {
    return if (primary) task.title.len else task.note.len;
}

pub fn finishAll(rows: []Task, text: []const u8) void {
    for (rows) |*row| {
        row.done = true;
        row.points = row.points +| 1;
        row.note = row.title;
        rename(row, text);
    }
}

pub fn reset(task: *Task) void {
    task.title = "Untitled";
    task.note = "";
}
