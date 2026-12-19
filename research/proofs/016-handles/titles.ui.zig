//! Text commands as ordinary Zig, beside 015's list.ui.zig.
const std = @import("std");
const d = @import("domain");

pub fn rename(m: *d.Model, i: usize, text: []const u8) void {
    if (i < m.tasks.items.len) m.tasks.items[i].title = text;
}

pub fn clearTitle(m: *d.Model, i: usize) void {
    if (i < m.tasks.items.len) m.tasks.items[i].title = "";
}

pub fn swapTitles(m: *d.Model, i: usize, j: usize) void {
    const n = m.tasks.items.len;
    if (i >= n or j >= n) return;
    std.mem.swap([]const u8, &m.tasks.items[i].title, &m.tasks.items[j].title);
}

pub fn copyTitle(m: *d.Model, from: usize, to: usize) void {
    const n = m.tasks.items.len;
    if (from >= n or to >= n) return;
    m.tasks.items[to].title = m.tasks.items[from].title;
}

// Replaces a whole task but keeps its key.
pub fn reset(m: *d.Model, i: usize, text: []const u8) void {
    if (i >= m.tasks.items.len) return;
    const task = &m.tasks.items[i];
    task.* = .{ .id = task.id, .points = 1, .title = text };
}
