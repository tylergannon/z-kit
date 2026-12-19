//! 015's list commands and the text commands, written against handles.
//! Compare with ../015-keyed-list/list.ui.zig and titles.ui.zig.
const std = @import("std");
const d = @import("domain");
const h = @import("store");

pub const Board = h.Store(d.Root, d.Task);

fn fresh(m: *Board, points: u16) d.Task {
    const next = m.field("next_id");
    defer next.set(next.get() + 1);
    return .{ .id = next.get(), .points = points };
}

pub fn add(m: *Board, points: u16) !void {
    const task = fresh(m, points);
    _ = try m.append(task.id, task);
}

pub fn addFront(m: *Board, points: u16) !void {
    const task = fresh(m, points);
    _ = try m.insert(0, task.id, task);
}

pub fn insertAt(m: *Board, i: usize, points: u16) !void {
    const task = fresh(m, points);
    _ = try m.insert(@min(i, m.len()), task.id, task);
}

pub fn duplicate(m: *Board, i: usize) !void {
    if (i >= m.len()) return;
    var copy = m.at(i).get();
    copy.id = fresh(m, 0).id;
    _ = try m.insert(i + 1, copy.id, copy);
}

pub fn remove(m: *Board, i: usize) void {
    if (i < m.len()) m.remove(i);
}

pub fn removeFast(m: *Board, i: usize) void {
    if (i < m.len()) m.swapRemove(i);
}

pub fn clearDone(m: *Board) void {
    m.retain({}, open);
}

fn open(_: void, task: d.Task) bool {
    return !task.flags.done;
}

pub fn replaceAll(m: *Board) !void {
    m.clear();
    try add(m, 7);
    try add(m, 3);
}

pub fn raise(m: *Board, i: usize) void {
    if (i == 0 or i >= m.len()) return;
    m.swap(i - 1, i);
}

pub fn sortByPoints(m: *Board) void {
    m.sort({}, fewer);
}

fn fewer(_: void, a: d.Task, b: d.Task) bool {
    return a.points < b.points;
}

pub fn reverse(m: *Board) void {
    m.reverse();
}

pub fn rotate(m: *Board) void {
    if (m.len() > 1) m.rotate(1);
}

pub fn bump(m: *Board, i: usize) void {
    if (i >= m.len()) return;
    const points = m.at(i).child("points");
    points.set(points.get() +| 1);
}

pub fn toggle(m: *Board, i: usize) void {
    if (i >= m.len()) return;
    const done = m.at(i).child("flags").child("done");
    done.set(!done.get());
}

pub fn flag(m: *Board, i: usize) void {
    if (i < m.len()) m.at(i).child("flags").child("urgent").set(true);
}

pub fn select(m: *Board, i: usize) void {
    m.field("selected").set(if (i < m.len()) m.keyAt(i) else null);
}

pub fn removeSelected(m: *Board) void {
    const id = m.field("selected").get() orelse return;
    _ = m.removeKey(id);
}

// Undo of a removal: the same task, key included, goes back in.
pub fn putBack(m: *Board, i: usize, task: d.Task) !void {
    _ = try m.insert(@min(i, m.len()), task.id, task);
}

// A handler that changes the list and then reports failure.
pub fn addThenFail(m: *Board) !void {
    try add(m, 1);
    return error.Rejected;
}

pub fn rename(m: *Board, i: usize, text: []const u8) !void {
    if (i < m.len()) try m.at(i).child("title").set(text);
}

pub fn clearTitle(m: *Board, i: usize) !void {
    if (i < m.len()) try m.at(i).child("title").set("");
}

pub fn swapTitles(m: *Board, i: usize, j: usize) void {
    const n = m.len();
    if (i >= n or j >= n) return;
    m.at(i).child("title").swap(m.at(j).child("title"));
}

pub fn copyTitle(m: *Board, from: usize, to: usize) !void {
    const n = m.len();
    if (from >= n or to >= n) return;
    try m.at(to).child("title").set(m.at(from).child("title").get());
}

// Replaces a whole task but keeps its key.
pub fn reset(m: *Board, i: usize, text: []const u8) !void {
    if (i >= m.len()) return;
    const task = m.at(i);
    try task.set(.{ .id = task.child("id").get(), .points = 1, .title = text });
}
