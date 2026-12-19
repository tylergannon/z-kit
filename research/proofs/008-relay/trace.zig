const std = @import("std");
const App = @import("app").App;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2 or args.len > 3 or !std.mem.eql(u8, args[1], "--trace")) return error.ExpectedTrace;
    const keys = if (args.len == 3) args[2] else "ufifi1xa";
    const app = try App.create(init.gpa, .values);
    defer app.destroy();
    var frame: @import("app").Frame = .{};
    try frame.apply(try app.commit(null));
    try frame.record(init.io);
    for (keys) |key| {
        try frame.apply(try app.commit(key));
        try frame.record(init.io);
    }
}
