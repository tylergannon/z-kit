//! The integrator owns host generation, stable module staging and case discovery.
const std = @import("std");
const Build = std.Build;
const Step = Build.Step;
const Path = Build.LazyPath;
const String = []const u8;

pub const Imports = struct {
    kit: *Build.Module,
    graph: *Build.Module,
    stores: *Build.Module,

    fn module(imports: Imports, b: *Build, path: Path) *Build.Module {
        const mod = b.createModule(.{
            .root_source_file = path,
            .target = imports.kit.resolved_target,
            .optimize = imports.kit.optimize,
        });
        mod.addImport("z_kit", imports.kit);
        mod.addImport("reactive_graph", imports.graph);
        mod.addImport("reactive_stores", imports.stores);
        return mod;
    }
};

pub const Component = struct {
    module: *Build.Module,
    zig: Path,
    map: Path,
    stages: [2]*Step,

    /// Every consumer, including a filtered test, must wait for both installed files.
    pub fn depend(component: Component, step: *Step) void {
        for (component.stages) |stage| step.dependOn(stage);
    }
};

pub const Compiler = struct {
    b: *Build,
    tool: *Step.Compile,
    imports: Imports,

    pub fn init(b: *Build, imports: Imports) Compiler {
        const tool = b.addExecutable(.{
            .name = "zui",
            .root_module = b.createModule(.{ .root_source_file = b.path("src/zui/main.zig"), .target = b.graph.host }),
        });
        b.step("zui", "Install the native component compiler").dependOn(&b.addInstallArtifact(tool, .{}).step);
        return .{ .b = b, .tool = tool, .imports = imports };
    }

    fn generate(c: Compiler, path: String) *Step.Run {
        const run = c.b.addRunArtifact(c.tool);
        run.setName(c.b.fmt("zui {s}", .{path}));
        run.addArg(path);
        run.addFileArg(c.b.path(path));
        return run;
    }

    /// Use the full authored path, independent of input digest or component basename.
    pub fn component(c: Compiler, path: String) Component {
        const b = c.b;
        const run = c.generate(path);
        const stem = path[0 .. path.len - ".zui".len];
        const zig = b.fmt("zui/{s}.zig", .{stem});
        const map = b.fmt("zui/{s}.map", .{stem});
        const staged: Path = .{ .relative = .{ .base = .install_prefix, .sub_path = zig } };
        return .{
            .module = c.imports.module(b, staged),
            .zig = staged,
            .map = .{ .relative = .{ .base = .install_prefix, .sub_path = map } },
            .stages = .{
                &b.addInstallFile(run.addOutputFileArg("component.zig"), zig).step,
                &b.addInstallFile(run.addOutputFileArg("component.map"), map).step,
            },
        };
    }
};

fn entries(b: *Build, path: String, kind: std.Io.File.Kind) ![]const String {
    b.dependOnDirectoryContents(b.path(path));
    const io = b.graph.io;
    var dir = try b.root.openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    var names: std.ArrayList(String) = .empty;
    while (try it.next(io)) |entry| {
        if (entry.kind != kind) continue;
        try names.append(b.allocator, b.dupe(entry.name));
    }
    std.mem.sort(String, names.items, {}, struct {
        fn less(_: void, x: String, y: String) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    return names.items;
}

fn contains(names: []const String, name: String) bool {
    for (names) |item| if (std.mem.eql(u8, item, name)) return true;
    return false;
}

pub fn addTests(b: *Build, gate: *Step, compiler: Compiler) void {
    discover(b, gate, compiler) catch |err| {
        gate.dependOn(&b.addFail(b.fmt("ZUI discovery failed ({s})", .{@errorName(err)})).step);
    };
}

fn discover(b: *Build, gate: *Step, compiler: Compiler) !void {
    const filter = b.option(String, "zui-filter", "Substring of <lane>/<case>") orelse "";
    const map = b.createModule(.{ .root_source_file = b.path("src/zui/map.zig"), .target = b.graph.host });
    const checker = b.addExecutable(.{
        .name = "check-zui",
        .root_module = b.createModule(.{ .root_source_file = b.path("tests/zui/check.zig"), .target = b.graph.host }),
    });
    checker.root_module.addImport("zui_map", map);
    gate.dependOn(&compiler.tool.step);
    gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = map })).step);
    var matched: usize = 0;
    for (try entries(b, "tests/zui", .directory)) |lane| {
        if (!contains(&.{ "syntax", "props", "bindings", "blocks" }, lane)) return error.UnknownFixtureLane;
        const folder = b.fmt("tests/zui/{s}", .{lane});
        for (try entries(b, folder, .directory)) |name| {
            const id = b.fmt("{s}/{s}", .{ lane, name });
            const path = b.fmt("tests/zui/{s}", .{id});
            const files = try entries(b, path, .file);
            if (std.mem.indexOf(u8, id, filter) == null) continue;
            matched += 1;
            addCase(b, gate, compiler, checker, path, files) catch |err| {
                gate.dependOn(&b.addFail(b.fmt("Invalid fixture {s} ({s})", .{ path, @errorName(err) })).step);
            };
        }
    }
    if (matched == 0) gate.dependOn(&b.addFail(b.fmt("No ZUI cases match '{s}'", .{filter})).step);
}

