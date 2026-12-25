//! Exposes portable native sources to standalone apps without importing their build scripts.
const std = @import("std");
pub const zui = @import("zui/build_steps.zig");

pub fn build(b: *std.Build) void {
    _ = b.addModule("z_kit", .{
        .root_source_file = b.path("root.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
}
