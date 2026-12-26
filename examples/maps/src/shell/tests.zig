//! Test roster for `shell/`: one line per file, so every test here runs.
comptime {
    _ = @import("header.zig");
    _ = @import("layout.zig");
    _ = @import("overview.zig");
    _ = @import("prefs_dialog.zig");
    _ = @import("save_notice.zig");
    _ = @import("shell.zig");
    _ = @import("shortcuts.zig");
    _ = @import("sidebar.zig");
    _ = @import("window.zig");
}
