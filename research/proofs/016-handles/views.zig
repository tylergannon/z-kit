//! Views written by hand in the form a compiler would emit, as in 015.
//! An item is named by its key.
const std = @import("std");
const d = @import("domain");
const h = @import("store");
pub const Board = h.Store(d.Root, d.Task);

pub fn done(s: *Board, id: u32) u16 {
    const task = s.item(id) orelse return h.missing;
    return @intFromBool(task.child("flags").child("done").get());
}

pub fn urgent(s: *Board, id: u32) u16 {
    const task = s.item(id) orelse return h.missing;
    return @intFromBool(task.child("flags").child("urgent").get());
}

pub fn points(s: *Board, id: u32) u16 {
    const task = s.item(id) orelse return h.missing;
    return task.child("points").get();
}

/// A number standing for the text, so a view can show it in sixteen bits.
pub fn code(text: []const u8) u16 {
    return @intCast(std.hash.Wyhash.hash(0, text) % h.missing);
}

pub fn title(s: *Board, id: u32) u16 {
    const task = s.item(id) orelse return h.missing;
    return code(task.child("title").get());
}

/// Follows the list's shape only.
pub fn count(s: *Board, _: u32) u16 {
    return @intCast(s.len());
}

/// Follows a position: whoever is first.
pub fn first(s: *Board, _: u32) u16 {
    if (s.len() == 0) return h.missing;
    return s.at(0).child("points").get();
}

/// Follows one item by key until it is removed, wherever it moves.
pub fn chosen(s: *Board, _: u32) u16 {
    const id = s.field("selected").get() orelse return h.missing;
    const task = s.item(id) orelse return h.missing;
    return task.child("points").get();
}
