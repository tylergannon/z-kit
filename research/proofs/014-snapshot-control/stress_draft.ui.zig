// Output of source(8, "draft") in research/reviews/013-independent/growth.py, unedited below.
const d = @import("domain");
const Board = @import("ui").State(d.Model);
pub fn start(s: *Board, draft: *d.Task) void {
    stage0(&s.tasks[0], draft);
}
fn stage0(a: *d.Task, b: *d.Task) void {
    const target = if (a.flags.done) &a.flags else &b.flags;
    stage1(a, b, target);
}
fn stage1(a: *d.Task, b: *d.Task, x0: *d.Flags) void {
    const target = if (a.flags.urgent) &a.flags else &b.flags;
    stage2(a, b, x0, target);
}
fn stage2(a: *d.Task, b: *d.Task, x0: *d.Flags, x1: *d.Flags) void {
    const target = if (a.backup.done) &a.flags else &b.flags;
    stage3(a, b, x0, x1, target);
}
fn stage3(a: *d.Task, b: *d.Task, x0: *d.Flags, x1: *d.Flags, x2: *d.Flags) void {
    const target = if (a.backup.urgent) &a.flags else &b.flags;
    stage4(a, b, x0, x1, x2, target);
}
fn stage4(a: *d.Task, b: *d.Task, x0: *d.Flags, x1: *d.Flags, x2: *d.Flags, x3: *d.Flags) void {
    const target = if (b.flags.done) &a.flags else &b.flags;
    stage5(a, b, x0, x1, x2, x3, target);
}
fn stage5(a: *d.Task, b: *d.Task, x0: *d.Flags, x1: *d.Flags, x2: *d.Flags, x3: *d.Flags, x4: *d.Flags) void {
    const target = if (b.flags.urgent) &a.flags else &b.flags;
    stage6(a, b, x0, x1, x2, x3, x4, target);
}
fn stage6(a: *d.Task, b: *d.Task, x0: *d.Flags, x1: *d.Flags, x2: *d.Flags, x3: *d.Flags, x4: *d.Flags, x5: *d.Flags) void {
    const target = if (b.backup.done) &a.flags else &b.flags;
    stage7(a, b, x0, x1, x2, x3, x4, x5, target);
}
fn stage7(a: *d.Task, b: *d.Task, x0: *d.Flags, x1: *d.Flags, x2: *d.Flags, x3: *d.Flags, x4: *d.Flags, x5: *d.Flags, x6: *d.Flags) void {
    const target = if (b.backup.urgent) &a.flags else &b.flags;
    finish(x0, x1, x2, x3, x4, x5, x6, target);
}
fn finish(x0: *d.Flags, x1: *d.Flags, x2: *d.Flags, x3: *d.Flags, x4: *d.Flags, x5: *d.Flags, x6: *d.Flags, x7: *d.Flags) void {
    x0.done = !x0.done;
    x1.done = !x1.done;
    x2.done = !x2.done;
    x3.done = !x3.done;
    x4.done = !x4.done;
    x5.done = !x5.done;
    x6.done = !x6.done;
    x7.done = !x7.done;
}
