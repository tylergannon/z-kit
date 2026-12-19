const std = @import("std");
const Build = std.Build;

fn source(b: *Build, file: []const u8) *Build.Module {
    return b.createModule(.{ .root_source_file = b.path(file), .target = b.graph.host });
}

fn generate(b: *Build, compiler: []const u8, input: []const u8, name: []const u8) *Build.Module {
    const exe = b.addExecutable(.{ .name = name, .root_module = source(b, compiler) });
    const run = b.addRunArtifact(exe);
    run.addFileArg(b.path(input));
    const file = b.fmt("{s}.zig", .{name});
    const output = run.addOutputFileArg(file);
    b.getInstallStep().dependOn(&b.addInstallFile(output, file).step);
    return b.createModule(.{ .root_source_file = output, .target = b.graph.host });
}

pub fn build(b: *Build) void {
    const list = source(b, "../004-list-identity/model.zig");
    const policy = source(b, "policy.zig");
    policy.addImport("list", list);
    const plain = source(b, "queries.zig");
    const lowered = generate(b, "compile.zig", "queries.zig", "scan");
    for ([_]*Build.Module{ plain, lowered }) |m| {
        m.addImport("list", list);
        m.addImport("policy", policy);
    }
    const suite = source(b, "tests.zig");
    suite.addImport("list", list);
    suite.addImport("plain", plain);
    suite.addImport("lowered", lowered);
    const badge = generate(b, "../001-reactive-zig/instrument.zig", "case.zui", "badge");
    const signals = source(b, "../001-reactive-zig/signals.zig");
    badge.addImport("signals", signals);
    suite.addImport("badge", badge);
    const aliased = generate(b, "../001-reactive-zig/instrument.zig", "alias.zui", "alias");
    aliased.addImport("signals", signals);
    suite.addImport("alias", aliased);
    // Same exact author code, with the state marker erased, as a Zig oracle.
    const ordinary = std.mem.replaceOwned(u8, b.allocator, @embedFile("case.zui"), "@state(Model)", "Model") catch @panic("out of memory");
    const reference = b.addWriteFiles().add("form.zig", ordinary);
    suite.addAnonymousImport("form", .{ .root_source_file = reference, .target = b.graph.host });
    // Use the real Relay component, checked helpers and owner. No graphics host.
    const values = generate(b, "../007-checked-helper/check.zig", "../008-relay/actions.zig", "values");
    values.addImport("list", list);
    const base = source(b, "../006-compiled-list/bridge.zig");
    base.addImport("list", list);
    base.addImport("replacement", source(b, "../003-mutator-escape/proof.zig"));
    const bridge = source(b, "../008-relay/bridge.zig");
    bridge.addImport("base", base);
    bridge.addImport("values", values);
    const ui = generate(b, "../006-compiled-list/lower.zig", "../008-relay/relay.zui", "relay");
    ui.addImport("bridge", bridge);
    suite.addImport("ui", ui);
    const edits = generate(b, "../007-checked-helper/check.zig", "edits.zig", "edits");
    edits.addImport("list", list);
    suite.addImport("edits", edits);
    const app = source(b, "../008-relay/app.zig");
    app.addImport("ui", ui);
    app.addImport("list", list);
    app.addImport("frame", source(b, "../008-relay/frame.zig"));
    suite.addImport("app", app);
    const check = b.step("test", "Reproduce counterexamples and controls");
    const shapes = b.addSystemCommand(&.{"python3"});
    shapes.addFileArg(b.path("evolve.py"));
    shapes.has_side_effects = true;
    check.dependOn(&shapes.step);
    check.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = suite })).step);
}
