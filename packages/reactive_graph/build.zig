const std = @import("std");

pub fn build(b: *std.Build) void {
    const graph = b.addModule("reactive_graph", .{
        .root_source_file = b.path("src/root.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    addTests(b, b.step("test", "Run reactive graph tests"), b.path("."), graph);
}

pub fn addTests(b: *std.Build, gate: *std.Build.Step, _: std.Build.LazyPath, graph: *std.Build.Module) void {
    const tests = b.addTest(.{ .root_module = graph });
    gate.dependOn(&b.addRunArtifact(tests).step);
}
