const std = @import("std");
const maps = @import("build_steps.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    const options = .{ .target = target, .optimize = optimize };
    const kit = b.dependency("z_kit", options);
    const compiler = @import("z_kit").zui.Compiler.init(b, kit.path("."), .{
        .kit = kit.module("z_kit"),
        .graph = b.dependency("reactive_graph", options).module("reactive_graph"),
        .stores = b.dependency("reactive_stores", options).module("reactive_stores"),
    });
    maps.addSteps(b, compiler, .{
        .base = b.path("."),
        .target = target,
        .optimize = optimize,
        .gtk = maps.gtkPrerequisite(b, target),
        .run = b.step("run", "Open the Maps window"),
        .tests = b.step("test", "Run the Maps unit tests (no display needed)"),
    });
}
