const std = @import("std");
const B = std.Build;

fn mod(b: *B, path: []const u8, fast: bool) *B.Module {
    return b.createModule(.{ .target = b.graph.host, .root_source_file = b.path(path), .optimize = if (fast) .fast else null });
}

fn give(m: *B.Module, names: []const []const u8, deps: []const *B.Module) void {
    for (names, deps) |name, dep| m.addImport(name, dep);
}

/// The keyed list with text: this trial's domain, handlers and views.
const List = struct { d: *B.Module, views: *B.Module, handlers: *B.Module, screen: *B.Module };
fn list(b: *B, store: *B.Module, fast: bool) List {
    const d = mod(b, "domain.zig", fast);
    const views = mod(b, "views.zig", fast);
    const handlers = mod(b, "list.h.zig", fast);
    const screen = mod(b, "screen.zig", fast);
    for ([_]*B.Module{ views, handlers }) |m| give(m, &.{ "domain", "store" }, &.{ d, store });
    give(screen, &.{ "store", "views" }, &.{ store, views });
    return .{ .d = d, .views = views, .handlers = handlers, .screen = screen };
}

/// 013's rows, with its handlers as written and as rewritten for handles.
const Mixed = struct { d: *B.Module, marker: *B.Module, raw: *B.Module, board: *B.Module, handled: *B.Module };
fn mixed(b: *B, store: *B.Module, fast: bool) Mixed {
    const d = mod(b, "../013-mixed-calls/domain.zig", fast);
    const marker = mod(b, "../013-mixed-calls/ui.zig", fast);
    const raw = mod(b, "../013-mixed-calls/mixed.ui.zig", fast);
    give(raw, &.{ "domain", "ui" }, &.{ d, marker });
    const board = mod(b, "board.zig", fast);
    give(board, &.{ "domain", "store" }, &.{ d, store });
    const handled = mod(b, "mixed.h.zig", fast);
    give(handled, &.{ "domain", "store", "board" }, &.{ d, store, board });
    return .{ .d = d, .marker = marker, .raw = raw, .board = board, .handled = handled };
}

pub fn build(b: *B) void {
    const store = mod(b, "store.zig", false);
    const all = b.step("test", "Handles against the compare-after builds and plain Zig");

    // 013's trace: plain Zig, 014's compare-after, 013's own rewrite, handles.
    {
        const tool = b.createModule(.{ .target = b.graph.host, .root_source_file = b.path("../013-mixed-calls/lower.zig") });
        const run = b.addRunArtifact(b.addExecutable(.{ .name = "specialize", .root_module = tool }));
        run.addArg("generic");
        run.addFileArg(b.path("../013-mixed-calls/mixed.ui.zig"));
        const g = mixed(b, store, false);
        const lowered = b.createModule(.{ .target = b.graph.host, .root_source_file = run.addOutputFileArg("generic.zig") });
        const runtime = mod(b, "../011-observed-writes/runtime.zig", false);
        runtime.addImport("domain", g.d);
        give(lowered, &.{ "domain", "access", "runtime" }, &.{ g.d, mod(b, "../013-mixed-calls/access.zig", false), runtime });
        const control = mod(b, "../014-snapshot-control/control.zig", false);
        give(control, &.{ "domain", "runtime" }, &.{ g.d, runtime });
        const suite = mod(b, "tests_mixed.zig", false);
        give(suite, &.{ "domain", "runtime", "raw", "lowered", "control", "store", "board", "handled" }, &.{ g.d, runtime, g.raw, lowered, control, store, g.board, g.handled });
        for ([_][]const u8{ "rows", "paths", "draft" }) |name| {
            const ordinary = mod(b, b.fmt("../014-snapshot-control/stress_{s}.ui.zig", .{name}), false);
            give(ordinary, &.{ "domain", "ui" }, &.{ g.d, g.marker });
            suite.addImport(b.fmt("stress_{s}", .{name}), ordinary);
            const ours = mod(b, b.fmt("stress_{s}.h.zig", .{name}), false);
            ours.addImport("board", g.board);
            suite.addImport(b.fmt("stress_{s}_h", .{name}), ours);
        }
        all.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = suite })).step);
    }

    const g = list(b, store, false);
    // 015's trace: 015's compare-after build beside the handle build.
    {
        const d = mod(b, "../015-keyed-list/domain.zig", false);
        const runtime = mod(b, "../011-observed-writes/runtime.zig", false);
        const keyed = mod(b, "../015-keyed-list/keyed.zig", false);
        const views = mod(b, "../015-keyed-list/views.zig", false);
        const handlers = mod(b, "../015-keyed-list/list.ui.zig", false);
        for ([_]*B.Module{ runtime, keyed, views, handlers }) |m| m.addImport("domain", d);
        for ([_]*B.Module{ keyed, views }) |m| m.addImport("runtime", runtime);
        views.addImport("keyed", keyed);
        const suite = mod(b, "tests_list.zig", false);
        give(suite, &.{ "old_domain", "runtime", "keyed", "old_views", "old_handlers" }, &.{ d, runtime, keyed, views, handlers });
        give(suite, &.{ "domain", "store", "views", "handlers", "screen" }, &.{ g.d, store, g.views, g.handlers, g.screen });
        all.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = suite })).step);
    }
    // Text: 015's commands and the text commands as plain Zig, beside handles.
    {
        const ordinary = mod(b, "../015-keyed-list/list.ui.zig", false);
        ordinary.addImport("domain", g.d);
        const titles = mod(b, "titles.ui.zig", false);
        titles.addImport("domain", g.d);
        const suite = mod(b, "tests_text.zig", false);
        give(suite, &.{ "domain", "store", "views", "handlers", "screen", "plain", "titles" }, &.{ g.d, store, g.views, g.handlers, g.screen, ordinary, titles });
        all.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = suite })).step);
    }

    const fast_store = mod(b, "store.zig", true);
    const fl = list(b, fast_store, true);
    const fm = mixed(b, fast_store, true);
    const bench = b.createModule(.{ .target = b.graph.host, .root_source_file = b.path("bench.zig"), .optimize = .fast });
    give(bench, &.{ "domain", "store", "views", "handlers", "screen", "old", "board", "handled", "raw" }, &.{ fl.d, fast_store, fl.views, fl.handlers, fl.screen, fm.d, fm.board, fm.handled, fm.raw });
    const ordinary = mod(b, "../015-keyed-list/list.ui.zig", true);
    ordinary.addImport("domain", fl.d);
    bench.addImport("plain", ordinary);
    const go = b.addRunArtifact(b.addExecutable(.{ .name = "bench", .root_module = bench }));
    go.has_side_effects = true;
    b.step("time", "Cost per event against list length").dependOn(&go.step);
}
