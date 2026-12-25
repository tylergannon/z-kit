//! Guards test discovery when a lane adds a suite or changes its named tests.
const std = @import("std");
const options = @import("test_options");

pub fn check() !void {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var src = try std.Io.Dir.cwd().openDir(io, "src", .{ .iterate = true });
    defer src.close(io);
    var files = try src.walk(gpa);
    defer files.deinit();

    var found = false;
    while (try files.next(io)) |file| {
        if (file.kind != .file or !std.mem.endsWith(u8, file.path, ".zig")) continue;
        const prefix = try std.fmt.allocPrint(gpa, "{s}.test.", .{file.path[0 .. file.path.len - ".zig".len]});
        defer gpa.free(prefix);
        std.mem.replaceScalar(u8, prefix, std.fs.path.sep, '.');
        if (!options.gtk and (std.mem.startsWith(u8, prefix, "ui.") or
            std.mem.startsWith(u8, prefix, "main.") or std.mem.startsWith(u8, prefix, "app."))) continue;
        if (options.filters.len > 0) {
            for (options.filters) |filter| {
                if (std.mem.startsWith(u8, prefix, filter)) break;
            } else continue;
        }

        const source = try file.dir.readFileAllocOptions(io, file.basename, gpa, .unlimited, .of(u8), 0);
        defer gpa.free(source);
        if (!hasNamedTest(source)) {
            const suite = std.mem.eql(u8, file.basename, "tests.zig") or
                std.mem.endsWith(u8, file.basename, "_tests.zig") or
                std.mem.endsWith(u8, file.basename, "_test.zig");
            if (suite and !std.mem.eql(u8, file.path, "core_tests.zig")) {
                std.debug.print("Empty Sheets test suite: src/{s}\n", .{file.path});
                return error.EmptySheetsTestSuite;
            }
            continue;
        }
        for (@import("builtin").test_functions) |func| {
            if (std.mem.startsWith(u8, func.name, prefix)) break;
        } else {
            std.debug.print("Undiscovered Sheets tests in src/{s}\n", .{file.path});
            return error.MissingSheetsTests;
        }
        found = true;
    }
    if (!found) return error.EmptySheetsTestLane;
}

fn hasNamedTest(source: [:0]const u8) bool {
    var tokens = std.zig.Tokenizer.init(source);
    while (true) switch (tokens.next().tag) {
        .keyword_test => if (tokens.next().tag == .string_literal) return true,
        .eof => return false,
        else => {},
    };
}
