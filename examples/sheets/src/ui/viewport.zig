//! Owns viewport geometry when scrolling changes the visible sheet region.
const t = @import("../types.zig");

pub const Viewport = struct {
    origin: t.CellCoord = .{ .row = 0, .col = 0 },

    pub fn scrollTo(self: *Viewport, row: usize, col: usize) !void {
        self.origin = try t.CellCoord.init(row, col);
    }
};
