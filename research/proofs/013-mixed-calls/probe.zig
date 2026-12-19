//! Inspection roots only. No allocator or UI callbacks on this write path.
const Store = @import("runtime").Store;
const d = @import("domain");
const ui = @import("component");

export fn exercise(s: *Store, a: *d.Task, b: *d.Task, i: usize) u16 {
    ui.both(s, a, i);
    ui.backup(s, i);
    ui.deposit(s, a, i);
    ui.withdraw(s, a, i);
    ui.between(a, b);
    ui.transfer(s, i);
    ui.previous(s, i);
    ui.choose(s, i);
    ui.captured(s, b, i);
    ui.route(s, a, i);
    ui.markChosen(s, i);
    return ui.scratch(s, i) +| ui.isolated(s, a.*, i).points;
}

// Confirm the analysis can actually see a runtime-selected call.
export fn calibration(f: *const fn (*d.Task) callconv(.c) void, target: *d.Task) void {
    f(target);
}
