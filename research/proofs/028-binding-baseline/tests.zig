const t = @import("std").testing;
const app = @import("component");

// Each flush yields one complete tuple or nothing. Expected values are
// independent of the authored predicates and of any future tracking strategy.
test "one edit reaches both readers and cancelling edits publish nothing" {
    var state = app.mount(.{});
    try t.expectEqual([2]usize{ 0, 0 }, app.flush(&state).?);
    app.click(&state.model, 0);
    try t.expect(state.model.tasks[0].done);
    try t.expectEqual([2]usize{ 1, 1 }, app.flush(&state).?);
    try t.expect(app.flush(&state) == null);
    app.click(&state.model, 0);
    app.click(&state.model, 0);
    try t.expect(app.flush(&state) == null);
}

test "an equal urgent count becomes sensitive to urgency, then stops" {
    var state = app.mount(.{});
    _ = app.flush(&state);
    app.click(&state.model, 1);
    try t.expectEqual([2]usize{ 1, 0 }, app.flush(&state).?);
    app.mark(&state.model, 1, true);
    try t.expectEqual([2]usize{ 1, 1 }, app.flush(&state).?);
    app.click(&state.model, 1);
    try t.expectEqual([2]usize{ 0, 0 }, app.flush(&state).?);
    app.mark(&state.model, 1, false);
    try t.expect(app.flush(&state) == null);
}

test "multiple instances and edits in one batch" {
    var a = app.mount(.{});
    var b = app.mount(.{});
    _ = app.flush(&a);
    _ = app.flush(&b);
    app.click(&a.model, 0);
    app.click(&a.model, 1);
    try t.expectEqual([2]usize{ 2, 1 }, app.flush(&a).?);
    try t.expect(app.flush(&b) == null);
    try t.expect(!b.model.tasks[0].done);
}
