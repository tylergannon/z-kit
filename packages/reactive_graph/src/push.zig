//! Owns depth-first invalidation order within a single write.
const Node = @import("graph.zig").Node;

/// Per-node traversal state is empty while recursion holds the cursor.
pub const Traversal = struct {};

// This walk only marks nodes and queues tasks. No user computations
// run until the entire fanout has been marked.
pub fn propagate(n: *Node, push_id: u64) void {
    // Dirty nodes may have consumed their last wake during a failed pull
    // or while paused. Deduplicate within one push, never across writes.
    if (n.last_push == push_id) return;
    n.last_push = push_id;
    var subscribers = n.subscribers.cursor();
    while (subscribers.next()) |handle| {
        defer handle.deinit();
        const sub = handle.get();
        if (sub.stopped) continue;
        if (sub.running and !sub.hasPendingRead(n)) continue;
        if (sub.state == .clean) sub.state = .check;
        if (sub.sender) |sender| {
            sender.notify();
        } else if (sub.immediate != null) {
            sub.rt.immediate.enqueue(&sub.task);
        } else propagate(sub, push_id);
    }
}
