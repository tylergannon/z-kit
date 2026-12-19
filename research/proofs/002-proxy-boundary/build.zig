const std = @import("std");

pub fn build(b: *std.Build) void {
    const check = b.step("test", "Run the proxy experiment and verify compiler rejections");
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests.zig"),
        .target = b.graph.host,
    }) });
    check.dependOn(&b.addRunArtifact(tests).step);

    const invalid = [_]struct { file: []const u8, diagnostic: []const u8 }{
        .{
            .file = "reject_pointer.zig",
            .diagnostic = "error: expected type '*domain.Task', found '*proxy.Proxy(domain.Task)'",
        },
        .{
            .file = "reject_field.zig",
            .diagnostic = "error: no field named 'done' in struct 'proxy.Proxy(domain.Task)'",
        },
    };
    for (invalid) |fixture| {
        const negative = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(fixture.file),
            .target = b.graph.host,
        }) });
        negative.expect_errors = .{ .contains = fixture.diagnostic };
        check.dependOn(&negative.step);
    }
}
