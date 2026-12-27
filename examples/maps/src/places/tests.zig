//! Test roster for `places/`: one line per file, so every test here runs.
comptime {
    _ = @import("jump.zig");
    _ = @import("world.zig");
    _ = @import("world_ui.zig");
}
