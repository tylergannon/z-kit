const std = @import("std");

pub fn build(b: *std.Build) void {
    const services = b.addModule("world_services", .{
        .root_source_file = b.path("src/root.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    addTests(b, b.step("test", "Run world services tests without network access"), b.path("."), services);
}

pub fn addTests(b: *std.Build, gate: *std.Build.Step, base: std.Build.LazyPath, services: *std.Build.Module) void {
    gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = services })).step);
    const fixtures = b.createModule(.{
        .root_source_file = base.path(b, "testdata/tests.zig"),
        .target = services.resolved_target,
        .optimize = services.optimize,
    });
    fixtures.addImport("world_services", services);
    gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = fixtures })).step);
}
