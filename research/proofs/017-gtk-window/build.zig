//! A research spike with its own build. The product build does not see it.
const std = @import("std");
const B = std.Build;

/// GTK's compiler and linker settings, asked from pkg-config and read here.
/// Zig's own pkg-config support refuses GTK's output (see the README).
const Gtk = struct {
    flags: []const u8,

    fn find(b: *B) ?Gtk {
        var code: u8 = 0;
        const out = b.runAllowFail(&.{ "pkg-config", "--cflags-only-I", "--libs-only-L", "--libs-only-l", "gtk4" }, &code, .ignore) catch return null;
        return .{ .flags = out };
    }

    fn headers(gtk: Gtk, b: *B) *B.Module {
        const translated = b.addTranslateC(.{ .root_source_file = b.path("gtk.h"), .target = b.graph.host, .optimize = .safe });
        var it = std.mem.tokenizeAny(u8, gtk.flags, " \n");
        while (it.next()) |flag| {
            if (std.mem.startsWith(u8, flag, "-I")) translated.addSystemIncludePath(.{ .cwd_relative = flag[2..] });
        }
        return translated.createModule();
    }

    fn link(gtk: Gtk, m: *B.Module) void {
        var it = std.mem.tokenizeAny(u8, gtk.flags, " \n");
        while (it.next()) |flag| {
            if (std.mem.startsWith(u8, flag, "-L")) m.addLibraryPath(.{ .cwd_relative = flag[2..] });
            if (std.mem.startsWith(u8, flag, "-l")) m.linkSystemLibrary(flag[2..], .{ .use_pkg_config = .no });
        }
    }
};

pub fn build(b: *B) void {
    const host = b.graph.host;
    const test_step = b.step("test", "Text helpers, and GTK's list models with no display");
    const run_step = b.step("run", "Open the window");
    const probe_step = b.step("probe", "Open the window, drive it from code, print what GTK did (needs a display)");

    const logic = b.createModule(.{ .root_source_file = b.path("logic.zig"), .target = host });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = logic })).step);

    const gtk = Gtk.find(b) orelse {
        const missing = b.addFail("GTK 4 development files were not found through pkg-config");
        for ([_]*B.Step{ run_step, probe_step }) |step| step.dependOn(&missing.step);
        return;
    };
    const headers = gtk.headers(b);

    const models = b.createModule(.{ .root_source_file = b.path("models_test.zig"), .target = host, .link_libc = true });
    models.addImport("gtk", headers);
    gtk.link(models);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = models })).step);

    const window = b.createModule(.{ .root_source_file = b.path("main.zig"), .target = host, .optimize = .safe, .link_libc = true });
    window.addImport("gtk", headers);
    gtk.link(window);
    const exe = b.addExecutable(.{ .name = "gtk-window", .root_module = window });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.has_side_effects = true;
    run.addPassthruArgs();
    run_step.dependOn(&run.step);

    const probe = b.addRunArtifact(exe);
    probe.has_side_effects = true;
    probe.addArg("--probe");
    probe.addPassthruArgs();
    probe_step.dependOn(&probe.step);
}
