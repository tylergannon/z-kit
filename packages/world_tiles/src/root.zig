//! Standalone Web Mercator, vector tile decoding and worker-side tile storage.
pub const mercator = @import("mercator.zig");
pub const mvt = @import("mvt.zig");

test {
    _ = mercator;
    _ = mvt;
}
