const d = @import("domain");
const Board = @import("ui").State(d.Model);

// Two calls to one helper in a single handler. Definitions follow callers.
pub fn both(board: *Board, draft: *d.Task, i: usize) void {
    complete(&board.tasks[i]);
    complete(draft);
}

pub fn live(board: *Board, i: usize) void {
    complete(&board.tasks[i]);
}

pub fn ordinary(draft: *d.Task) void {
    complete(draft);
}

fn complete(task: *d.Task) void {
    const flags = &task.flags;
    mark(flags);
    task.points = task.points +| 1;
}

fn mark(f: *d.Flags) void {
    f.done = true;
}

pub fn backup(board: *Board, i: usize) void {
    mark(&board.tasks[i].backup);
}

pub fn scratch(board: *Board, i: usize) u16 {
    var draft = board.tasks[i];
    complete(&draft);
    return draft.points;
}

pub fn previous(board: *Board, i: usize) void {
    const old = &board.tasks[board.selected];
    const saved = board.tasks[board.selected];
    board.selected = i;
    complete(old);
    board.tasks[i].points = score(saved);
}

fn score(task: d.Task) u16 {
    return if (task.flags.done) task.points else 0;
}

// Two names may refer to exactly the same object. Reads after writes matter.
fn movePoint(from: *d.Task, to: *d.Task) void {
    from.points = from.points -| 1;
    to.points = to.points +| 1;
}

pub fn deposit(board: *Board, draft: *d.Task, i: usize) void {
    movePoint(draft, &board.tasks[i]);
}

pub fn withdraw(board: *Board, draft: *d.Task, i: usize) void {
    movePoint(&board.tasks[i], draft);
}

pub fn transfer(board: *Board, i: usize) void {
    movePoint(&board.tasks[board.selected], &board.tasks[i]);
}

pub fn between(a: *d.Task, b: *d.Task) void {
    movePoint(a, b);
}

// Runtime choice of address, same representation on both sides.
pub fn choose(board: *Board, i: usize) void {
    const target = if (board.open) &board.tasks[i] else &board.tasks[board.selected];
    complete(target);
}

pub fn flip(board: *Board) void {
    board.open = !board.open;
}

pub fn done(board: *const Board, i: usize) u16 {
    return if (board.tasks[i].flags.done) 1 else 0;
}

pub fn archived(board: *const Board, i: usize) u16 {
    return if (board.tasks[i].backup.done) 1 else 0;
}

pub fn points(board: *const Board, i: usize) u16 {
    return board.tasks[i].points;
}

pub fn urgent(board: *const Board, i: usize) u16 {
    return if (board.tasks[i].flags.urgent) 1 else 0;
}

// The source branch is real. Each arm can still call a fixed implementation.
pub fn route(board: *Board, draft: *d.Task, i: usize) void {
    complete(if (board.open) &board.tasks[i] else draft);
}

pub fn markChosen(board: *Board, i: usize) void {
    mark(if (board.open) &board.tasks[i].flags else &board.tasks[i].backup);
}

// Capture a target, change BOTH parts of the choice, then write through it.
pub fn captured(board: *Board, draft: *d.Task, i: usize) void {
    const target = if (board.open) &board.tasks[board.selected] else draft;
    board.open = !board.open;
    board.selected = i;
    complete(target);
}

// The host supplies a value. A local draft is independent for this schema.
pub fn isolated(board: *Board, seed: d.Task, i: usize) d.Task {
    var draft = seed;
    complete(&board.tasks[i]);
    complete(&draft);
    return draft;
}
