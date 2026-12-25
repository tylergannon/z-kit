const std = @import("std");

pub fn build(b: *std.Build) void {
    const module = b.addModule("world_tiles", .{
        .root_source_file = b.path("src/root.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    const tests = b.addTest(.{ .root_module = module });
    for ([_][]const u8{ "world", "tokyo", "paris", "portland" }) |name| {
        const file = b.fmt("{s}.pbf", .{name});
        tests.root_module.addAnonymousImport(file, .{ .root_source_file = b.path(b.fmt("testdata/{s}", .{file})) });
    }
    b.step("test", "Run offline tile tests").dependOn(&b.addRunArtifact(tests).step);
}
