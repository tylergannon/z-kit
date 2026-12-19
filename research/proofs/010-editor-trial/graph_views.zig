const d = @import("domain");

/// Returns the nearest open dependency's borrowed title, including empty titles.
/// Breadth-first search breaks ties by dependency list order. Missing IDs are
/// skipped, a missing root yields null, and the root cannot block itself.
pub fn blocker(issue: *const d.Issue, ctx: *const d.Context) ?[]const u8 {
    const capacity = d.Context.max_nodes;
    if (ctx.nodes.len > capacity) @panic("graph capacity exceeded");
    const root = ctx.indexOf(issue.id) orelse return null;

    var seen: [capacity]bool = undefined;
    @memset(&seen, false);
    var queue: [capacity]usize = undefined;
    seen[root] = true;
    queue[0] = root;
    var head: usize = 0;
    var tail: usize = 1;
    while (head < tail) : (head += 1) {
        for (ctx.nodes[queue[head]].dependencies) |id| {
            const next = ctx.indexOf(id) orelse continue;
            if (seen[next]) continue;
            const node = ctx.nodes[next];
            if (node.open) return node.title;
            seen[next] = true;
            queue[tail] = next;
            tail += 1;
        }
    }
    return null;
}
