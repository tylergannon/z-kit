pub const Issue = struct {
    id: u64,
    hidden: bool = false,
};

pub const Node = struct {
    id: u64,
    title: []const u8 = "",
    open: bool = false,
    dependencies: []const u64 = &.{},
};

pub const Context = struct {
    /// At most max_nodes records, each with a unique ID.
    nodes: []const Node,

    pub const max_nodes = 64;

    pub fn indexOf(ctx: *const Context, id: u64) ?usize {
        for (ctx.nodes, 0..) |node, index| {
            if (node.id == id) return index;
        }
        return null;
    }
};

pub fn visible(issue: *const Issue, ctx: *const Context) bool {
    return !issue.hidden and ctx.indexOf(issue.id) != null;
}
