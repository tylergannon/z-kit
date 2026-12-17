//! Z-Kit root module placeholder.
//!
//! This repository is at its clean-slate architecture reset (Phase 0).
//! See README.md and docs/ARCHITECTURE.md for the unified Z-Kit Web and
//! Z-Kit Native ("Zvelte") architecture and roadmap.

const std = @import("std");

pub const version = "0.0.0";

test "z-kit clean-slate scaffold" {
    try std.testing.expectEqualStrings("0.0.0", version);
}
