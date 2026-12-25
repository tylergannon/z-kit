//! Test roster for `pane/`: one line per file, so every test here runs.
comptime {
    _ = @import("canvas.zig");
    _ = @import("marks.zig");
    _ = @import("pane.zig");
}
