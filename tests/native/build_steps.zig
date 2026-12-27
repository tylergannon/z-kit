const std = @import("std");

pub fn addTests(b: *std.Build, gate: *std.Build.Step, root_mod: *std.Build.Module, todo_app: *std.Build.Module) void {
    const target = root_mod.resolved_target;
    const optimize = root_mod.optimize;
    const document_tests = b.createModule(.{
        .root_source_file = b.path("tests/native/document.zig"),
        .target = target,
        .optimize = optimize,
    });
    document_tests.addImport("z_kit", root_mod);
    document_tests.addImport("todo", todo_app);
    gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = document_tests })).step);

    const wrong_type = b.createModule(.{
        .root_source_file = b.path("tests/compile_errors/attribute_type.zig"),
        .target = target,
        .optimize = optimize,
    });
    wrong_type.addImport("z_kit", root_mod);
    const negative = b.addObject(.{ .name = "wrong-attribute-type", .root_module = wrong_type });
    negative.expect_errors = .{ .contains = "expected type 'bool', found 'i32'" };
    gate.dependOn(&negative.step);

    const abi = b.createModule(.{ .target = target, .optimize = optimize });
    abi.addIncludePath(b.path("include"));
    abi.addCSourceFile(.{ .file = b.path("tests/native/abi.c"), .flags = &.{ "-std=c11", "-ffreestanding", "-Wall", "-Wextra", "-Werror" } });
    gate.dependOn(&b.addObject(.{ .name = "zvelte-abi", .root_module = abi }).step);
}
