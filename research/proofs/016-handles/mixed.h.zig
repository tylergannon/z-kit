//! Proof 013's handlers with every mutating helper taking a handle. Compare
//! with ../013-mixed-calls/mixed.ui.zig line for line.
const d = @import("domain");
const h = @import("store");
const ui = @import("board");
const Board = ui.Board;
const Task = ui.Task;
const Flags = ui.Flags;

// Two calls to one helper in a single handler. Definitions follow callers.
pub fn both(board: *Board, draft: Task, i: usize) void {
    complete(board.at(i));
    complete(draft);
}

pub fn live(board: *Board, i: usize) void {
    complete(board.at(i));
}

pub fn ordinary(draft: Task) void {
    complete(draft);
}

fn complete(task: Task) void {
    const flags = task.child("flags");
    mark(flags);
    const points = task.child("points");
    points.set(points.get() +| 1);
}

fn mark(f: Flags) void {
    f.child("done").set(true);
}

pub fn backup(board: *Board, i: usize) void {
    mark(board.at(i).child("backup"));
}

pub fn scratch(board: *Board, i: usize) u16 {
    var draft = board.at(i).get();
    complete(h.plain(&draft));
    return draft.points;
}

pub fn previous(board: *Board, i: usize) void {
    const selected = board.field("selected");
    const old = board.at(selected.get());
    const saved = old.get();
    selected.set(i);
    complete(old);
    board.at(i).child("points").set(score(saved));
}

fn score(task: d.Task) u16 {
    return if (task.flags.done) task.points else 0;
}

// Two names may refer to exactly the same object. Reads after writes matter.
fn movePoint(from: Task, to: Task) void {
    const out = from.child("points");
    out.set(out.get() -| 1);
    const into = to.child("points");
    into.set(into.get() +| 1);
}

pub fn deposit(board: *Board, draft: Task, i: usize) void {
    movePoint(draft, board.at(i));
}

pub fn withdraw(board: *Board, draft: Task, i: usize) void {
    movePoint(board.at(i), draft);
}

pub fn transfer(board: *Board, i: usize) void {
    movePoint(board.at(board.field("selected").get()), board.at(i));
}

pub fn between(a: Task, b: Task) void {
    movePoint(a, b);
}

// Runtime choice of address, same representation on both sides.
pub fn choose(board: *Board, i: usize) void {
    const target = if (board.field("open").get()) board.at(i) else board.at(board.field("selected").get());
    complete(target);
}

pub fn flip(board: *Board) void {
    const open = board.field("open");
    open.set(!open.get());
}

// A live row or a plain draft, chosen while running. One body of `complete`.
pub fn route(board: *Board, draft: Task, i: usize) void {
    complete(if (board.field("open").get()) board.at(i) else draft);
}

pub fn markChosen(board: *Board, i: usize) void {
    mark(if (board.field("open").get()) board.at(i).child("flags") else board.at(i).child("backup"));
}

// Capture a target, change BOTH parts of the choice, then write through it.
pub fn captured(board: *Board, draft: Task, i: usize) void {
    const open = board.field("open");
    const target = if (open.get()) board.at(board.field("selected").get()) else draft;
    open.set(!open.get());
    board.field("selected").set(i);
    complete(target);
}

// The host supplies a value. A local draft is independent for this schema.
pub fn isolated(board: *Board, seed: d.Task, i: usize) d.Task {
    var draft = seed;
    complete(board.at(i));
    complete(h.plain(&draft));
    return draft;
}
