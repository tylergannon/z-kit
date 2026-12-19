//! Recording host for the experiment. Flush once per input batch.
const std = @import("std");
const ui = @import("badge");
const testing = std.testing;

pub fn main() void {
    var state: ui.State = .{};
    const scope = state.mount();
    defer state.dispose(scope);
    trace("mount", &state, scope);
    ui.toggle(&state, 1);
    trace("toggle hidden row", &state, scope);
    ui.select(&state, 1);
    trace("select row 1", &state, scope);
    ui.toggle(&state, 1);
    trace("toggle selected row", &state, scope);
}

fn trace(action: []const u8, state: *ui.State, scope: ui.State.EffectScope) void {
    const patch = state.flush(scope, ui.badge) orelse "(no patch)";
    std.debug.print("{s}: {s} (evaluations={d})\n", .{ action, patch, state.evaluations });
}

test "selection changes dependencies even when the label stays identical" {
    var state: ui.State = .{};
    const scope = state.mount();
    defer state.dispose(scope);
    try testing.expectEqualStrings("open", state.flush(scope, ui.badge).?);
    ui.select(&state, 1);
    try testing.expect(state.flush(scope, ui.badge) == null);
    try testing.expectEqual(2, state.evaluations);
    ui.toggle(&state, 0);
    try testing.expect(state.flush(scope, ui.badge) == null);
    try testing.expectEqual(2, state.evaluations);
    ui.toggle(&state, 1);
    try testing.expectEqualStrings("done", state.flush(scope, ui.badge).?);
}

test "equal writes skip evaluation and two changes coalesce at flush" {
    var state: ui.State = .{};
    const scope = state.mount();
    defer state.dispose(scope);
    _ = state.flush(scope, ui.badge);
    ui.select(&state, 0);
    try testing.expect(state.flush(scope, ui.badge) == null);
    try testing.expectEqual(1, state.evaluations);
    ui.toggle(&state, 0);
    ui.toggle(&state, 0);
    try testing.expect(state.flush(scope, ui.badge) == null);
    try testing.expectEqual(2, state.evaluations);
}

test "retired work cannot run or dispose the next occupant" {
    var state: ui.State = .{};
    const old = state.mount();
    _ = state.flush(old, ui.badge);
    ui.toggle(&state, 0);
    state.dispose(old);
    try testing.expect(state.flush(old, ui.badge) == null);
    const current = state.mount();
    defer state.dispose(current);
    state.dispose(old);
    try testing.expect(state.flush(old, ui.badge) == null);
    try testing.expectEqualStrings("done", state.flush(current, ui.badge).?);
    try testing.expectEqual(2, state.evaluations);
}
