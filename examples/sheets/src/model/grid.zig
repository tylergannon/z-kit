//! Grid owns sparse workbook inputs, including sheet ID allocation and atomic replacement.
const std = @import("std");
const t = @import("../types.zig");
const g = @import("reactive_graph");

const Allocator = std.mem.Allocator;
const parser = @import("../formula/parser.zig");
const ast = @import("../formula/ast.zig");
const Cells = std.array_hash_map.Auto(t.Address, t.Cell);

/// Inclusive bounds, including formatted blanks. Empty extents are null.
pub const Extent = struct {
    min_row: u32,
    max_row: u32,
    count: usize,

    fn include(extent: *?Extent, other: Extent) void {
        if (extent.*) |*e| {
            e.min_row = @min(e.min_row, other.min_row);
            e.max_row = @max(e.max_row, other.max_row);
            e.count += other.count;
        } else extent.* = other;
    }
};

/// A sorted list of nonempty 64-row blocks. Reading a column is ordered,
/// even after swap-removes in Cells. A distant edit never fills the gap.
const Column = struct {
    const Block = struct { base: u32, bits: u64 };
    blocks: std.ArrayList(Block) = .empty,
    count: usize = 0,

    fn lowerBound(self: Column, base: u32) usize {
        const blocks = self.blocks.items;
        if (blocks.len == 0 or base > blocks[blocks.len - 1].base) return blocks.len;
        if (base == blocks[blocks.len - 1].base) return blocks.len - 1;
        var lo: usize = 0;
        var hi = blocks.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (blocks[mid].base < base) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    fn insert(self: *Column, allocator: Allocator, row: u32) !void {
        const base = row & ~@as(u32, 63);
        const i = self.lowerBound(base);
        if (i == self.blocks.items.len or self.blocks.items[i].base != base)
            try self.blocks.insert(allocator, i, .{ .base = base, .bits = 0 });
        self.blocks.items[i].bits |= @as(u64, 1) << @truncate(row);
        self.count += 1;
    }

    fn remove(self: *Column, row: u32) void {
        const i = self.lowerBound(row & ~@as(u32, 63));
        self.blocks.items[i].bits &= ~(@as(u64, 1) << @truncate(row));
        if (self.blocks.items[i].bits == 0) _ = self.blocks.orderedRemove(i);
        self.count -= 1;
    }

    fn extent(self: Column) Extent {
        const first = self.blocks.items[0];
        const last = self.blocks.getLast();
        return .{
            .min_row = first.base + @ctz(first.bits),
            .max_row = last.base + 63 - @clz(last.bits),
            .count = self.count,
        };
    }

    fn visit(self: Column, cells: *const Cells, range: t.Range, col: u16, ctx: anytype, comptime f: anytype) !void {
        // Row-major pastes leave a constant stride between successive
        // cells of a column. Verify each prediction against the full key:
        // scattered edits and swap-removes fall back to the hash index.
        var previous: usize = 0;
        var stride: usize = 1;
        const first = range.first.row;
        const start = self.lowerBound(first & ~@as(u32, 63));
        for (self.blocks.items[start..]) |block| {
            if (block.base > range.last.row) break;
            var bits = block.bits;
            while (bits != 0) : (bits &= bits - 1) {
                const row = block.base + @ctz(bits);
                if (row < first) continue;
                if (row > range.last.row) return;
                const at: t.Address = .{ .sheet = range.sheet, .cell = .{ .row = row, .col = col } };
                const next = previous +% stride;
                const index = if (next < cells.count() and std.meta.eql(cells.keys()[next], at))
                    next
                else
                    cells.getIndex(at).?;
                stride = index -% previous;
                previous = index;
                try f(ctx, at, cells.values()[index]);
            }
        }
    }
};

pub const Sheet = struct {
    id: t.SheetId,
    name: []const u8,
    columns: std.array_hash_map.Auto(u16, Column) = .empty,
    bounds: ?Extent = null,
    dirty: bool = false,

    fn insert(self: *Sheet, allocator: Allocator, cell: t.CellCoord) !void {
        const entry = try self.columns.getOrPut(allocator, cell.col);
        if (!entry.found_existing) entry.value_ptr.* = .{};
        errdefer if (!entry.found_existing) {
            _ = self.columns.swapRemove(cell.col);
        };
        try entry.value_ptr.insert(allocator, cell.row);
        Extent.include(&self.bounds, .{ .min_row = cell.row, .max_row = cell.row, .count = 1 });
    }

    fn remove(self: *Sheet, allocator: Allocator, cell: t.CellCoord) void {
        const column = self.columns.getPtr(cell.col).?;
        column.remove(cell.row);
        if (column.count == 0) {
            column.blocks.deinit(allocator);
            _ = self.columns.swapRemove(cell.col);
        }
        const bounds = &self.bounds.?;
        bounds.count -= 1;
        if (cell.row == bounds.min_row or cell.row == bounds.max_row) self.dirty = true;
    }

    fn repair(self: *Sheet) void {
        if (!self.dirty) return;
        self.bounds = null;
        for (self.columns.values()) |column| Extent.include(&self.bounds, column.extent());
        self.dirty = false;
    }
};

/// Capture one stable ID per qualified reference in parser order. Keep this
/// beside the input, independent of whether a memo has ever been materialized.
/// Zero denotes a name that was missing when the formula was entered.
const Bindings = std.array_hash_map.Auto(t.Address, []const t.SheetId);

fn freeBindings(allocator: Allocator, bindings: *Bindings) void {
    for (bindings.values()) |ids| allocator.free(ids);
    bindings.deinit(allocator);
}

const Capture = struct {
    grid: *const Grid,
    ids: std.ArrayList(t.SheetId) = .empty,

    fn record(self: *Capture, sheet: *ast.Sheet) !void {
        try self.ids.append(self.grid.owner.rt.allocator, self.grid.sheetByName(sheet.named) orelse @fromBackingInt(0));
    }
};

/// Visit each explicit sheet qualifier once. The parser gives both corners
/// of a range the same qualifier and bounds recursion depth.
pub fn visitNames(expr: *ast.Expr, ctx: anytype, comptime visit: anytype) !void {
    switch (expr.*) {
        .reference => |*ref| if (ref.sheet == .named) try visit(ctx, &ref.sheet),
        .range => |*range| if (range.first.sheet == .named) {
            try visit(ctx, &range.first.sheet);
            range.last.sheet = range.first.sheet;
        },
        .unary => |unary| try visitNames(@constCast(unary.operand), ctx, visit),
        .binary => |binary| {
            try visitNames(@constCast(binary.left), ctx, visit);
            try visitNames(@constCast(binary.right), ctx, visit);
        },
        .call => |call| for (call.args) |arg| try visitNames(@constCast(arg), ctx, visit),
        .literal, .unknown_name, .unsupported => {},
    }
}

pub const Grid = struct {
    bindings: Bindings = .empty,
    owner: g.Owner,
    limits: t.WorkbookLimits,
    cells: Cells = .empty,
    live_bytes: usize = 0,
    sheet_list: std.ArrayList(Sheet) = .empty,

    pub fn init(owner: g.Owner, limits: t.WorkbookLimits) !Grid {
        var grid: Grid = .{ .owner = try owner.child(), .limits = limits };
        errdefer grid.deinit();
        _ = try grid.addSheet();
        return grid;
    }

    pub fn deinit(self: *Grid) void {
        const allocator = self.owner.rt.allocator;
        for (self.cells.values()) |cell| allocator.free(contentBytes(cell));
        self.cells.deinit(allocator);
        freeBindings(allocator, &self.bindings);
        for (self.sheet_list.items) |*sheet| {
            allocator.free(sheet.name);
            for (sheet.columns.values()) |*column| column.blocks.deinit(allocator);
            sheet.columns.deinit(allocator);
        }
        self.sheet_list.deinit(allocator);
        self.owner.deinit();
        self.* = undefined;
    }

    /// Names and sheet records borrow the grid until its next mutation.
    pub fn sheets(self: *const Grid) []const Sheet {
        return self.sheet_list.items;
    }

    pub fn sheetName(self: *const Grid, id: t.SheetId) ?[]const u8 {
        const n = @backingInt(id);
        if (n == 0 or n > self.sheets().len) return null;
        return self.sheets()[n - 1].name;
    }

    pub fn sheetByName(self: *const Grid, name: []const u8) ?t.SheetId {
        for (self.sheets()) |sheet| if (std.ascii.eqlIgnoreCase(sheet.name, name)) return sheet.id;
        return null;
    }

    pub fn addSheet(self: *Grid) !t.SheetId {
        var buf: [32]u8 = undefined;
        var n: u64 = self.sheets().len;
        while (true) {
            n += 1;
            const name = std.fmt.bufPrint(&buf, "Sheet{d}", .{n}) catch unreachable;
            if (self.sheetByName(name) == null) return self.addSheetNamed(name);
        }
    }

    fn copyName(self: *const Grid, name: []const u8, current: ?t.SheetId) ![]const u8 {
        if (std.mem.trim(u8, name, &std.ascii.whitespace).len == 0 or
            std.mem.indexOfScalar(u8, name, 0) != null or !std.unicode.utf8ValidateSlice(name)) return error.InvalidSheetName;
        if (self.sheetByName(name)) |id| if (id != current) return error.DuplicateSheetName;
        return self.owner.rt.allocator.dupe(u8, name);
    }

    /// IDs are contiguous while sheets are append-only.
    pub fn addSheetNamed(self: *Grid, name: []const u8) !t.SheetId {
        const allocator = self.owner.rt.allocator;
        if (self.sheets().len == std.math.maxInt(u32)) return error.SheetLimit;
        const id: t.SheetId = @fromBackingInt(@intCast(self.sheets().len + 1));
        const owned = try self.copyName(name, null);
        errdefer allocator.free(owned);
        try self.sheet_list.append(allocator, .{ .id = id, .name = owned });
        return id;
    }

    /// Existing formulas retain the target ID through formatting and memo
    /// eviction. This does not rewrite source text or history snapshots.
    /// Until the structural-edit contract carries bindings through moves
    /// and undo, restoring or moving a formula after rename can yield #REF!
    /// or resolve to a different sheet if the old name has been reused.
    pub fn renameSheet(self: *Grid, id: t.SheetId, name: []const u8) !void {
        const old = self.sheetName(id) orelse return error.UnknownSheet;
        self.sheet_list.items[@backingInt(id) - 1].name = try self.copyName(name, id);
        self.owner.rt.allocator.free(old);
    }

    pub fn colExtent(self: *const Grid, id: t.SheetId, col: u16) ?Extent {
        _ = self.sheetName(id) orelse return null;
        const column = self.sheets()[@backingInt(id) - 1].columns.get(col) orelse return null;
        return column.extent();
    }

    pub fn sheetExtent(self: *const Grid, id: t.SheetId) ?Extent {
        _ = self.sheetName(id) orelse return null;
        return self.sheets()[@backingInt(id) - 1].bounds;
    }

    /// Calls f(ctx, address, cell) for populated inputs, including styled blanks.
    /// Rows ascend within each column. Column order is unspecified. The callback
    /// borrows the cell and must not edit the grid.
    pub fn forEachInRange(self: *const Grid, range: t.Range, ctx: anytype, comptime f: anytype) !void {
        try self.validate(.{ .sheet = range.sheet, .cell = range.first });
        try self.validate(.{ .sheet = range.sheet, .cell = range.last });
        const bounds = self.sheetExtent(range.sheet) orelse return;
        if (bounds.max_row < range.first.row or bounds.min_row > range.last.row) return;
        const columns = &self.sheets()[@backingInt(range.sheet) - 1].columns;
        if (range.last.col - range.first.col + 1 < columns.count()) {
            for (range.first.col..range.last.col + 1) |index| {
                const col: u16 = @intCast(index);
                const column = columns.get(col) orelse continue;
                try column.visit(&self.cells, range, col, ctx, f);
            }
        } else {
            for (columns.keys(), columns.values()) |col, column| {
                if (col >= range.first.col and col <= range.last.col) try column.visit(&self.cells, range, col, ctx, f);
            }
        }
    }

    fn validate(self: *const Grid, address: t.Address) !void {
        _ = self.sheetName(address.sheet) orelse return error.UnknownSheet;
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

    pub fn sheetBindings(self: *const Grid, at: t.Address) []const t.SheetId {
        return self.bindings.get(at) orelse &.{};
    }

    fn capture(self: *const Grid, source: []const u8) ![]t.SheetId {
        const allocator = self.owner.rt.allocator;
        var scratch = std.heap.ArenaAllocator.init(allocator);
        defer scratch.deinit();
        const expr = parser.parse(scratch.allocator(), source) catch |err| {
            // Syntax errors are valid inputs. Engine.syntaxError reports them.
            if (err == error.OutOfMemory) return error.OutOfMemory;
            return &.{};
        };
        var ctx: Capture = .{ .grid = self };
        defer ctx.ids.deinit(allocator);
        try visitNames(@constCast(expr), &ctx, Capture.record);
        return ctx.ids.toOwnedSlice(allocator);
    }

    fn stageBindings(self: *Grid, addresses: []const t.Address, cells: []const t.Cell, pending: *Bindings) !void {
        const allocator = self.owner.rt.allocator;
        for (addresses, cells) |addr, cell| {
            const qualified = cell.content == .formula and std.mem.indexOfScalar(u8, cell.content.formula, '!') != null;
            if (!qualified and !self.bindings.contains(addr)) continue;
            // Retyping can repair unresolved names. Never redirect already
            // bound references, even when another sheet took the old name.
            var previous: []const t.SheetId = &.{};
            if (qualified) if (self.cells.get(addr)) |old| {
                if (old.content == .formula and std.mem.eql(u8, old.content.formula, cell.content.formula)) {
                    previous = self.sheetBindings(addr);
                    if (!std.meta.eql(old.format, cell.format) or std.mem.indexOfScalar(t.SheetId, previous, @fromBackingInt(0)) == null)
                        continue;
                }
            };
            const ids: []t.SheetId = if (qualified) try self.capture(cell.content.formula) else &.{};
            errdefer allocator.free(ids);
            for (previous, 0..) |id, i| {
                if (@backingInt(id) != 0) ids[i] = id;
            }
            try pending.put(allocator, addr, ids);
        }
        try self.bindings.ensureUnusedCapacity(allocator, pending.count());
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
        if (count > self.limits.max_cells or bytes > self.limits.max_content_bytes)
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
        var pending: Bindings = .empty;
        defer pending.deinit(allocator);
        errdefer for (pending.values()) |ids| allocator.free(ids);
        try self.stageBindings(addresses, cells, &pending);
        // Stage new positions while the old map still identifies them.
        // Roll back only successful inserts on failure. Repair each affected
        // sheet boundary once, including on the rollback path.
        defer for (addresses) |addr| self.sheet_list.items[@backingInt(addr.sheet) - 1].repair();
        var indexed: usize = 0;
        errdefer for (addresses[0..indexed], cells[0..indexed]) |addr, cell| {
            if (!isEmpty(cell) and !self.cells.contains(addr))
                self.sheet_list.items[@backingInt(addr.sheet) - 1].remove(allocator, addr.cell);
        };
        for (addresses, cells) |addr, cell| {
            if (!isEmpty(cell) and !self.cells.contains(addr))
                try self.sheet_list.items[@backingInt(addr.sheet) - 1].insert(allocator, addr.cell);
            indexed += 1;
        }
        for (addresses, cells) |addr, cell| {
            if (isEmpty(cell) and self.cells.contains(addr))
                self.sheet_list.items[@backingInt(addr.sheet) - 1].remove(allocator, addr.cell);
            if (self.cells.fetchSwapRemove(addr)) |old| allocator.free(contentBytes(old.value));
        }
        for (addresses, cells) |addr, cell| {
            if (!isEmpty(cell)) self.cells.putAssumeCapacityNoClobber(addr, cell);
        }
        for (pending.keys(), pending.values()) |addr, ids| {
            if (self.bindings.fetchSwapRemove(addr)) |old| allocator.free(old.value);
            if (ids.len != 0) self.bindings.putAssumeCapacityNoClobber(addr, ids);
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
