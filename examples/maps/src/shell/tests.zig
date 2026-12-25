//! Test roster for `shell/`: one line per file, so every test here runs.
comptime {
    _ = @import("header.zig");
    _ = @import("prefs_dialog.zig");
    _ = @import("shell.zig");
}
