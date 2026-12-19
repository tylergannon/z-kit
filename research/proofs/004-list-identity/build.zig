const std = @import("std");

pub fn build(b: *std.Build) void {
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests.zig"),
        .target = b.graph.host,
    }) });
    const step = b.step("test", "Run the selection proof");
    step.dependOn(&b.addRunArtifact(tests).step);

    const compare = b.addExecutable(.{
        .name = "compare",
        .root_module = b.createModule(.{
            .root_source_file = b.path("compare.zig"),
            .target = b.graph.host,
            .optimize = .fast,
        }),
    });
    b.step("compare", "Compare pure binding policies").dependOn(&b.addRunArtifact(compare).step);
}
