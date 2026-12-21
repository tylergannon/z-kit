const std = @import("std");

pub fn build(b: *std.Build) void {
    const host = b.graph.host;
    const optimize = b.standardOptimizeOption(.{});
    const sdk = b.addTranslateC(.{
        .root_source_file = b.path("../020-renderer/zvelte_sdk.h"),
        .target = host,
        .optimize = optimize,
    }).createModule();
    const ui = b.createModule(.{ .root_source_file = b.path("../020-renderer/renderer.zig"), .target = host, .optimize = optimize });
    ui.addImport("sdk", sdk);
    const reference = b.createModule(.{ .root_source_file = b.path("tests.zig"), .target = host, .optimize = optimize });
    reference.addImport("ui", ui);
    b.step("test", "Test the in-memory renderer and examples").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = reference })).step);

    const run = b.step("run", "Open the interactive keyed editor");
    const check = b.step("test-gtk", "Exercise the examples on a GTK display");
    var code: u8 = 0;
    const flags = if (host.result.os.tag == .linux)
        b.runAllowFail(&.{ "pkg-config", "--cflags-only-I", "--libs-only-L", "--libs-only-l", "gtk4" }, &code, .ignore) catch null
    else
        null;
    const gtk = flags orelse {
        const missing = b.addFail("GTK checks require Linux and GTK 4 development files (pkg-config gtk4)");
        run.dependOn(&missing.step);
        check.dependOn(&missing.step);
        return;
    };
    const native = b.createModule(.{ .root_source_file = b.path("gtk.zig"), .target = host, .optimize = optimize, .link_libc = true });
    native.addImport("sdk", sdk);
    native.addImport("ui", ui);
    native.addCSourceFile(.{ .file = b.path("../020-renderer/gtk.c"), .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" } });
    var it = std.mem.tokenizeAny(u8, gtk, " \n");
    while (it.next()) |flag| {
        if (std.mem.startsWith(u8, flag, "-I")) native.addSystemIncludePath(.{ .cwd_relative = flag[2..] });
        if (std.mem.startsWith(u8, flag, "-L")) native.addLibraryPath(.{ .cwd_relative = flag[2..] });
        if (std.mem.startsWith(u8, flag, "-l")) native.linkSystemLibrary(flag[2..], .{ .use_pkg_config = .no });
    }
    const exe = b.addExecutable(.{ .name = "editor", .root_module = native });
    b.installArtifact(exe);
    const demo = b.addRunArtifact(exe);
    demo.has_side_effects = true;
    run.dependOn(&demo.step);
    const probe = b.addRunArtifact(b.addTest(.{ .root_module = native }));
    probe.has_side_effects = true;
    probe.setEnvironmentVariable("G_DEBUG", "fatal-warnings");
    check.dependOn(&probe.step);
}
