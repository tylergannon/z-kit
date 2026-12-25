//! Owns sparse cell storage when workbook edits change the addressable data.
const t = @import("../types.zig");
const g = @import("reactive_graph");

pub const Grid = struct {
    owner: g.Owner,
    limits: t.WorkbookLimits,

    pub fn init(owner: g.Owner, limits: t.WorkbookLimits) !Grid {
        return .{ .owner = try owner.child(), .limits = limits };
    }

    pub fn deinit(self: *Grid) void {
        self.owner.deinit();
    }

    /// Borrow the current input through the next edit. Absent cells are blank.
    pub fn read(_: *const Grid, address: t.Address) !t.Cell {
        if (address.sheet != .first) return error.UnknownSheet;
        _ = try t.CellCoord.init(address.cell.row, address.cell.col);
        return .{};
    }

    /// Preflight the whole transaction before publishing any changes.
    pub fn apply(self: *Grid, changes: []const t.EditDelta.Change) !void {
        if (changes.len > self.limits.max_cells) return error.CellLimit;
        if (changes.len != 0) return error.Unsupported;
    }
};
