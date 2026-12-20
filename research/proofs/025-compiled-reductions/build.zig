const std = @import("std");
const B = std.Build;
const Strategy = enum { handles, addresses };

fn module(b: *B, path: []const u8, mode: std.builtin.OptimizeMode) *B.Module {
    return b.createModule(.{ .target = b.graph.host, .optimize = mode, .root_source_file = b.path(path) });
}

fn benchmark(b: *B, mode: std.builtin.OptimizeMode, name: []const u8, plain: *B.Module, app: *B.Module) void {
    const bench = module(b, "bench.zig", mode);
    bench.addImport("plain", plain);
    bench.addImport("app", app);
    b.installArtifact(b.addExecutable(.{ .name = b.fmt("bench-{s}", .{name}), .root_module = bench }));
}

fn addSuite(b: *B, gate: *B.Step, mode: std.builtin.OptimizeMode, path: []const u8, plain: *B.Module, app: *B.Module) void {
    const suite = module(b, path, mode);
    suite.addImport("plain", plain);
    suite.addImport("app", app);
    gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = suite })).step);
}

pub fn build(b: *B) void {
    const mode = b.standardOptimizeOption(.{});
    const choice = b.option(Strategy, "reactivity", "Select one compiler");
    const selection = b.option([]const u8, "case", "Select one workload");
    const tasks = module(b, "cases/tasks.zui.zig", mode);
    const hand = module(b, "hand.zig", mode);
    hand.addImport("plain", tasks);
    benchmark(b, mode, "hand", tasks, hand);
    const gate = b.step("test", "Compare generated code against the unmodified application");
    const public_cases = [_][]const u8{ "tasks", "invoice", "order" };
    const blind_cases = [_][]const u8{ "cart", "stock", "issues", "cross", "running" };
    const all_cases = public_cases ++ blind_cases;
    if (selection) |key| {
        for (all_cases) |case| {
            if (std.mem.eql(u8, case, key)) break;
        } else @panic("unknown case");
    }
    for ([_]Strategy{ .handles, .addresses }) |strategy| {
        if (choice != null and choice.? != strategy) continue;
        const name = @tagName(strategy);
        const driver = module(b, b.fmt("{s}/driver.zig", .{name}), .Debug);
        const tool = b.addExecutable(.{ .name = b.fmt("lower-{s}", .{name}), .root_module = driver });
        b.installArtifact(tool);
        gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = driver })).step);
        for (all_cases, 0..) |case, i| {
            if (selection) |s| if (!std.mem.eql(u8, s, case)) continue;
            const blind = i >= public_cases.len;
            const path = b.fmt("{s}/{s}.zui.zig", .{ if (blind) "holdout" else "cases", case });
            const plain = module(b, path, mode);
            const runtime = module(b, b.fmt("{s}/runtime.zig", .{name}), mode);
            runtime.addImport("plain", plain);
            const generate = b.addRunArtifact(tool);
            generate.addFileArg(b.path(path));
            const file = b.fmt("{s}-{s}.zig", .{ case, name });
            const out = generate.addOutputFileArg(file);
            b.getInstallStep().dependOn(&b.addInstallFile(out, file).step);
            const app = b.createModule(.{ .target = b.graph.host, .optimize = mode, .root_source_file = out });
            app.addImport("runtime", runtime);
            app.addImport("plain", plain);
            if (std.mem.eql(u8, case, "tasks")) {
                benchmark(b, mode, name, plain, app);
                addSuite(b, gate, mode, "lifetime_test.zig", plain, app);
            }
            addSuite(b, gate, mode, b.fmt("{s}{s}_test.zig", .{ if (blind) "holdout/" else "", case }), plain, app);
        }
    }
}
