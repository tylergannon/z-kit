//! Test roster for `pane/`: one line per file, so every test here runs.
comptime {
    _ = @import("canvas.zig");
    _ = @import("gestures.zig");
    _ = @import("marks.zig");
    _ = @import("motion.zig");
    _ = @import("pane.zig");
    _ = @import("pick.zig");
    _ = @import("requests.zig");
    _ = @import("transit_key.zig");
}
