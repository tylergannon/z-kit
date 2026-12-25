//! Grid owns sparse workbook inputs, including sheet ID allocation and atomic replacement.
const std = @import("std");
const t = @import("../types.zig");
const g = @import("reactive_graph");

const Cells = std.array_hash_map.Auto(t.Address, t.Cell);

pub const Grid = struct {
    owner: g.Owner,
    limits: t.WorkbookLimits,
    cells: Cells = .empty,
    live_bytes: usize = 0,
    last_sheet: u32 = @backingInt(t.SheetId.first),

    pub fn init(owner: g.Owner, limits: t.WorkbookLimits) !Grid {
        return .{ .owner = try owner.child(), .limits = limits };
    }

    pub fn deinit(self: *Grid) void {
        const allocator = self.owner.rt.allocator;
        for (self.cells.values()) |cell| allocator.free(contentBytes(cell));
        self.cells.deinit(allocator);
        self.owner.deinit();
        self.* = undefined;
    }

    /// IDs are contiguous while sheets are append-only. No per-sheet grid allocation.
    pub fn addSheet(self: *Grid) !t.SheetId {
        self.last_sheet = std.math.add(u32, self.last_sheet, 1) catch return error.SheetLimit;
        return @fromBackingInt(@intCast(self.last_sheet));
    }

    fn validate(self: *const Grid, address: t.Address) !void {
        const id = @backingInt(address.sheet);
        if (id == 0 or id > self.last_sheet) return error.UnknownSheet;
        _ = try t.CellCoord.init(address.cell.row, address.cell.col);
    }

    /// Borrow the current input through the next edit. Absent cells are blank.
    pub fn read(self: *const Grid, address: t.Address) !t.Cell {
        try self.validate(address);
        return self.cells.get(address) orelse .{};
    }

    /// Unordered, including formatted blanks. Borrow until the next apply attempt.
    pub fn populatedAddresses(self: *const Grid) []const t.Address {
        return self.cells.keys();
    }

    pub fn cellCount(self: *const Grid) usize {
        return self.cells.count();
    }

    pub fn contentByteCount(self: *const Grid) usize {
        return self.live_bytes;
    }

    pub fn apply(self: *Grid, changes: []const t.EditDelta.Change) !void {
        try self.applyChanges(changes, .after);
    }

    /// History uses the identical preflight and ownership boundary in reverse.
    pub fn restore(self: *Grid, changes: []const t.EditDelta.Change) !void {
        try self.applyChanges(changes, .before);
    }

    fn applyChanges(self: *Grid, changes: []const t.EditDelta.Change, comptime side: enum { before, after }) !void {
        if (changes.len == 0) return;
        for (changes) |*change| {
            try self.validate(change.address);
            if (contentBytes(@field(change, @tagName(side))).len > self.limits.max_cell_bytes)
                return error.CellLimit;
        }

        // A single keystroke needs no temporary map.
        if (changes.len == 1) {
            var cell = @field(changes[0], @tagName(side));
            return self.publish(&.{changes[0].address}, (&cell)[0..1]);
        }

        // A repeated address has one final value. Walking backwards on undo
        // restores the first before image, even for overlapping moves.
        const allocator = self.owner.rt.allocator;
        var staged: Cells = .empty;
        defer staged.deinit(allocator);
        try staged.ensureTotalCapacity(allocator, changes.len);
        for (0..changes.len) |i| {
            const change = &changes[if (side == .after) i else changes.len - 1 - i];
            staged.putAssumeCapacity(change.address, @field(change, @tagName(side)));
        }
        try self.publish(staged.keys(), staged.values());
    }

    fn publish(self: *Grid, addresses: []const t.Address, cells: []t.Cell) !void {
        // Subtract all displaced inputs first. The final state alone must
        // fit, independent of change order or caller-supplied before images.
        var count = self.cellCount();
        var bytes = self.live_bytes;
        for (addresses) |addr| {
            if (self.cells.get(addr)) |old| {
                count -= 1;
                bytes -= contentBytes(old).len;
            }
        }
        for (cells) |cell| {
            if (isEmpty(cell)) continue;
            count += 1;
            bytes = std.math.add(usize, bytes, contentBytes(cell).len) catch return error.CellLimit;
        }
        if (count > self.limits.max_cells or bytes > self.limits.max_cell_bytes)
            return error.CellLimit;

        // Inputs may borrow from any old cell. Copy everything before
        // releasing even one old slice. After reserve, publication cannot fail.
        const allocator = self.owner.rt.allocator;
        var copied: usize = 0;
        errdefer for (cells[0..copied]) |cell| allocator.free(contentBytes(cell));
        for (cells) |*cell| {
            cell.* = try cloneCell(allocator, cell.*);
            copied += 1;
        }
        try self.cells.ensureTotalCapacity(allocator, count);
        for (addresses) |addr| {
            if (self.cells.fetchSwapRemove(addr)) |old| allocator.free(contentBytes(old.value));
        }
        for (addresses, cells) |addr, cell| {
            if (!isEmpty(cell)) self.cells.putAssumeCapacityNoClobber(addr, cell);
        }
        self.live_bytes = bytes;
        std.debug.assert(self.cellCount() == count);
    }
};

fn isEmpty(cell: t.Cell) bool {
    return cell.content == .literal and cell.content.literal == .blank and std.meta.eql(cell.format, t.Format{});
}

/// Grid and History use the same definition of owned content bytes.
pub fn contentBytes(cell: t.Cell) []const u8 {
    return switch (cell.content) {
        .formula => |source| source,
        .literal => |value| if (value == .text) value.text else "",
    };
}

pub fn cloneCell(allocator: std.mem.Allocator, cell: t.Cell) !t.Cell {
    var copy = cell;
    switch (cell.content) {
        .formula => |source| copy.content.formula = try allocator.dupe(u8, source),
        .literal => |value| if (value == .text) {
            copy.content.literal.text = try allocator.dupe(u8, value.text);
        },
    }
    return copy;
}
