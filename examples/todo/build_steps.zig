const std = @import("std");

// The portable document tests also use the todo model.
pub fn addApp(b: *std.Build, root_mod: *std.Build.Module) *std.Build.Module {
    const todo_app = b.createModule(.{
        .root_source_file = b.path("examples/todo/app.zig"),
        .target = root_mod.resolved_target,
        .optimize = root_mod.optimize,
    });
    todo_app.addImport("z_kit", root_mod);
    return todo_app;
}

pub fn addGtk(b: *std.Build, root_mod: *std.Build.Module, todo_app: *std.Build.Module, gtk: ?*std.Build.Step) void {
    const run = b.step("run-todo", "Open the interactive GTK 4 todo window");
    const gtk_tests = b.step("test-gtk", "Inspect GTK widgets and storage on the current display");
    const keys = b.step("test-gtk-keys", "Drive both GTK editor moves with real Wayland keys in private Sway");
    const require_gtk = gtk orelse {
        const missing = b.addFail("GTK targets require Linux and GTK 4 development files (pkg-config gtk4)");
        run.dependOn(&missing.step);
        keys.dependOn(&missing.step);
        gtk_tests.dependOn(&missing.step);
        return;
    };

    const target = root_mod.resolved_target;
    const optimize = root_mod.optimize;
    const native = b.createModule(.{
        .root_source_file = b.path("examples/todo/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    native.addImport("z_kit", root_mod);
    native.addImport("todo", todo_app);
    native.addIncludePath(b.path("include"));
    native.addCSourceFile(.{ .file = b.path("hosts/gtk/host.c"), .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" } });
    native.linkSystemLibrary("gtk4", .{ .use_pkg_config = .yes });
    const todo = b.addExecutable(.{ .name = "z-kit-todo", .root_module = native });
    todo.step.dependOn(require_gtk);
    b.installArtifact(todo);
    const execute = b.addRunArtifact(todo);
    execute.has_side_effects = true;
    run.dependOn(&execute.step);

    const test_module = b.createModule(.{
        .root_source_file = b.path("tests/gtk/native.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_module.addImport("desktop", native);
    test_module.addImport("z_kit", root_mod);
    const native_tests = b.addTest(.{ .root_module = test_module });
    native_tests.step.dependOn(require_gtk);
    // Inherit the current display environment. The private Sway driver makes warnings fatal.
    const inspect = b.addRunArtifact(native_tests);
    inspect.has_side_effects = true;
    gtk_tests.dependOn(&inspect.step);

    const key_module = b.createModule(.{
        .root_source_file = b.path("tests/gtk/keyboard.zig"),
        .target = target,
        .optimize = optimize,
    });
    key_module.addImport("desktop", native);
    key_module.addImport("z_kit", root_mod);
    const key_probe = b.addExecutable(.{ .name = "z-kit-todo-keys", .root_module = key_module });
    key_probe.step.dependOn(require_gtk);
    const keyboard = b.addSystemCommand(&.{"python3"});
    keyboard.addFileArg(b.path("tests/gtk/keyboard.py"));
    keyboard.addArtifactArg(key_probe);
    if (b.option([]const u8, "keyboard-move", "Run only focused, neighbor, cross, or undo")) |mode| keyboard.addArg(mode);
    keyboard.has_side_effects = true;
    keys.dependOn(&keyboard.step);
}
