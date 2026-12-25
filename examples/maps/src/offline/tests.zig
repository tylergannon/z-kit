//! Test roster for `offline/`: one line per file, so every test here runs.
comptime {
    _ = @import("areas.zig");
    _ = @import("areas_ui.zig");
    _ = @import("netctl.zig");
    _ = @import("overlay.zig");
}
