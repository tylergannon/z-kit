//! The window's state, kept in the 016 handle store, and the commands that
//! change it. Every write goes through a handle. Nothing here knows GTK.
//!
//! `state_plain.zig` is the same state and the same commands with no store.
//! `PASS.md` says what each command must do.
const std = @import("std");
const h = @import("store");
const logic = @import("logic");

pub const Row = struct { id: u32, title: h.Text = "" };

pub const Root = struct {
    note: h.Text = "",
    query: h.Text = "",
    selected: ?u32 = null,
    next_id: u32 = 0,
    edits: u32 = 0,
    /// How many rows pass the filter. GTK works this out. The glue writes it
    /// here so that the status line can read it like any other state.
    shown: u32 = 0,
};

pub const State = h.Store(Root, Row);
const Error = std.mem.Allocator.Error;

/// Fills in place: the store must not move afterwards.
pub fn init(s: *State, a: std.mem.Allocator, rows: usize) Error!void {
    s.init(a, .{});
    errdefer s.deinit();
    for (0..rows) |_| try append(s);
}

pub fn deinit(s: *State) void {
    s.deinit();
}

// ------------------------------------------------------------------ reading
// Called from inside a view, each of these subscribes the view to what it
// read. Called from a command, it is a plain read.

pub fn count(s: *State) usize {
    return s.len();
}

pub fn keyAt(s: *State, i: usize) u32 {
    return s.keyAt(i);
}

/// Lent until the next write to that title.
pub fn titleOf(s: *State, key: u32) ?[]const u8 {
    const item = s.item(key) orelse return null;
    return item.child("title").get();
}

pub fn selected(s: *State) ?u32 {
    return s.field("selected").get();
}

pub fn note(s: *State) []const u8 {
    return s.field("note").get();
}

pub fn query(s: *State) []const u8 {
    return s.field("query").get();
}

fn indexOf(s: *State, key: u32) ?usize {
    for (0..s.len()) |i| if (s.keyAt(i) == key) return i;
    return null;
}

fn shownAt(s: *State, i: usize) bool {
    return logic.matches(s.at(i).child("title").get(), query(s));
}

// ----------------------------------------------------------------- commands

pub fn setNote(s: *State, text: []const u8, upper: bool) Error!void {
    if (!upper) return s.field("note").set(text);
    const copy = try s.core.a.dupe(u8, text);
    defer s.core.a.free(copy);
    logic.upper(copy);
    try s.field("note").set(copy);
}

pub fn setQuery(s: *State, text: []const u8) Error!void {
    try s.field("query").set(text);
}

pub fn select(s: *State, key: ?u32) void {
    s.field("selected").set(key);
}

pub fn selectNext(s: *State) void {
    const n = s.len();
    var from: usize = 0;
    if (selected(s)) |key| {
        const i = indexOf(s, key).?;
        if (shownAt(s, i)) {
            from = i + 1;
            // On the last shown row nothing changes.
            for (from..n) |j| if (shownAt(s, j)) return select(s, s.keyAt(j));
            return;
        }
    }
    for (from..n) |j| if (shownAt(s, j)) return select(s, s.keyAt(j));
}

pub fn edit(s: *State) Error!void {
    const key = selected(s) orelse return;
    const title = s.item(key).?.child("title");
    const edits = s.field("edits");
    const k = edits.get() + 1;
    edits.set(k);
    const old = title.get();
    const base = old[0 .. std.mem.indexOf(u8, old, " (") orelse old.len];
    // The old text is lent only until the write, so build the new one first.
    const new = try s.core.a.print("{s} (edit {d})", .{ base, k });
    defer s.core.a.free(new);
    try title.set(new);
}

pub fn append(s: *State) Error!void {
    const next = s.field("next_id");
    const id = next.get();
    const title = try logic.makeTitle(s.core.a, id);
    defer s.core.a.free(title);
    _ = s.append(id, .{ .id = id, .title = title }) catch |e| switch (e) {
        error.DuplicateKey => unreachable,
        error.OutOfMemory => return error.OutOfMemory,
    };
    next.set(id + 1);
}

fn removeAt(s: *State, i: usize) void {
    const was_selected = selected(s) == s.keyAt(i);
    s.remove(i);
    if (!was_selected) return;
    const n = s.len();
    for (i..n) |j| if (shownAt(s, j)) return select(s, s.keyAt(j));
    var j = i;
    while (j > 0) {
        j -= 1;
        if (shownAt(s, j)) return select(s, s.keyAt(j));
    }
    select(s, null);
}

pub fn remove(s: *State) void {
    const key = selected(s) orelse return;
    removeAt(s, indexOf(s, key).?);
}

/// The store has no single "move". Three swaps of neighbours do it.
pub fn move(s: *State) void {
    const key = selected(s) orelse return;
    const from = indexOf(s, key).?;
    const to = @min(from + 3, s.len() - 1);
    for (from..to) |k| s.swap(k, k + 1);
}

pub fn several(s: *State) Error!void {
    try edit(s);
    try append(s);
    try append(s);
}

pub fn bothEnds(s: *State) Error!void {
    if (s.len() > 0) removeAt(s, 0);
    try append(s);
}
