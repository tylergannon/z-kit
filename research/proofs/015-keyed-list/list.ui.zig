//! Ordinary Zig over a standard list. No call here is specific to the trial.
const std = @import("std");
const d = @import("domain");
const Allocator = std.mem.Allocator;

fn fresh(m: *d.Model, points: u16) d.Task {
    defer m.next_id += 1;
    return .{ .id = m.next_id, .points = points };
}

pub fn add(m: *d.Model, gpa: Allocator, points: u16) !void {
    try m.tasks.append(gpa, fresh(m, points));
}

pub fn addFront(m: *d.Model, gpa: Allocator, points: u16) !void {
    try m.tasks.insert(gpa, 0, fresh(m, points));
}

pub fn insertAt(m: *d.Model, gpa: Allocator, i: usize, points: u16) !void {
    try m.tasks.insert(gpa, @min(i, m.tasks.items.len), fresh(m, points));
}

pub fn duplicate(m: *d.Model, gpa: Allocator, i: usize) !void {
    if (i >= m.tasks.items.len) return;
    var copy = m.tasks.items[i];
    copy.id = fresh(m, 0).id;
    try m.tasks.insert(gpa, i + 1, copy);
}

pub fn remove(m: *d.Model, i: usize) void {
    if (i < m.tasks.items.len) _ = m.tasks.orderedRemove(i);
}

pub fn removeFast(m: *d.Model, i: usize) void {
    if (i < m.tasks.items.len) _ = m.tasks.swapRemove(i);
}

pub fn clearDone(m: *d.Model) void {
    var kept: usize = 0;
    for (m.tasks.items) |task| {
        if (task.flags.done) continue;
        m.tasks.items[kept] = task;
        kept += 1;
    }
    m.tasks.shrinkRetainingCapacity(kept);
}

pub fn replaceAll(m: *d.Model, gpa: Allocator) !void {
    m.tasks.clearRetainingCapacity();
    try m.tasks.append(gpa, fresh(m, 7));
    try m.tasks.append(gpa, fresh(m, 3));
}

pub fn raise(m: *d.Model, i: usize) void {
    if (i == 0 or i >= m.tasks.items.len) return;
    std.mem.swap(d.Task, &m.tasks.items[i - 1], &m.tasks.items[i]);
}

pub fn sortByPoints(m: *d.Model) void {
    std.mem.sort(d.Task, m.tasks.items, {}, fewer);
}

fn fewer(_: void, a: d.Task, b: d.Task) bool {
    return a.points < b.points;
}

pub fn reverse(m: *d.Model) void {
    std.mem.reverse(d.Task, m.tasks.items);
}

pub fn rotate(m: *d.Model) void {
    if (m.tasks.items.len > 1) std.mem.rotate(d.Task, m.tasks.items, 1);
}

pub fn bump(m: *d.Model, i: usize) void {
    if (i < m.tasks.items.len) m.tasks.items[i].points +|= 1;
}

pub fn toggle(m: *d.Model, i: usize) void {
    if (i >= m.tasks.items.len) return;
    const flags = &m.tasks.items[i].flags;
    flags.done = !flags.done;
}

pub fn flag(m: *d.Model, i: usize) void {
    if (i < m.tasks.items.len) m.tasks.items[i].flags.urgent = true;
}

pub fn select(m: *d.Model, i: usize) void {
    m.selected = if (i < m.tasks.items.len) m.tasks.items[i].id else null;
}

pub fn removeSelected(m: *d.Model) void {
    const id = m.selected orelse return;
    for (m.tasks.items, 0..) |task, i| {
        if (task.id == id) return remove(m, i);
    }
}

// Undo of a removal: the same task, key included, goes back in.
pub fn putBack(m: *d.Model, gpa: Allocator, i: usize, task: d.Task) !void {
    try m.tasks.insert(gpa, @min(i, m.tasks.items.len), task);
}

// A handler that changes the list and then reports failure.
pub fn addThenFail(m: *d.Model, gpa: Allocator) !void {
    try add(m, gpa, 1);
    return error.Rejected;
}
