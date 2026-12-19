const std = @import("std");

pub fn build(b: *std.Build) void {
    const test_step = b.step("test", "Run Q004 and verify both boundary diagnostics");
    const proof = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("proof.zig"),
        .target = b.graph.host,
    }) });
    test_step.dependOn(&b.addRunArtifact(proof).step);

    const checks = [_]struct { file: []const u8, diagnostic: []const u8 }{
        .{
            .file = "shallow_copy.zig",
            .diagnostic = "replacement requires a self-contained value, found []u8",
        },
        .{
            .file = "pointer_helper.zig",
            .diagnostic = "expected type '*const fn (T) U', found '*const fn (*T) U'",
        },
    };
    for (checks) |check| {
        const rejected = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(check.file),
            .target = b.graph.host,
        }) });
        rejected.expect_errors = .{ .contains = check.diagnostic };
        test_step.dependOn(&rejected.step);
    }
}
