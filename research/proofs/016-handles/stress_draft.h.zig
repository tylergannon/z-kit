// Output of source(8, "draft") in growth.py, unedited below.
const ui = @import("board");
pub fn start(s: *ui.Board, draft: ui.Task) void {
    stage0(s.at(0), draft);
}
fn stage0(a: ui.Task, b: ui.Task) void {
    const target = if (a.child("flags").child("done").get()) a.child("flags") else b.child("flags");
    stage1(a, b, target);
}
fn stage1(a: ui.Task, b: ui.Task, x0: ui.Flags) void {
    const target = if (a.child("flags").child("urgent").get()) a.child("flags") else b.child("flags");
    stage2(a, b, x0, target);
}
fn stage2(a: ui.Task, b: ui.Task, x0: ui.Flags, x1: ui.Flags) void {
    const target = if (a.child("backup").child("done").get()) a.child("flags") else b.child("flags");
    stage3(a, b, x0, x1, target);
}
fn stage3(a: ui.Task, b: ui.Task, x0: ui.Flags, x1: ui.Flags, x2: ui.Flags) void {
    const target = if (a.child("backup").child("urgent").get()) a.child("flags") else b.child("flags");
    stage4(a, b, x0, x1, x2, target);
}
fn stage4(a: ui.Task, b: ui.Task, x0: ui.Flags, x1: ui.Flags, x2: ui.Flags, x3: ui.Flags) void {
    const target = if (b.child("flags").child("done").get()) a.child("flags") else b.child("flags");
    stage5(a, b, x0, x1, x2, x3, target);
}
fn stage5(a: ui.Task, b: ui.Task, x0: ui.Flags, x1: ui.Flags, x2: ui.Flags, x3: ui.Flags, x4: ui.Flags) void {
    const target = if (b.child("flags").child("urgent").get()) a.child("flags") else b.child("flags");
    stage6(a, b, x0, x1, x2, x3, x4, target);
}
fn stage6(a: ui.Task, b: ui.Task, x0: ui.Flags, x1: ui.Flags, x2: ui.Flags, x3: ui.Flags, x4: ui.Flags, x5: ui.Flags) void {
    const target = if (b.child("backup").child("done").get()) a.child("flags") else b.child("flags");
    stage7(a, b, x0, x1, x2, x3, x4, x5, target);
}
fn stage7(a: ui.Task, b: ui.Task, x0: ui.Flags, x1: ui.Flags, x2: ui.Flags, x3: ui.Flags, x4: ui.Flags, x5: ui.Flags, x6: ui.Flags) void {
    const target = if (b.child("backup").child("urgent").get()) a.child("flags") else b.child("flags");
    finish(x0, x1, x2, x3, x4, x5, x6, target);
}
fn finish(x0: ui.Flags, x1: ui.Flags, x2: ui.Flags, x3: ui.Flags, x4: ui.Flags, x5: ui.Flags, x6: ui.Flags, x7: ui.Flags) void {
    x0.child("done").set(!x0.child("done").get());
    x1.child("done").set(!x1.child("done").get());
    x2.child("done").set(!x2.child("done").get());
    x3.child("done").set(!x3.child("done").get());
    x4.child("done").set(!x4.child("done").get());
    x5.child("done").set(!x5.child("done").get());
    x6.child("done").set(!x6.child("done").get());
    x7.child("done").set(!x7.child("done").get());
}
