//! Where may a generator extract scalar parameters? Four hand-lowered
//! variants of one visibility guard using the same recorder as proof 001.
const std = @import("std");
const State = @import("signals").SignalStore(struct {
    visible: bool = false,
    done: bool = false,
});

fn original(s: *State) []const u8 {
    if (!s.read(&s.value.visible)) return "hidden";
    return if (s.read(&s.value.done)) "done" else "open";
}

fn label(done: bool) []const u8 {
    return if (done) "done" else "open";
}

fn guarded(s: *State) []const u8 {
    if (!s.read(&s.value.visible)) return "hidden";
    return label(s.read(&s.value.done));
}

fn eager(s: *State) []const u8 {
    const done = s.read(&s.value.done);
    if (!s.read(&s.value.visible)) return "hidden";
    return label(done);
}

fn untracked(s: *State) []const u8 {
    if (!s.read(&s.value.visible)) return "hidden";
    return label(s.value.done);
}

test "eager extraction adds an unnecessary dependency while hidden" {
    inline for (.{ original, guarded, eager }, 0..) |render, i| {
        var state: State = .{};
        const scope = state.mount();
        defer state.dispose(scope);
        try std.testing.expectEqualStrings("hidden", state.flush(scope, render).?);
        state.write(&state.value.done, true);
        try std.testing.expect(state.flush(scope, render) == null);
        const initial = ([_]usize{ 1, 1, 2 })[i];
        try std.testing.expectEqual(initial, state.evaluations);
        state.write(&state.value.visible, true);
        try std.testing.expectEqualStrings("done", state.flush(scope, render).?);
        state.write(&state.value.done, false);
        try std.testing.expectEqualStrings("open", state.flush(scope, render).?);
        try std.testing.expectEqual(initial + 2, state.evaluations);
    }
}

test "a raw scalar bypasses tracking and leaves stale visible output" {
    var state: State = .{};
    state.value.visible = true;
    const scope = state.mount();
    defer state.dispose(scope);
    try std.testing.expectEqualStrings("open", state.flush(scope, untracked).?);
    state.write(&state.value.done, true);
    try std.testing.expect(state.flush(scope, untracked) == null);
    try std.testing.expectEqualStrings("open", state.previous.?);
    try std.testing.expectEqualStrings("done", label(state.value.done));
}
