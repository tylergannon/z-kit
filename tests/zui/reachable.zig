//! Forces Zig to analyze the entire mount path of a negative fixture.
comptime {
    _ = &@import("component").mount;
}
