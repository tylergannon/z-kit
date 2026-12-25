//! Test roster for `portland/`: one line per file, so every test here runs.
comptime {
    _ = @import("clock.zig");
    _ = @import("hours.zig");
    _ = @import("mapdata.zig");
    _ = @import("pins.zig");
    _ = @import("render.zig");
    _ = @import("search.zig");
    _ = @import("sprites.zig");
}
