const std = @import("std");

pub fn build(b: *std.Build) void {
    const graph = b.addModule("reactive_graph", .{
        .root_source_file = b.path("src/root.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    const tests = b.addTest(.{ .root_module = graph });
    b.step("test", "Run reactive graph tests").dependOn(&b.addRunArtifact(tests).step);
}
