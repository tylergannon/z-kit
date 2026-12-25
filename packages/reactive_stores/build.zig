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
    addTests(b, b.step("test", "Run reactive store tests"), b.path("."), stores);
}

pub fn addTests(b: *std.Build, gate: *std.Build.Step, base: std.Build.LazyPath, stores: *std.Build.Module) void {
    const tests = b.addTest(.{ .root_module = stores });
    gate.dependOn(&b.addRunArtifact(tests).step);

    const invalid = b.addObject(.{
        .name = "invalid-store-option",
        .root_module = b.createModule(.{
            .root_source_file = base.path(b, "src/invalid_option.zig"),
            .target = stores.resolved_target,
            .optimize = stores.optimize,
            .imports = &.{.{ .name = "reactive_stores", .module = stores }},
        }),
    });
    invalid.expect_errors = .{ .contains = "unknown store option skipp" };
    gate.dependOn(&invalid.step);
}
