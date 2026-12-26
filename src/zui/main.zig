//! Owns the host compiler command line and paired Zig/map file publication.
const std = @import("std");
const zui = @import("compile.zig");
const map = @import("map.zig");

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const cwd = std.Io.Dir.cwd();
    var buffer: [4096]u8 = undefined;
    var errout = std.Io.File.stderr().writerStreaming(init.io, &buffer);
    if (args.len == 4 and std.mem.eql(u8, args[1], "--resolve")) {
        const bytes = try cwd.readFileAlloc(init.io, args[2], arena, .unlimited);
        const origin = map.resolve(bytes, map.position(args[3]) catch {
            try errout.interface.writeAll("expected positive line:column\n");
            try errout.interface.flush();
            return 2;
        }) catch {
            try errout.interface.writeAll("invalid zui-map 1 file\n");
            try errout.interface.flush();
            return 1;
        } orelse {
            try errout.interface.writeAll("no authored source for this position\n");
            try errout.interface.flush();
            return 1;
        };
        var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
        try stdout.interface.print("{s}:{f}\n", .{ origin.path, origin.at });
        try stdout.interface.flush();
        return 0;
    }
    if (args.len != 5 or args[1].len == 0 or std.mem.indexOfAny(u8, args[1], "\r\n") != null) {
        try errout.interface.writeAll("usage: zui <authored path> <input.zui> <output.zig> <output.map> | --resolve <file.map> <line:column>\n");
        try errout.interface.flush();
        return 2;
    }
    var source: zui.Source = .{
        .arena = arena,
        .path = args[1],
        .text = try cwd.readFileAllocOptions(init.io, args[2], arena, .unlimited, .of(u8), 0),
    };
    const output = zui.compile(&source) catch |err| switch (err) {
        error.OutOfMemory => return err,
        error.InvalidSource, error.Unsupported => {
            try source.render(&errout.interface);
            try errout.interface.flush();
            return 1;
        },
    };
    try cwd.writeFile(init.io, .{ .sub_path = args[3], .data = output.zig });
    try cwd.writeFile(init.io, .{ .sub_path = args[4], .data = output.map });
    return 0;
}
