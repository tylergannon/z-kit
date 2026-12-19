//! Probe both rendered behavior and model layout. The driver varies the
//! number of reachable sibling functions without editing this host on update.
const std = @import("std");
const ui = @import("badge");

pub fn main() void {
    var state: ui.State = .{};
    const scope = state.mount();
    defer state.dispose(scope);
    _ = state.flush(scope, ui.badge).?;
    ui.toggle(&state, 1);
    ui.select(&state, 1);
    const label = state.flush(scope, ui.badge) orelse "-";

    var direct: usize = 0;
    var scalar: usize = 0;
    const index = ui.readIndex(&state);
    var separate: usize = 0;
    for (ui.readers, ui.transforms) |peer, projected| {
        const per_peer_index = peer(&state);
        direct += per_peer_index;
        scalar += projected(index);
        separate += projected(per_peer_index);
    }
    std.debug.print("{s} {d} {d} {d} {d} {d} {d}\n", .{
        label, state.evaluations, state.value.tasks.len, @sizeOf(@TypeOf(state.value)), direct, scalar, separate,
    });
}
