const std = @import("std");

pub fn build(b: *std.Build) void {
    const host = b.graph.host;
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("state.zig"),
        .target = host,
    }) });
    b.step("test", "Check the fixture without GTK").dependOn(&b.addRunArtifact(tests).step);
    if (host.result.os.tag != .linux) return;

    // As in the GTK window proof, use only the include and library flags.
    var code: u8 = 0;
    const flags = b.runAllowFail(&.{ "pkg-config", "--cflags-only-I", "--libs-only-L", "--libs-only-l", "gtk4" }, &code, .ignore) catch {
        b.getInstallStep().dependOn(&b.addFail("GTK4 development headers and pkg-config required").step);
        return;
    };
    const headers = b.addTranslateC(.{ .root_source_file = b.path("gtk.h"), .target = host, .optimize = .safe });
    const main = b.createModule(.{ .root_source_file = b.path("main.zig"), .target = host, .link_libc = true });
    var it = std.mem.tokenizeAny(u8, flags, " \n");
    while (it.next()) |s| {
        if (std.mem.startsWith(u8, s, "-I")) headers.addSystemIncludePath(.{ .cwd_relative = s[2..] });
        if (std.mem.startsWith(u8, s, "-L")) main.addLibraryPath(.{ .cwd_relative = s[2..] });
        if (std.mem.startsWith(u8, s, "-l")) main.linkSystemLibrary(s[2..], .{ .use_pkg_config = .no });
    }
    main.addImport("gtk", headers.createModule());
    const app = b.addExecutable(.{ .name = "restart", .root_module = main });
    b.installArtifact(app);

    // The incremental compiler rewrites its output in place. InstallArtifact
    // reported a cache hit on edits here. Always publish a separate inode so
    // the live process can keep running the previous executable.
    const publish = b.addSystemCommand(&.{ "sh", "-c", "cp \"$1\" candidate.tmp && mv candidate.tmp candidate", "publish" });
    publish.addArtifactArg(app);
    publish.has_side_effects = true;
    b.step("publish", "Stage the edited executable in the trial directory").dependOn(&publish.step);
}
