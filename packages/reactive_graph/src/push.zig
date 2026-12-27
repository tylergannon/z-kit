//! Owns depth-first invalidation order within a single write.
const graph = @import("graph.zig");
const Node = graph.Node;

const Cursor = @typeInfo(@TypeOf(graph.SubscriberSet.cursor)).@"fn".return_type.?;

/// One suspended frame of the walk, kept in the node so depth costs no stack
/// and no allocation. A node is entered at most once per push, so one frame
/// per node is enough. All three fields are meaningful only while `parent`
/// is set, and the walk resets the frame as it leaves the node.
pub const Traversal = struct {
    /// Where this node's subscriber scan resumes after a descent returns.
    cursor: Cursor = undefined,
    /// The node to resume on ascent. The write's origin points at itself.
    parent: ?*Node = null,
    /// The strong reference that reached this node, released on ascent.
    /// Unset on the origin, which the writer keeps alive.
    retained: graph.Observer = undefined,
};

// This walk only marks nodes and queues tasks. No user computations
// run until the entire fanout has been marked, so the walk is never
// reentered and no subscriber set changes under a suspended cursor.
pub fn propagate(origin: *Node, push_id: u64) void {
    if (!enter(origin, origin, undefined, push_id)) return;
    var n = origin;
    while (true) {
        if (n.traversal.cursor.next()) |handle| {
            const sub = handle.get();
            if (!mark(n, sub) or !enter(sub, n, handle, push_id)) {
                handle.deinit();
            } else n = sub;
            continue;
        }
        const frame = n.traversal;
        n.traversal = .{};
        if (n == origin) return;
        n = frame.parent.?;
        frame.retained.deinit();
    }
}

/// Opens a frame on `n` unless this push already walked it. Takes over
/// `retained` only when it returns true.
fn enter(n: *Node, parent: *Node, retained: graph.Observer, push_id: u64) bool {
    // Dirty nodes may have consumed their last wake during a failed pull
    // or while paused. Deduplicate within one push, never across writes.
    if (n.last_push == push_id) return false;
    n.last_push = push_id;
    @import("std").debug.assert(n.traversal.parent == null);
    n.traversal = .{ .cursor = n.subscribers.cursor(), .parent = parent, .retained = retained };
    return true;
}

/// Marks one subscriber of `source` and wakes it if it schedules itself.
/// Returns whether the walk continues into the subscriber's own subscribers.
fn mark(source: *const Node, sub: *Node) bool {
    if (sub.stopped) return false;
    if (sub.running and !sub.hasPendingRead(source)) return false;
    if (sub.state == .clean) sub.state = .check;
    if (sub.sender) |sender| {
        sender.notify();
    } else if (sub.immediate != null) {
        sub.rt.immediate.enqueue(&sub.task);
    } else return true;
    return false;
}
