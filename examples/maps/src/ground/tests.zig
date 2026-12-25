//! Test roster for `ground/`: one line per file, so every test here runs.
comptime {
    _ = @import("carto.zig");
    _ = @import("landmarks.zig");
    _ = @import("layer.zig");
    _ = @import("lookgate.zig");
    _ = @import("names.zig");
    _ = @import("transit.zig");
    _ = @import("worldview.zig");
}
