const std = @import("std");
const d = @import("domain");
const engine = @import("engine.zig");

pub fn Harness(comptime mode: engine.Mode, comptime accelerated: bool) type {
    const Views = if (mode == .dynamic) @import("compiled") else @import("plain");
    const Host = engine.Engine(d, Views, mode);
    return struct {
        const Self = @This();
        editor: d.Editor,
        host: Host,
        hits: usize = 0,

        pub fn init(a: std.mem.Allocator) Self {
            return .{ .editor = d.Editor.init(a), .host = Host.init(a) };
        }
        pub fn deinit(self: *Self) void {
            self.host.deinit();
            self.editor.deinit();
        }

        pub fn apply(self: *Self, c: d.Command) !void {
            try self.editor.apply(c);
            if (accelerated) {
                if (@import("hint").affected(c)) |key| {
                    if (try self.host.updateOne(self.editor.find(key).?, &self.editor.context)) {
                        self.hits += 1;
                        return;
                    }
                }
            }
            try self.host.sync(self.editor.items.items, &self.editor.context);
        }
        pub fn idAt(self: *Self, i: usize) u64 {
            return self.host.idAt(i);
        }
        pub fn count(self: *Self) usize {
            return self.host.count();
        }
        pub fn text(self: *Self, id: u64, name: []const u8) ?[]const u8 {
            return self.host.text(id, name);
        }
        pub fn serial(self: *Self, id: u64, name: []const u8) ?u64 {
            return self.host.serial(id, name);
        }
    };
}
