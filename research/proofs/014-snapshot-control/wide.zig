//! 013's domain with each row padded to 256 bytes. Timing only.
pub const Flags = struct {
    done: bool = false,
    urgent: bool = false,
};

pub const Pad = struct {
    p00: u64 = 0,
    p01: u64 = 0,
    p02: u64 = 0,
    p03: u64 = 0,
    p04: u64 = 0,
    p05: u64 = 0,
    p06: u64 = 0,
    p07: u64 = 0,
    p08: u64 = 0,
    p09: u64 = 0,
    p10: u64 = 0,
    p11: u64 = 0,
    p12: u64 = 0,
    p13: u64 = 0,
    p14: u64 = 0,
    p15: u64 = 0,
    p16: u64 = 0,
    p17: u64 = 0,
    p18: u64 = 0,
    p19: u64 = 0,
    p20: u64 = 0,
    p21: u64 = 0,
    p22: u64 = 0,
    p23: u64 = 0,
    p24: u64 = 0,
    p25: u64 = 0,
    p26: u64 = 0,
    p27: u64 = 0,
    p28: u64 = 0,
    p29: u64 = 0,
    p30: u64 = 0,
};

pub const Task = struct {
    flags: Flags = .{},
    backup: Flags = .{},
    points: u16 = 0,
    pad: Pad = .{},
};

pub const Model = struct {
    tasks: []Task,
    selected: usize = 0,
    open: bool = true,
};

comptime {
    if (@sizeOf(Task) != 256) @compileError("row size");
}