fn addCase(b: *Build, gate: *Step, compiler: Compiler, checker: *Step.Compile, dir: String, files: []const String) !void {
    if (!contains(files, "input.zui")) return error.MissingInput;
    const ok = contains(files, "expected.zig");
    const invalid = contains(files, "error.txt");
    const type_error = contains(files, "zig-error.txt");
    if (@as(usize, @intFromBool(ok)) + @intFromBool(invalid) + @intFromBool(type_error) != 1) return error.ExpectedOneOutcome;
    if (!ok and (contains(files, "run.zig") or contains(files, "expected.map"))) return error.UnusedFile;
    const input = b.fmt("{s}/input.zui", .{dir});
    if (invalid) {
        const expected = b.fmt("{s}/error.txt", .{dir});
        b.dependOnFileContents(b.path(expected));
        const root = try b.root.openDir(b.graph.io, dir, .{});
        defer root.close(b.graph.io);
        const bytes = try root.readFileAlloc(b.graph.io, "error.txt", b.allocator, .unlimited);
        const run = compiler.generate(input);
        _ = run.addOutputFileArg("invalid.zig");
        _ = run.addOutputFileArg("invalid.map");
        run.expectExitCode(1);
        run.expectStdErrEqual(bytes);
        gate.dependOn(&run.step);
        return;
    }

    const generated = compiler.component(input);
    const check = b.addRunArtifact(checker);
    check.setName(b.fmt("compare {s}", .{dir}));
    generated.depend(&check.step);
    gate.dependOn(&check.step);
    if (type_error) {
        check.addFileArg(b.path(b.fmt("{s}/zig-error.txt", .{dir})));
        check.addFileArg(generated.zig);
        check.addFileArg(generated.map);
        check.addArgs(&.{ b.graph.zig_exe, "build-obj", "-fno-emit-bin", "--color", "off", "--dep", "component" });
        check.addPrefixedFileArg("-Mroot=", b.path("tests/zui/reachable.zig"));
        check.addArgs(&.{ "--dep", "z_kit", "--dep", "reactive_graph", "--dep", "reactive_stores" });
        check.addPrefixedFileArg("-Mcomponent=", generated.zig);
        check.addPrefixedFileArg("-Mz_kit=", b.path("src/root.zig"));
        check.addPrefixedFileArg("-Mreactive_graph=", b.path("packages/reactive_graph/src/root.zig"));
        check.addArgs(&.{ "--dep", "reactive_graph" });
        check.addPrefixedFileArg("-Mreactive_stores=", b.path("packages/reactive_stores/src/root.zig"));
        // The nested Zig compiler also reads transitive imports.
        check.has_side_effects = true;
        return;
    }
    check.addFileArg(b.path(b.fmt("{s}/expected.zig", .{dir})));
    check.addFileArg(generated.zig);
    if (contains(files, "expected.map")) {
        const compare_map = b.addRunArtifact(checker);
        generated.depend(&compare_map.step);
        compare_map.addFileArg(b.path(b.fmt("{s}/expected.map", .{dir})));
        compare_map.addFileArg(generated.map);
        gate.dependOn(&compare_map.step);
    }
    const runner = if (contains(files, "run.zig")) b.fmt("{s}/run.zig", .{dir}) else "tests/zui/mount.zig";
    const mod = compiler.imports.module(b, b.path(runner));
    mod.addImport("component", generated.module);
    const tests = b.addTest(.{ .root_module = mod });
    generated.depend(&tests.step);
    const run = b.addRunArtifact(tests);
    run.setName(b.fmt("run {s}", .{dir}));
    gate.dependOn(&run.step);
}
