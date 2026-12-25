const std = @import("std");
const maps = @import("build_steps.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    maps.addSteps(b, .{
        .base = b.path("."),
        .target = target,
        .optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe }),
        .gtk = maps.gtkPrerequisite(b, target),
        .run = b.step("run", "Open the Maps window"),
        .tests = b.step("test", "Run the Maps unit tests (no display needed)"),
    });
}
