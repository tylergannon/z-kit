//! The control: the same state and the same commands as `state_store.zig`,
//! in plain Zig data with no store. Nothing notices a write. The glue
//! compares and refreshes after every event instead.
const std = @import("std");
const logic = @import("logic");

pub const Item = struct { id: u32, title: []u8 };

pub const State = struct {
    a: std.mem.Allocator,
    note: std.ArrayList(u8) = .empty,
    query: std.ArrayList(u8) = .empty,
    items: std.ArrayList(*Item) = .empty,
    by_key: std.AutoHashMapUnmanaged(u32, *Item) = .empty,
    selected: ?u32 = null,
    next_id: u32 = 0,
    edits: u32 = 0,
};
const Error = std.mem.Allocator.Error;

pub fn init(s: *State, a: std.mem.Allocator, rows: usize) Error!void {
    s.* = .{ .a = a };
    errdefer deinit(s);
    for (0..rows) |_| try append(s);
}

pub fn deinit(s: *State) void {
    for (s.items.items) |item| destroy(s, item);
    s.items.deinit(s.a);
    s.by_key.deinit(s.a);
    s.note.deinit(s.a);
    s.query.deinit(s.a);
    s.* = undefined;
}

fn destroy(s: *State, item: *Item) void {
    s.a.free(item.title);
    s.a.destroy(item);
}

// ------------------------------------------------------------------ reading

pub fn count(s: *State) usize {
    return s.items.items.len;
}

pub fn keyAt(s: *State, i: usize) u32 {
    return s.items.items[i].id;
}

pub fn titleOf(s: *State, key: u32) ?[]const u8 {
    return (s.by_key.get(key) orelse return null).title;
}

pub fn selected(s: *State) ?u32 {
    return s.selected;
}

pub fn note(s: *State) []const u8 {
    return s.note.items;
}

pub fn query(s: *State) []const u8 {
    return s.query.items;
}

fn indexOf(s: *State, key: u32) ?usize {
    for (s.items.items, 0..) |item, i| if (item.id == key) return i;
    return null;
}

fn shownAt(s: *State, i: usize) bool {
    return logic.matches(s.items.items[i].title, s.query.items);
}

// ----------------------------------------------------------------- commands

fn setText(s: *State, into: *std.ArrayList(u8), text: []const u8) Error!void {
    // `text` may be the old contents, so copy before clearing.
    const copy = try s.a.dupe(u8, text);
    defer s.a.free(copy);
    into.clearRetainingCapacity();
    try into.appendSlice(s.a, copy);
}

pub fn setNote(s: *State, text: []const u8, upper: bool) Error!void {
    try setText(s, &s.note, text);
    if (upper) logic.upper(s.note.items);
}

pub fn setQuery(s: *State, text: []const u8) Error!void {
    try setText(s, &s.query, text);
}

pub fn select(s: *State, key: ?u32) void {
    s.selected = key;
}

pub fn selectNext(s: *State) void {
    const n = count(s);
    var from: usize = 0;
    if (s.selected) |key| {
        const i = indexOf(s, key).?;
        if (shownAt(s, i)) {
            from = i + 1;
            for (from..n) |j| if (shownAt(s, j)) return select(s, keyAt(s, j));
            return;
        }
    }
    for (from..n) |j| if (shownAt(s, j)) return select(s, keyAt(s, j));
}

pub fn edit(s: *State) Error!void {
    const key = s.selected orelse return;
    const item = s.by_key.get(key).?;
    s.edits += 1;
    const base = item.title[0 .. std.mem.indexOf(u8, item.title, " (") orelse item.title.len];
    const new = try s.a.print("{s} (edit {d})", .{ base, s.edits });
    s.a.free(item.title);
    item.title = new;
}

pub fn append(s: *State) Error!void {
    try s.items.ensureUnusedCapacity(s.a, 1);
    try s.by_key.ensureUnusedCapacity(s.a, 1);
    const item = try s.a.create(Item);
    errdefer s.a.destroy(item);
    const title = try logic.makeTitle(s.a, s.next_id);
    defer s.a.free(title);
    item.* = .{ .id = s.next_id, .title = try s.a.dupe(u8, title) };
    s.items.appendAssumeCapacity(item);
    s.by_key.putAssumeCapacity(item.id, item);
    s.next_id += 1;
}

fn removeAt(s: *State, i: usize) void {
    const item = s.items.orderedRemove(i);
    const was_selected = s.selected == item.id;
    _ = s.by_key.remove(item.id);
    destroy(s, item);
    if (!was_selected) return;
    const n = count(s);
    for (i..n) |j| if (shownAt(s, j)) return select(s, keyAt(s, j));
    var j = i;
    while (j > 0) {
        j -= 1;
        if (shownAt(s, j)) return select(s, keyAt(s, j));
    }
    select(s, null);
}

pub fn remove(s: *State) void {
    const key = s.selected orelse return;
    removeAt(s, indexOf(s, key).?);
}

pub fn move(s: *State) void {
    const key = s.selected orelse return;
    const from = indexOf(s, key).?;
    const to = @min(from + 3, count(s) - 1);
    const item = s.items.orderedRemove(from);
    s.items.insertAssumeCapacity(to, item);
}

pub fn several(s: *State) Error!void {
    try edit(s);
    try append(s);
    try append(s);
}

pub fn bothEnds(s: *State) Error!void {
    if (count(s) > 0) removeAt(s, 0);
    try append(s);
}
