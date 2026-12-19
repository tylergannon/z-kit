//! UI input loop. Replay mode uses the same SDL queue, hit testing and drawing.
const std = @import("std");
const App = @import("app").App;
const Frame = @import("frame").Frame;
const surface = @import("surface");

extern fn relay_open(w: c_int, h: c_int, hidden: c_int) c_int;
extern fn relay_close() void;
extern fn relay_begin(fresh: *c_int) ?*anyopaque;
extern fn relay_paint(context: *anyopaque, commands: [*]const surface.Draw, count: usize) c_int;
extern fn relay_present(path: ?[*:0]const u8) c_int;
extern fn relay_next(wait: c_int, x: *c_int, y: *c_int) c_int;
extern fn relay_inject(key: c_int, x: c_int, y: c_int) c_int;

const Window = struct {
    scene: surface.Scene = .{},
    hover: u8 = 0,
    frame: Frame = .{},
    painter: surface.Painter = .{},
    full: bool,
    presentations: usize = 0,

    fn draw(self: *Window, folder: ?[]const u8) !void {
        self.presentations += 1;
        self.scene.draw(&self.frame, self.hover);
        var fresh: c_int = 0;
        const cr = relay_begin(&fresh) orelse return error.BeginFailed;
        self.painter.prepare(&self.scene, self.full or fresh != 0);
        if (folder != null) std.debug.print("paint {d} {d} {d}\n", .{ self.presentations, self.painter.mask, self.painter.count });
        if (relay_paint(cr, &self.painter.commands, self.painter.count) == 0) return error.PaintFailed;
        var path: [4096]u8 = undefined;
        const png = if (folder) |dir|
            (try std.mem.printSentinel(&path, "{s}/{d:0>3}.png", .{ dir, self.presentations }, 0)).ptr
        else
            null;
        if (relay_present(png) == 0) return error.PresentFailed;
    }

    fn next(self: *Window, replay: bool) !?u8 {
        var x: c_int = 0;
        var y: c_int = 0;
        var idle: usize = 0;
        while (idle < 8) {
            const event = relay_next(@intFromBool(!replay), &x, &y);
            switch (event) {
                0 => idle += 1,
                -1 => return null,
                -2 => {
                    const key = self.scene.hit(x, y);
                    if (key != 0) return key;
                    if (replay) return error.MissedButton;
                },
                -3 => {
                    const key = self.scene.hit(x, y);
                    if (!replay and key != self.hover) {
                        self.hover = key;
                        try self.draw(null);
                    }
                },
                -4 => if (!replay) try self.draw(null),
                else => {
                    const key: u8 = @intCast(event);
                    if (std.mem.findScalar(u8, "12345678ijkudpt+faxrbvgn", key) != null) return key;
                    if (replay) return error.InvalidAction;
                },
            }
        }
        return error.NoInput;
    }
};

fn inject(arg: []const u8) !void {
    if (std.mem.findScalar(u8, arg, ',')) |comma| {
        const x = try std.fmt.parseInt(c_int, arg[0..comma], 10);
        const y = try std.fmt.parseInt(c_int, arg[comma + 1 ..], 10);
        if (relay_inject(-2, x, y) == 0) return error.ClickFailed;
    } else {
        if (arg.len != 1 or relay_inject(arg[0], 0, 0) == 0) return error.KeyFailed;
    }
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const full = args.len >= 3 and std.mem.eql(u8, args[1], "--full-replay");
    const replay = full or (args.len >= 3 and std.mem.eql(u8, args[1], "--replay"));
    if (!replay and args.len != 1) return error.ExpectedReplayDirectoryAndActions;
    if (replay) try std.Io.Dir.cwd().createDirPath(init.io, args[2]);
    var w: c_int = surface.width;
    var h: c_int = surface.height;
    var start: usize = 3;
    if (replay and args.len >= 6 and std.mem.eql(u8, args[3], "--size")) {
        w = try std.fmt.parseInt(c_int, args[4], 10);
        h = try std.fmt.parseInt(c_int, args[5], 10);
        if (w <= 0 or h <= 0) return error.InvalidSize;
        start = 6;
    }
    if (relay_open(w, h, @intFromBool(replay)) == 0) return error.WindowFailed;
    defer relay_close();
    const app = try App.create(init.gpa, .values);
    defer app.destroy();
    var window: Window = .{ .full = full };
    try window.frame.apply(try app.commit(null));
    if (replay) {
        try window.draw(args[2]);
        try window.frame.record(init.io);
        for (args[start..]) |event| {
            try inject(event);
            const key = try window.next(true) orelse return error.ReplayInterrupted;
            if (window.scene.guide.action(key)) |action| try window.frame.apply(try app.commit(action));
            try window.draw(args[2]);
            try window.frame.record(init.io);
        }
        return;
    }
    try window.draw(null);
    while (try window.next(false)) |key| {
        window.hover = 0;
        if (window.scene.guide.action(key)) |action| try window.frame.apply(try app.commit(action));
        try window.draw(null);
    }
}
