const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const graph = b.dependency("reactive_graph", .{ .target = target, .optimize = optimize });
    const stores = b.addModule("reactive_stores", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "reactive_graph", .module = graph.module("reactive_graph") }},
    });
    const tests = b.addTest(.{ .root_module = stores });
    const test_step = b.step("test", "Run reactive store tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);

    const invalid = b.addObject(.{
        .name = "invalid-store-option",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/invalid_option.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "reactive_stores", .module = stores }},
        }),
    });
    invalid.expect_errors = .{ .contains = "unknown store option skipp" };
    test_step.dependOn(&invalid.step);
}
