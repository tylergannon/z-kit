//! Ordinary Zig that 013's grammar refuses. Each handler names the refusal it
//! is adapted from. Several of 013's fixtures are not compilable Zig as
//! written, so these keep the construct and add a visible effect.
const std = @import("std");
const d = @import("domain");
const Board = @import("ui").State(d.Model);

// SecondMixedAlias: two live-or-draft choices in one body.
pub fn twoJoins(s: *Board, draft: *d.Task, i: usize) void {
    const x = if (s.open) &s.tasks[i] else draft;
    const y = if (s.open) draft else &s.tasks[i];
    edit(x);
    bump(y);
}

fn edit(t: *d.Task) void {
    t.points = 0;
}

fn bump(t: *d.Task) void {
    t.points = t.points +| 1;
}

// MixedRuntimeTargets: a nested choice between two paths.
pub fn nested(s: *Board, i: usize) void {
    const x = if (s.open) &s.tasks[i].flags else if (s.selected == i) &s.tasks[i].flags else &s.tasks[i].backup;
    x.done = !x.done;
}

// MutableReference: a pointer local that is pointed somewhere else.
pub fn rebind(s: *Board, i: usize) void {
    var a = &s.tasks[i];
    a.points = a.points +| 1;
    a = &s.tasks[s.selected];
    a.flags.urgent = !a.flags.urgent;
}

// BorrowedSlice: the whole list as a local.
pub fn sweep(s: *Board) void {
    const all = s.tasks;
    for (all) |*t| t.backup = t.flags;
}

// OpaqueCall: the write happens in code outside this file.
pub fn swapFlags(s: *Board, i: usize) void {
    std.mem.swap(d.Flags, &s.tasks[i].flags, &s.tasks[i].backup);
}

pub fn sortByPoints(s: *Board) void {
    std.mem.sort(d.Task, s.tasks, {}, fewer);
}

fn fewer(_: void, a: d.Task, b: d.Task) bool {
    return a.points < b.points;
}

pub fn clear(s: *Board, i: usize) void {
    @memset(s.tasks[i..][0..1], .{});
}

// EscapingReference: a pointer saved by one handler and used by a later one.
pub fn keep(s: *Board, slot: *?*d.Task, i: usize) void {
    slot.* = &s.tasks[i];
}

pub fn useKept(slot: *?*d.Task) void {
    if (slot.*) |t| t.points = t.points +| 5;
}

// UnsupportedExpression: a pointer that went through an integer.
pub fn viaInteger(s: *Board, i: usize) void {
    const p: *d.Task = @ptrFromInt(@intFromPtr(&s.tasks[i]));
    p.points = p.points +| 2;
}

// UnknownName: the helper is chosen at runtime.
pub fn indirect(s: *Board, i: usize) void {
    const f: *const fn (*d.Task) void = if (s.open) &edit else &bump;
    f(&s.tasks[i]);
}

// UnsupportedResult: a helper returns a pointer.
fn pick(s: *Board, i: usize) *d.Task {
    return if (s.tasks[i].flags.done) &s.tasks[i] else &s.tasks[s.selected];
}

pub fn viaResult(s: *Board, i: usize) void {
    pick(s, i).flags.urgent = true;
}
