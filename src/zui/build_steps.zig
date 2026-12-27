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
        imports.attach(mod);
        return mod;
    }

    fn attach(imports: Imports, mod: *Build.Module) void {
        mod.addImport("z_kit", imports.kit);
        mod.addImport("reactive_graph", imports.graph);
        mod.addImport("reactive_stores", imports.stores);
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

const Named = struct { path: String, component: Component };

/// Keep discovery independent of authored script contents. Imports refer
/// to the same staged module no matter which component imports it.
fn linkComponents(components: []const Named) void {
    for (components) |parent| {
        const mod = parent.component.module;
        for (components) |child| {
            if (mod != child.component.module) mod.addImport(child.path, child.component.module);
        }
        // A bare sibling name takes precedence over a file at the app root.
        const dir = std.fs.path.dirname(parent.path) orelse continue;
        for (components) |child| {
            if (mod == child.component.module) continue;
            if (std.mem.eql(u8, dir, std.fs.path.dirname(child.path) orelse continue))
                mod.addImport(std.fs.path.basename(child.path), child.component.module);
        }
    }
}

pub const Compiler = struct {
    b: *Build,
    tool: *Step.Compile,
    imports: Imports,
    runtime: *Build.Module,
    watch_fixed: bool = false,

    pub fn init(b: *Build, src: Path, imports: Imports) Compiler {
        const tool = b.addExecutable(.{
            .name = "zui",
            .root_module = b.createModule(.{ .root_source_file = src.path(b, "zui/main.zig"), .target = b.graph.host }),
        });
        // Use the same Document vocabulary when the app target differs from the host.
        tool.root_module.addAnonymousImport("z_kit", .{ .root_source_file = src.path(b, "root.zig"), .target = b.graph.host });
        const runtime = b.addModule("zui_rt", .{
            .root_source_file = src.path(b, "native/zui_runtime.zig"),
            .target = imports.kit.resolved_target,
            .optimize = imports.kit.optimize,
        });
        imports.attach(runtime);
        b.step("zui", "Install the native component compiler").dependOn(&b.addInstallArtifact(tool, .{}).step);
        return .{
            .b = b,
            .tool = tool,
            .imports = imports,
            .runtime = runtime,
            .watch_fixed = b.option(bool, "zui-watch-fixed", "Watch existing app .zui files only. Restart --watch after adding, renaming or deleting components") orelse false,
        };
    }

    pub fn addImports(c: Compiler, app: *Build.Module) void {
        c.imports.attach(app);
        app.addImport("zui_rt", c.runtime);
    }

    /// One module per app-relative .zui path, shared by the executable and its tests.
    pub fn addDirectory(c: Compiler, root: Path, authored_root: String, consumers: []const *Step.Compile) void {
        const b = c.b;
        std.debug.assert(root.src_path.owner == b);
        // A fixed roster is valid only for this invocation. Rescan on restart
        // even when Zig could otherwise reuse a cached build configuration.
        if (c.watch_fixed) b.graph.poisonCache();
        var components: std.ArrayList(Named) = .empty;
        c.scan(root.src_path.sub_path, authored_root, "", &components) catch |err| {
            const failure = b.addFail(b.fmt("Scanning {s} for ZUI components failed ({s})", .{ authored_root, @errorName(err) }));
            for (consumers) |consumer| consumer.step.dependOn(&failure.step);
            return;
        };
        linkComponents(components.items);
        for (consumers) |consumer| {
            for (components.items) |entry| {
                consumer.root_module.addImport(entry.path, entry.component.module);
                entry.component.depend(&consumer.step);
            }
        }
    }

    fn scan(c: Compiler, dir: String, authored_root: String, prefix: String, components: *std.ArrayList(Named)) !void {
        const b = c.b;
        // Directory changes restart the configurer and the incremental compiler.
        // In either mode generate() watches each source via addFileArg.
        if (!c.watch_fixed) b.dependOnDirectoryContents(b.path(dir));
        for (try sortedEntries(b, dir, .file)) |name| {
            if (!std.mem.endsWith(u8, name, ".zui")) continue;
            const path = b.fmt("{s}{s}", .{ prefix, name });
            const generated = c.componentAt(b.fmt("{s}/{s}", .{ authored_root, path }), b.path(b.pathJoin(&.{ dir, name })));
            try components.append(b.allocator, .{ .path = path, .component = generated });
        }
        for (try sortedEntries(b, dir, .directory)) |name| {
            try c.scan(b.pathJoin(&.{ dir, name }), authored_root, b.fmt("{s}{s}/", .{ prefix, name }), components);
        }
    }

    fn module(c: Compiler, path: Path) *Build.Module {
        const mod = c.imports.module(c.b, path);
        mod.addImport("zui_rt", c.runtime);
        return mod;
    }

    fn generate(c: Compiler, path: String, input: Path) *Step.Run {
        const run = c.b.addRunArtifact(c.tool);
        run.setName(c.b.fmt("zui {s}", .{path}));
        run.addArg(path);
        run.addFileArg(input);
        return run;
    }

    /// Use the full authored path, independent of input digest or component basename.
    pub fn component(c: Compiler, path: String) Component {
        return c.componentAt(path, c.b.path(path));
    }

    pub fn componentAt(c: Compiler, path: String, input: Path) Component {
        const b = c.b;
        const run = c.generate(path, input);
        const stem = path[0 .. path.len - ".zui".len];
        const zig = b.fmt("zui/{s}.zig", .{stem});
        const map = b.fmt("zui/{s}.map", .{stem});
        const staged: Path = .{ .relative = .{ .base = .install_prefix, .sub_path = zig } };
        return .{
            .module = c.module(staged),
            .zig = staged,
            .map = .{ .relative = .{ .base = .install_prefix, .sub_path = map } },
            .stages = .{
                &b.addInstallFile(run.addOutputFileArg("component.zig"), zig).step,
                &b.addInstallFile(run.addOutputFileArg("component.map"), map).step,
            },
        };
    }
};

// Fixtures always participate in discovery, including filtered test runs.
fn fixtureEntries(b: *Build, path: String, kind: std.Io.File.Kind) ![]const String {
    b.dependOnDirectoryContents(b.path(path));
    return sortedEntries(b, path, kind);
}

fn sortedEntries(b: *Build, path: String, kind: std.Io.File.Kind) ![]const String {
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
    // Zig discovers inline tests only when the runtime is itself a test root.
    gate.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "zui-runtime-unit", .root_module = compiler.runtime })).step);
    const runtime_tests = compiler.module(b.path("tests/zui/runtime.zig"));
    gate.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "zui-runtime", .root_module = runtime_tests })).step);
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
    for (try fixtureEntries(b, "tests/zui", .directory)) |lane| {
        if (!contains(&.{ "syntax", "props", "bindings", "blocks" }, lane)) return error.UnknownFixtureLane;
        const folder = b.fmt("tests/zui/{s}", .{lane});
        for (try fixtureEntries(b, folder, .directory)) |name| {
            const id = b.fmt("{s}/{s}", .{ lane, name });
            const path = b.fmt("tests/zui/{s}", .{id});
            const files = try fixtureEntries(b, path, .file);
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
        const run = compiler.generate(input, b.path(input));
        _ = run.addOutputFileArg("invalid.zig");
        _ = run.addOutputFileArg("invalid.map");
        run.expectExitCode(1);
        run.expectStdErrEqual(bytes);
        gate.dependOn(&run.step);
        return;
    }

    var components: std.ArrayList(Named) = .empty;
    try compiler.scan(dir, dir, "", &components);
    linkComponents(components.items);
    const generated = for (components.items) |entry| {
        if (std.mem.eql(u8, entry.path, "input.zui")) break entry.component;
    } else return error.MissingInput;
    const check = b.addRunArtifact(checker);
    check.setName(b.fmt("compare {s}", .{dir}));
    for (components.items) |entry| entry.component.depend(&check.step);
    gate.dependOn(&check.step);
    if (type_error) {
        check.addFileArg(b.path(b.fmt("{s}/zig-error.txt", .{dir})));
        check.addFileArg(generated.zig);
        check.addFileArg(generated.map);
        check.addArgs(&.{ b.graph.zig_exe, "build-obj", "-fno-emit-bin", "--color", "off", "--dep", "component" });
        check.addPrefixedFileArg("-Mroot=", b.path("tests/zui/reachable.zig"));
        // Mirror the build's exact module aliases in the diagnostic subprocess.
        for (components.items, 0..) |entry, i| {
            const mod = entry.component.module;
            var imports = mod.import_table.iterator();
            while (imports.next()) |dep| {
                const name = dep.key_ptr.*;
                const arg = for (components.items, 0..) |other, j| {
                    if (other.component.module == dep.value_ptr.*)
                        break b.fmt("{s}={s}", .{ name, moduleName(b, other, j) });
                } else name;
                check.addArgs(&.{ "--dep", arg });
            }
            check.addPrefixedFileArg(b.fmt("-M{s}=", .{moduleName(b, entry, i)}), entry.component.zig);
        }
        check.addArgs(&.{ "--dep", "z_kit", "--dep", "reactive_graph", "--dep", "reactive_stores" });
        check.addPrefixedFileArg("-Mzui_rt=", b.path("src/native/zui_runtime.zig"));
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
    const mod = compiler.module(b.path(runner));
    mod.addImport("component", generated.module);
    for (components.items) |entry| {
        if (entry.component.module != generated.module) mod.addImport(entry.path, entry.component.module);
    }
    const tests = b.addTest(.{ .root_module = mod });
    for (components.items) |entry| entry.component.depend(&tests.step);
    const run = b.addRunArtifact(tests);
    run.setName(b.fmt("run {s}", .{dir}));
    gate.dependOn(&run.step);
}

fn moduleName(b: *Build, entry: Named, index: usize) String {
    return if (std.mem.eql(u8, entry.path, "input.zui")) "component" else b.fmt("child_{d}", .{index});
}
