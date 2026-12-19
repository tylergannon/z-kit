const std = @import("std");

pub fn build(b: *std.Build) void {
    const host = b.graph.host;
    const compiler = b.addExecutable(.{
        .name = "lower-list",
        .root_module = b.createModule(.{ .root_source_file = b.path("lower.zig"), .target = host }),
    });
    const step = b.step("test", "Check generated bindings and reject a mutable helper");
    const checks = b.addTest(.{ .root_module = compiler.root_module });
    step.dependOn(&b.addRunArtifact(checks).step);
    const fixtures = [_]struct { file: []const u8, diagnostic: ?[]const u8 = null, shallow: bool = false }{
        .{ .file = "bindings.zui" },
        .{
            .file = "reject.zui",
            .diagnostic = "reject.zui:1:50: domain.mutating must take one Task by value",
        },
        .{
            .file = "reject_result.zui",
            .diagnostic = "reject_result.zui:1:50: domain.discard must return a Task or an error",
        },
        .{
            .file = "reject_slice.zui",
            .shallow = true,
            .diagnostic = "replacement requires a self-contained value, found []u8",
        },
    };
    for (fixtures) |fixture| {
        const bridge = b.createModule(.{ .root_source_file = b.path("bridge.zig"), .target = host });
        bridge.addAnonymousImport("list", .{
            .root_source_file = b.path(if (fixture.shallow) "shallow_list.zig" else "../004-list-identity/model.zig"),
            .target = host,
        });
        bridge.addAnonymousImport("replacement", .{
            .root_source_file = b.path("../003-mutator-escape/proof.zig"),
            .target = host,
        });
        const generate = b.addRunArtifact(compiler);
        generate.addFileArg(b.path(fixture.file));
        const output = generate.addOutputFileArg("component.zig");
        const component = b.createModule(.{ .root_source_file = output, .target = host });
        component.addImport("bridge", bridge);
        const root = b.createModule(.{
            .root_source_file = b.path(if (fixture.diagnostic != null) "reject.zig" else "tests.zig"),
            .target = host,
        });
        root.addImport("bridge", bridge);
        root.addImport("ui", component);
        const tests = b.addTest(.{ .root_module = root });
        if (fixture.diagnostic) |diagnostic| {
            tests.expect_errors = .{ .contains = diagnostic };
            step.dependOn(&tests.step);
        } else {
            step.dependOn(&b.addRunArtifact(tests).step);
            b.step("generate", "Inspect generated component").dependOn(&b.addInstallFile(output, "component.zig").step);
        }
    }
}
