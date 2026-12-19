pub const Flags = struct { done: bool = false, urgent: bool = false };
pub const Task = struct {
    flags: Flags = .{},
    owner: ?u16 = null,
    points: u16 = 0,
};
pub const Model = struct {
    tasks: []Task,
    selected: usize = 0,
    open: bool = true,
};

// Ordinary application code. No access to storage through these fields.
pub fn score(flags: Flags) u16 {
    return if (flags.done) 2 else if (flags.urgent) 1 else 0;
}
