pub const Flags = struct {
    done: bool = false,
    urgent: bool = false,
};

pub const Task = struct {
    flags: Flags = .{},
    backup: Flags = .{},
    points: u16 = 0,
};

pub const Model = struct {
    tasks: []Task,
    selected: usize = 0,
    open: bool = true,
};
