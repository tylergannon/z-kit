//! Test roster for `guides/`: one line per file, so every test here runs.
comptime {
    _ = @import("guide_file.zig");
    _ = @import("guides.zig");
    _ = @import("guides_ui.zig");
}
