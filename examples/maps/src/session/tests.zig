//! Test roster for `session/`: one line per file, so every test here runs.
comptime {
    _ = @import("check.zig");
    _ = @import("kept.zig");
    _ = @import("saving.zig");
    _ = @import("session.zig");
    _ = @import("settings.zig");
}
