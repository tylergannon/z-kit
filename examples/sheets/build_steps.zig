//! Owns the build boundary that keeps portable Sheets tests independent of GTK.
const std = @import("std");
const Build = std.Build;

const Options = struct {
    target: Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    graph: *Build.Module,
    c: ?*Build.Module,
    bridge: ?*Build.Module,
    lane: []const u8,
    core: *Build.Step,
    run: *Build.Step,
    tests: *Build.Step,
};

const Lane = enum { all, model, formula, syntax, eval, recalc, io, ui };

pub fn addSteps(b: *Build, options: Options) void {
    addTests(b, options, options.core, false);
    if (options.c == null) {
        const missing = b.addFail("GTK targets require Linux and GTK 4 development files (pkg-config gtk4)");
        options.run.dependOn(&missing.step);
        options.tests.dependOn(&missing.step);
        return;
    }

    const sheets_exe = b.addExecutable(.{ .name = "z-kit-sheets", .root_module = module(b, options, true) });
    b.installArtifact(sheets_exe);
    const run = b.addRunArtifact(sheets_exe);
    run.has_side_effects = true;
    options.run.dependOn(&run.step);

    options.tests.dependOn(&sheets_exe.step);
    addTests(b, options, options.tests, true);
}

fn module(b: *Build, options: Options, gtk: bool) *Build.Module {
    const mod = b.createModule(.{
        .root_source_file = b.path(if (gtk) "examples/sheets/src/main.zig" else "examples/sheets/src/core_tests.zig"),
        .target = options.target,
        .optimize = options.optimize,
    });
    mod.addImport("reactive_graph", options.graph);
    if (gtk) {
        mod.addImport("c", options.c.?);
        mod.addImport("gtk_support", options.bridge.?);
        mod.linkSystemLibrary("gtk4", .{ .use_pkg_config = .yes });
    }
    return mod;
}

fn addTests(b: *Build, options: Options, step: *Build.Step, gtk: bool) void {
    const lane = std.meta.stringToEnum(Lane, options.lane) orelse {
        step.dependOn(&b.addFail(b.fmt("Unknown Sheets lane: {s}", .{options.lane})).step);
        return;
    };
    const filters: []const []const u8 = switch (lane) {
        .all => &.{},
        .syntax => &.{ "formula.lexer.", "formula.parser.", "formula.syntax_tests." },
        .eval => &.{ "formula.eval.", "formula.reduce.", "formula.eval_tests." },
        else => &.{b.fmt("{s}.", .{@tagName(lane)})},
    };
    const config = b.addOptions();
    config.addOption(bool, "gtk", gtk);
    config.addOption([]const []const u8, "filters", filters);
    const mod = module(b, options, gtk);
    mod.addOptions("test_options", config);
    const unit = b.addTest(.{ .root_module = mod, .filters = filters });
    const run = b.addRunArtifact(unit);
    run.setCwd(b.path("examples/sheets"));
    // Discovery checks files even when they are missing from the import graph.
    run.has_side_effects = true;
    step.dependOn(&run.step);
}
