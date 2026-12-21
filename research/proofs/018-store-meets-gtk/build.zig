//! A research spike with its own build. The product build does not see it.
const std = @import("std");
const B = std.Build;

/// GTK's compiler and linker settings, asked from pkg-config and read here.
/// Zig's own pkg-config support refuses GTK's output (see 017's README).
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

/// The state and its commands, twice: in the store, and plain.
const State = struct { store: *B.Module, in_store: *B.Module, plain: *B.Module, logic: *B.Module };
fn state(b: *B, optimize: ?std.builtin.OptimizeMode) State {
    const host = b.graph.host;
    // The text helpers are 017's, used where they are.
    const logic = b.createModule(.{ .root_source_file = b.path("../017-gtk-window/logic.zig"), .target = host, .optimize = optimize });
    const store = b.createModule(.{ .root_source_file = b.path("store.zig"), .target = host, .optimize = optimize });
    const in_store = b.createModule(.{ .root_source_file = b.path("state_store.zig"), .target = host, .optimize = optimize });
    in_store.addImport("store", store);
    in_store.addImport("logic", logic);
    const plain = b.createModule(.{ .root_source_file = b.path("state_plain.zig"), .target = host, .optimize = optimize });
    plain.addImport("logic", logic);
    return .{ .store = store, .in_store = in_store, .plain = plain, .logic = logic };
}

fn window(b: *B, gtk: Gtk, headers: *B.Module, name: []const u8, optimize: std.builtin.OptimizeMode) *B.Step.Compile {
    const parts = state(b, optimize);
    const m = b.createModule(.{ .root_source_file = b.path("main.zig"), .target = b.graph.host, .optimize = optimize, .link_libc = true });
    m.addImport("gtk", headers);
    m.addImport("store", parts.store);
    m.addImport("state_store", parts.in_store);
    m.addImport("state_plain", parts.plain);
    m.addImport("logic", parts.logic);
    gtk.link(m);
    return b.addExecutable(.{ .name = name, .root_module = m });
}

pub fn build(b: *B) void {
    const test_step = b.step("test", "The state and its commands, in the store and plain, with no display");
    const run_step = b.step("run", "Open the window (add -- --plain for the control)");

    const parts = state(b, null);
    const tests = b.createModule(.{ .root_source_file = b.path("tests.zig"), .target = b.graph.host });
    tests.addImport("state_store", parts.in_store);
    tests.addImport("state_plain", parts.plain);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = tests })).step);

    const gtk = Gtk.find(b) orelse {
        run_step.dependOn(&b.addFail("GTK 4 development files were not found through pkg-config").step);
        return;
    };
    const headers = gtk.headers(b);
    // Checked: assertions and bounds checks stay in. Fast: as it would ship.
    const checked = window(b, gtk, headers, "window-checked", .safe);
    const fast = window(b, gtk, headers, "window-fast", .fast);
    b.installArtifact(checked);
    b.installArtifact(fast);

    const run = b.addRunArtifact(checked);
    run.has_side_effects = true;
    run.addPassthruArgs();
    run_step.dependOn(&run.step);
}
