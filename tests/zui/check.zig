//! Compares fixture outputs, including real Zig errors resolved against the staged module.
const std = @import("std");
const map = @import("zui_map");

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    const cwd = std.Io.Dir.cwd();
    const expected = try cwd.readFileAlloc(init.io, args[1], a, .unlimited);
    if (args.len == 3) {
        const actual = try cwd.readFileAlloc(init.io, args[2], a, .unlimited);
        try same(args[1], expected, actual);
        return;
    }

    const generated = try cwd.realPathFileAlloc(init.io, args[2], a);
    const mappings = try cwd.readFileAlloc(init.io, args[3], a, .unlimited);
    const result = try std.process.run(a, init.io, .{ .argv = args[4..] });
    if (result.term != .exited or result.term.exited == 0) return error.ExpectedCompileFailure;
    var diagnostics: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, result.stderr, '\n');
    var found = false;
    while (lines.next()) |line| {
        const primary = std.mem.indexOf(u8, line, ": error: ");
        const end = primary orelse std.mem.indexOf(u8, line, ": note: ") orelse continue;
        const col = std.mem.lastIndexOfScalar(u8, line[0..end], ':') orelse return error.BadDiagnostic;
        const row = std.mem.lastIndexOfScalar(u8, line[0..col], ':') orelse return error.BadDiagnostic;
        const file = try cwd.realPathFileAlloc(init.io, line[0..row], a);
        if (!std.mem.eql(u8, generated, file)) {
            if (primary == null) continue;
            std.log.err("{s}", .{result.stderr});
            return error.ForeignCompileError;
        }
        const position = try map.position(line[row + 1 .. end]);
        const origin = try map.resolve(mappings, position) orelse return error.UnmappedDiagnostic;
        try diagnostics.print(a, "{s}:{f}{s}\n", .{ origin.path, origin.at, line[end..] });
        found = found or primary != null;
    }
    if (!found) {
        std.log.err("{s}", .{result.stderr});
        return error.MissingMappedError;
    }
    try same(args[1], expected, diagnostics.items);
}

fn same(path: []const u8, expected: []const u8, actual: []const u8) !void {
    if (!std.mem.eql(u8, expected, actual)) {
        std.log.err("{s} differs, actual output follows\n{s}", .{ path, actual });
        return error.FixtureMismatch;
    }
}
