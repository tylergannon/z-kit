// Private C calling convention for this proof. Borrow only during the call.
pub const version = 1;
pub const left = 0;
pub const right = 1;
pub const Host = extern struct {
    ctx: *anyopaque,
    read: *const fn (*anyopaque, u32) callconv(.c) u16,
    write: *const fn (*anyopaque, u32, u16) callconv(.c) void,
};
pub const Counts = extern struct { presses: u32 = 0, evaluations: u32 = 0 };
pub const Guest = extern struct {
    abi: u32 = version,
    press: *const fn (*const Host) callconv(.c) void,
    compute: *const fn (*const Host) callconv(.c) u16,
    counts: *const Counts,
};
pub const Entry = *const fn () callconv(.c) *const Guest;

comptime {
    const ptr = @sizeOf(usize);
    if (@sizeOf(Host) != 3 * ptr or @offsetOf(Host, "write") != 2 * ptr or
        @sizeOf(Guest) != 4 * ptr or @offsetOf(Guest, "press") != ptr or
        @offsetOf(Guest, "compute") != 2 * ptr or @sizeOf(Counts) != 8)
        @compileError("unexpected host or guest table layout");
}
