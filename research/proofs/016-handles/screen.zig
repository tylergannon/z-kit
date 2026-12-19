//! A mounted screen over the handle store: one row of views per item, and
//! three views that belong to no item.
const std = @import("std");
const h = @import("store");
const views = @import("views");

pub const Board = views.Board;

pub fn Screen(comptime item_views: anytype) type {
    return struct {
        const Self = @This();
        pub const Each = h.Each(Board, item_views);

        board: Board,
        each: Each,
        count: *h.Cell,
        first: *h.Cell,
        chosen: *h.Cell,

        /// Fills in place: the store must not move once items exist.
        pub fn init(self: *Self, a: std.mem.Allocator) !void {
            self.board.init(a, .{});
            self.each = .{ .s = &self.board };
            self.count = try self.board.mount(views.count, 0);
            self.first = try self.board.mount(views.first, 0);
            self.chosen = try self.board.mount(views.chosen, 0);
            try self.board.flush();
        }

        pub fn deinit(self: *Self) void {
            self.each.deinit();
            for (self.globals()) |cell| self.board.unmount(cell);
            self.board.deinit();
        }

        pub fn show(self: *Self) !void {
            try self.each.reconcile();
            try self.board.flush();
        }

        pub fn globals(self: *Self) [3]*h.Cell {
            return .{ self.count, self.first, self.chosen };
        }
    };
}
