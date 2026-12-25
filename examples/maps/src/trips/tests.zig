//! Test roster for `trips/`: one line per file, so every test here runs.
comptime {
    _ = @import("far.zig");
    _ = @import("route.zig");
    _ = @import("trail.zig");
    _ = @import("trip.zig");
    _ = @import("trip_file.zig");
    _ = @import("trip_panel.zig");
}
