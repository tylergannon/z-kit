//! Check what Zig actually discovered, including indirect imports.
const std = @import("std");
const testing = std.testing;
const lane = @import("test_options").lane;

pub fn check() !void {
    const io = testing.io;
    const gpa = testing.allocator;
    var src = try std.Io.Dir.cwd().openDir(io, "src", .{ .iterate = true });
    defer src.close(io);
    var files = try src.walk(gpa);
    defer files.deinit();

    var found = false;
    while (try files.next(io)) |file| {
        if (file.kind != .file or !std.mem.endsWith(u8, file.path, ".zig")) continue;
        if (!std.mem.eql(u8, lane, "all") and !std.mem.startsWith(u8, file.path, lane ++ "/")) continue;

        const source = try file.dir.readFileAllocOptions(io, file.basename, gpa, .unlimited, .of(u8), 0);
        defer gpa.free(source);
        if (!hasNamedTest(source)) continue;

        // Zig names a test in some/feature.zig "some.feature.test.description".
        const prefix = try std.fmt.allocPrint(gpa, "{s}.test.", .{file.path[0 .. file.path.len - ".zig".len]});
        defer gpa.free(prefix);
        std.mem.replaceScalar(u8, prefix, '/', '.');
        for (@import("builtin").test_functions) |func| {
            if (std.mem.startsWith(u8, func.name, prefix)) break;
        } else {
            std.debug.print("No tests discovered from src/{s}. List it in the tests.zig beside it, or in main.zig.\n", .{file.path});
            return error.MissingMapsTests;
        }
        found = true;
    }
    if (!found) return error.EmptyMapsTestLane;
}

fn hasNamedTest(source: [:0]const u8) bool {
    var tokens = std.zig.Tokenizer.init(source);
    while (true) switch (tokens.next().tag) {
        .keyword_test => if (tokens.next().tag == .string_literal) return true,
        .eof => return false,
        else => {},
    };
}
