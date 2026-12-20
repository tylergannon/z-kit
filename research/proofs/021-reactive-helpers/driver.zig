const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 3) return error.Usage;
    const cwd = std.Io.Dir.cwd();
    const src = try cwd.readFileAllocOptions(init.io, args[1], a, .limited(1024 * 1024), .of(u8), 0);
    const output = try @import("lower").lower(a, src);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = output });
}
