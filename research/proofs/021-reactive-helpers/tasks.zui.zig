const d = @import("domain");
const Task = d.Task;

fn complete(task: *Task) void {
    task.done = true;
}

pub fn finish(task: *Task) void {
    complete(task);
}

pub fn toggle(task: *Task) void {
    task.done = !task.done;
}

pub fn completeAll(tasks: []Task) void {
    for (tasks) |*task| {
        complete(task);
    }
}

pub fn choose(a: *Task, b: *Task, first: bool) void {
    const target = if (first) a else b;
    complete(target);
}

fn transfer(from: *Task, to: *Task) void {
    from.points = from.points -| 1;
    to.points = to.points +| 1;
}

pub fn movePoint(a: *Task, b: *Task) void {
    transfer(a, b);
}

fn mark(flags: *d.Flags) void {
    flags.urgent = true;
}

pub fn flag(task: *Task, primary: bool) void {
    const which = if (primary) &task.flags else &task.backup;
    mark(which);
}

fn score(task: *const Task) u32 {
    return task.points;
}

pub fn badge(task: *const Task) u32 {
    return if (task.done) score(task) else 0;
}

pub fn visible(task: *const Task) bool {
    return task.done and task.flags.urgent;
}

pub fn select(tasks: []Task, i: usize) void {
    complete(&tasks[i]);
}

fn eight(a: *Task, b: *Task, c: *Task, e: *Task, f: *Task, g: *Task, h: *Task, j: *Task) void {
    complete(a);
    complete(b);
    complete(c);
    complete(e);
    complete(f);
    complete(g);
    complete(h);
    complete(j);
}

pub fn mix(live: []Task, drafts: []Task, mask: u8) void {
    eight(
        if (mask & 1 != 0) &live[0] else &drafts[0],
        if (mask & 2 != 0) &live[1] else &drafts[1],
        if (mask & 4 != 0) &live[2] else &drafts[2],
        if (mask & 8 != 0) &live[3] else &drafts[3],
        if (mask & 16 != 0) &live[4] else &drafts[4],
        if (mask & 32 != 0) &live[5] else &drafts[5],
        if (mask & 64 != 0) &live[6] else &drafts[6],
        if (mask & 128 != 0) &live[7] else &drafts[7],
    );
}

pub fn fromCopy(rows: []Task, i: usize, to: *Task) void {
    var draft = rows[i];
    complete(&draft);
    transfer(&draft, to);
    to.points = draft.points;
}

pub fn captured(a: *Task, b: *Task) void {
    const target = if (a.done) a else b;
    a.done = !a.done;
    complete(target);
}
