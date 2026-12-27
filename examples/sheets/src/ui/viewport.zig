//! Owns sheet geometry when scrolling, resizing or selecting changes which cells are on screen and where.
//!
//! Pure arithmetic with no GTK: every position is in logical pixels of the grid
//! widget, with the row and column headers at its top and left edges.
const std = @import("std");
const t = @import("../types.zig");

pub const row_count: u32 = t.WorkbookLimits.rows;
pub const col_count: u32 = t.WorkbookLimits.columns;

pub const min_header_width = 54;

pub const Metrics = struct {
    col_width: u32 = 104,
    row_height: u32 = 26,
    /// Grows with the row numbers on screen. See `Viewport.fitHeader`.
    header_width: u32 = min_header_width,
    header_height: u32 = 28,
    min_size: u32 = 12,
    max_size: u32 = 1600,
    /// Half-width of the strip around a header divider that starts a resize.
    grab: f64 = 4,
    /// Half-size of the square around the fill handle that starts a fill.
    handle: f64 = 5,
};

/// One run of rows or columns: a default size plus sparse overrides.
pub const Axis = struct {
    count: u32,
    default: u32,
    /// Sorted by index. `after` is the summed difference from the default of
    /// every override up to and including this one.
    overrides: std.ArrayList(Override) = .empty,

    const Override = struct { index: u32, size: u32, after: i64 };

    pub fn deinit(self: *Axis, gpa: std.mem.Allocator) void {
        self.overrides.deinit(gpa);
    }

    /// The number of overrides whose index is below `index`.
    fn below(self: *const Axis, index: u32) usize {
        var lo: usize = 0;
        var hi: usize = self.overrides.items.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.overrides.items[mid].index < index) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    pub fn size(self: *const Axis, index: u32) u32 {
        const at = self.below(index);
        if (at < self.overrides.items.len and self.overrides.items[at].index == index) return self.overrides.items[at].size;
        return self.default;
    }

    /// Where `index` starts. `index == count` gives the full length.
    pub fn offset(self: *const Axis, index: u32) u64 {
        const at = self.below(index);
        const shift: i64 = if (at == 0) 0 else self.overrides.items[at - 1].after;
        return @intCast(@as(i64, index) * self.default + shift);
    }

    pub fn total(self: *const Axis) u64 {
        return self.offset(self.count);
    }

    fn startOf(self: *const Axis, at: usize) u64 {
        const item = self.overrides.items[at];
        const shift: i64 = if (at == 0) 0 else self.overrides.items[at - 1].after;
        return @intCast(@as(i64, item.index) * self.default + shift);
    }

    /// The index whose span holds `px`, held to the last index past the end.
    pub fn indexAt(self: *const Axis, px: u64) u32 {
        // The last override that starts at or before px.
        var lo: usize = 0;
        var hi: usize = self.overrides.items.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.startOf(mid) <= px) lo = mid + 1 else hi = mid;
        }
        const index: u64 = if (lo == 0) px / self.default else found: {
            const item = self.overrides.items[lo - 1];
            const end = self.startOf(lo - 1) + item.size;
            if (px < end) break :found item.index;
            break :found @as(u64, item.index) + 1 + (px - end) / self.default;
        };
        return @intCast(@min(index, self.count - 1));
    }

    /// Setting the default size removes the override.
    pub fn resize(self: *Axis, gpa: std.mem.Allocator, index: u32, new_size: u32) !void {
        std.debug.assert(index < self.count);
        const at = self.below(index);
        const items = self.overrides.items;
        const present = at < items.len and items[at].index == index;
        if (new_size == self.default) {
            if (present) _ = self.overrides.orderedRemove(at);
        } else if (present) {
            items[at].size = new_size;
        } else {
            try self.overrides.insert(gpa, at, .{ .index = index, .size = new_size, .after = 0 });
        }
        var sum: i64 = if (at == 0) 0 else self.overrides.items[at - 1].after;
        for (self.overrides.items[at..]) |*item| {
            sum += @as(i64, item.size) - self.default;
            item.after = sum;
        }
    }
};

pub const Rect = struct {
    x: f64,
    y: f64,
    w: f64,
    h: f64,

    pub fn contains(self: Rect, x: f64, y: f64) bool {
        return x >= self.x and x < self.x + self.w and y >= self.y and y < self.y + self.h;
    }
};

/// One row or column on screen.
pub const Span = struct { index: u32, start: f64, size: f64, frozen: bool };

pub const Selection = struct {
    pub const Kind = enum { cells, rows, columns, all };

    kind: Kind = .cells,
    /// The corner that stays put while the selection is dragged or extended.
    anchor: t.CellCoord = .{ .row = 0, .col = 0 },
    /// The corner that moves.
    cursor: t.CellCoord = .{ .row = 0, .col = 0 },
    /// Where typing lands. Always inside the rectangle.
    active: t.CellCoord = .{ .row = 0, .col = 0 },

    pub fn single(at: t.CellCoord) Selection {
        return .{ .anchor = at, .cursor = at, .active = at };
    }

    /// `anchor` stays the active cell, whichever way the rectangle was dragged.
    pub fn span(anchor: t.CellCoord, cursor: t.CellCoord) Selection {
        return .{ .anchor = anchor, .cursor = cursor, .active = anchor };
    }

    pub fn rows(from: u32, to: u32) Selection {
        return .{
            .kind = .rows,
            .anchor = .{ .row = from, .col = 0 },
            .cursor = .{ .row = to, .col = col_count - 1 },
            .active = .{ .row = from, .col = 0 },
        };
    }

    pub fn columns(from: u16, to: u16) Selection {
        return .{
            .kind = .columns,
            .anchor = .{ .row = 0, .col = from },
            .cursor = .{ .row = row_count - 1, .col = to },
            .active = .{ .row = 0, .col = from },
        };
    }

    pub fn all(active: t.CellCoord) Selection {
        return .{
            .kind = .all,
            .anchor = .{ .row = 0, .col = 0 },
            .cursor = .{ .row = row_count - 1, .col = col_count - 1 },
            .active = active,
        };
    }

    /// Ordered, so a backwards drag reads the same as a forwards one.
    pub fn range(self: Selection, sheet: t.SheetId) t.Range {
        return t.Range.init(sheet, self.anchor, self.cursor);
    }

    pub fn isSingle(self: Selection) bool {
        return self.anchor.row == self.cursor.row and self.anchor.col == self.cursor.col;
    }

    pub fn contains(self: Selection, at: t.CellCoord) bool {
        const r = self.range(.first);
        return at.row >= r.first.row and at.row <= r.last.row and at.col >= r.first.col and at.col <= r.last.col;
    }

    pub fn hasRow(self: Selection, row: u32) bool {
        return row >= @min(self.anchor.row, self.cursor.row) and row <= @max(self.anchor.row, self.cursor.row);
    }

    pub fn hasCol(self: Selection, col: u32) bool {
        return col >= @min(self.anchor.col, self.cursor.col) and col <= @max(self.anchor.col, self.cursor.col);
    }
};

pub const Hit = union(enum) {
    outside,
    corner,
    col_header: u16,
    row_header: u32,
    /// The divider at the right edge of this column.
    col_resize: u16,
    /// The divider at the bottom edge of this row.
    row_resize: u32,
    fill_handle,
    cell: t.CellCoord,
};

pub const Direction = enum { up, down, left, right };

/// Starts empty and usable as `.{}`. Only a resize allocates, with the
/// allocator the caller passes, and `deinit` must get that same allocator.
pub const Viewport = struct {
    metrics: Metrics = .{},
    sheet: t.SheetId = .first,
    cols: Axis = .{ .count = col_count, .default = (Metrics{}).col_width },
    rows: Axis = .{ .count = row_count, .default = (Metrics{}).row_height },
    width: f64 = 0,
    height: f64 = 0,
    /// How far the unfrozen cells have moved under the frozen ones.
    scroll_x: f64 = 0,
    scroll_y: f64 = 0,
    /// The first row and column that scroll, as they are on screen now.
    origin: t.CellCoord = .{ .row = 0, .col = 0 },
    frozen_rows: u32 = 0,
    frozen_cols: u16 = 0,
    selection: Selection = .{},
    /// The column a run of Tab presses set out from, and the cell the run has
    /// reached. The run is over as soon as the active cell is anywhere else.
    tab_run: ?struct { col: u16, at: t.CellCoord } = null,

    pub fn deinit(self: *Viewport, gpa: std.mem.Allocator) void {
        self.cols.deinit(gpa);
        self.rows.deinit(gpa);
    }

    // Layout

    fn headerW(self: *const Viewport) f64 {
        return @floatFromInt(self.metrics.header_width);
    }

    fn headerH(self: *const Viewport) f64 {
        return @floatFromInt(self.metrics.header_height);
    }

    fn frozenW(self: *const Viewport) f64 {
        return @floatFromInt(self.cols.offset(self.frozen_cols));
    }

    fn frozenH(self: *const Viewport) f64 {
        return @floatFromInt(self.rows.offset(self.frozen_rows));
    }

    /// The width left for cells that scroll.
    pub fn pageWidth(self: *const Viewport) f64 {
        return @max(0, self.width - self.headerW() - self.frozenW());
    }

    pub fn pageHeight(self: *const Viewport) f64 {
        return @max(0, self.height - self.headerH() - self.frozenH());
    }

    /// The length of everything that scrolls.
    pub fn contentWidth(self: *const Viewport) f64 {
        return @as(f64, @floatFromInt(self.cols.total())) - self.frozenW();
    }

    pub fn contentHeight(self: *const Viewport) f64 {
        return @as(f64, @floatFromInt(self.rows.total())) - self.frozenH();
    }

    pub fn maxScrollX(self: *const Viewport) f64 {
        return @max(0, self.contentWidth() - self.pageWidth());
    }

    pub fn maxScrollY(self: *const Viewport) f64 {
        return @max(0, self.contentHeight() - self.pageHeight());
    }

    pub fn setSize(self: *Viewport, width: f64, height: f64) void {
        self.width = @max(0, width);
        self.height = @max(0, height);
        self.scrollToPx(self.scroll_x, self.scroll_y);
    }

    /// Puts a cell at the top-left of the scrolling area, or as near as the end of the sheet allows.
    pub fn scrollTo(self: *Viewport, row: usize, col: usize) !void {
        const at = try t.CellCoord.init(row, col);
        const x = @as(f64, @floatFromInt(self.cols.offset(@max(at.col, self.frozen_cols)))) - self.frozenW();
        const y = @as(f64, @floatFromInt(self.rows.offset(@max(at.row, self.frozen_rows)))) - self.frozenH();
        self.scrollToPx(x, y);
    }

    /// Whole pixels only, so gridlines stay sharp. Out-of-range and non-finite values are held to the ends.
    pub fn scrollToPx(self: *Viewport, x: f64, y: f64) void {
        self.scroll_y = clampScroll(y, self.maxScrollY());
        // The rows decide the header's width, and that decides how far the columns can scroll.
        self.fitHeader();
        self.scroll_x = clampScroll(x, self.maxScrollX());
        self.origin = .{ .row = self.firstVisibleRow(), .col = self.firstVisibleCol() };
    }

    /// Makes the row header wide enough for the longest row number on screen.
    fn fitHeader(self: *Viewport) void {
        const bottom = self.rows.offset(self.frozen_rows) + @as(u64, @intFromFloat(self.scroll_y + self.pageHeight()));
        var number = self.rows.indexAt(bottom) + 1;
        var digits: u32 = 0;
        while (number > 0) : (number /= 10) digits += 1;
        self.metrics.header_width = @max(min_header_width, 18 + 8 * digits);
    }

    fn clampScroll(value: f64, max: f64) f64 {
        if (std.math.isNan(value)) return 0;
        return @round(std.math.clamp(value, 0, max));
    }

    pub fn scrollBy(self: *Viewport, dx: f64, dy: f64) void {
        self.scrollToPx(self.scroll_x + dx, self.scroll_y + dy);
    }

    pub fn colX(self: *const Viewport, col: u32) f64 {
        const at: f64 = @floatFromInt(self.cols.offset(col));
        return self.headerW() + if (col < self.frozen_cols) at else at - self.scroll_x;
    }

    pub fn rowY(self: *const Viewport, row: u32) f64 {
        const at: f64 = @floatFromInt(self.rows.offset(row));
        return self.headerH() + if (row < self.frozen_rows) at else at - self.scroll_y;
    }

    /// Where a cell sits, whether or not any of it is on screen.
    pub fn cellRect(self: *const Viewport, at: t.CellCoord) Rect {
        return .{
            .x = self.colX(at.col),
            .y = self.rowY(at.row),
            .w = @floatFromInt(self.cols.size(at.col)),
            .h = @floatFromInt(self.rows.size(at.row)),
        };
    }

    pub fn rangeRect(self: *const Viewport, range: t.Range) Rect {
        const first = self.cellRect(range.first);
        const last = self.cellRect(range.last);
        return .{ .x = first.x, .y = first.y, .w = last.x + last.w - first.x, .h = last.y + last.h - first.y };
    }

    /// The part of the widget where unfrozen cells show.
    pub fn pageRect(self: *const Viewport) Rect {
        return .{
            .x = self.headerW() + self.frozenW(),
            .y = self.headerH() + self.frozenH(),
            .w = self.pageWidth(),
            .h = self.pageHeight(),
        };
    }

    pub const Spans = struct {
        axis: *const Axis,
        frozen: u32,
        /// Screen position of offset zero for frozen and for scrolling entries.
        base: f64,
        scroll: f64,
        limit: f64,
        next_index: u32 = 0,
        scrolling: bool = false,

        pub fn next(self: *Spans) ?Span {
            if (!self.scrolling) {
                if (self.next_index < self.frozen) {
                    const index = self.next_index;
                    const start = self.base + @as(f64, @floatFromInt(self.axis.offset(index)));
                    if (start < self.limit) {
                        self.next_index += 1;
                        return .{ .index = index, .start = start, .size = @floatFromInt(self.axis.size(index)), .frozen = true };
                    }
                }
                self.scrolling = true;
                const edge = self.axis.offset(self.frozen);
                self.next_index = self.axis.indexAt(edge + @as(u64, @intFromFloat(self.scroll)));
            }
            if (self.next_index >= self.axis.count) return null;
            const index = self.next_index;
            const start = self.base + @as(f64, @floatFromInt(self.axis.offset(index))) - self.scroll;
            if (start >= self.limit) return null;
            self.next_index += 1;
            return .{ .index = index, .start = start, .size = @floatFromInt(self.axis.size(index)), .frozen = false };
        }
    };

    /// Frozen columns first, then every scrolling column with any part on screen.
    pub fn visibleCols(self: *const Viewport) Spans {
        return .{ .axis = &self.cols, .frozen = self.frozen_cols, .base = self.headerW(), .scroll = self.scroll_x, .limit = self.width };
    }

    pub fn visibleRows(self: *const Viewport) Spans {
        return .{ .axis = &self.rows, .frozen = self.frozen_rows, .base = self.headerH(), .scroll = self.scroll_y, .limit = self.height };
    }

    /// How many whole rows a Page Up or Page Down moves by.
    pub fn pageRows(self: *const Viewport) u32 {
        const top = self.rows.offset(self.frozen_rows) + @as(u64, @intFromFloat(self.scroll_y));
        const first = self.rows.indexAt(top);
        const last = self.rows.indexAt(top + @as(u64, @intFromFloat(self.pageHeight())));
        return @max(1, last - first);
    }

    // Hit testing

    fn colAt(self: *const Viewport, x: f64) ?u16 {
        const inner = x - self.headerW();
        if (inner < 0) return null;
        const px = if (inner < self.frozenW()) inner else inner + self.scroll_x;
        if (px >= @as(f64, @floatFromInt(self.cols.total()))) return null;
        return @intCast(self.cols.indexAt(@intFromFloat(px)));
    }

    fn rowAt(self: *const Viewport, y: f64) ?u32 {
        const inner = y - self.headerH();
        if (inner < 0) return null;
        const px = if (inner < self.frozenH()) inner else inner + self.scroll_y;
        if (px >= @as(f64, @floatFromInt(self.rows.total()))) return null;
        return self.rows.indexAt(@intFromFloat(px));
    }

    /// The cell nearest a point, for a drag that has left the cells.
    pub fn nearestCell(self: *const Viewport, x: f64, y: f64) t.CellCoord {
        const cx = std.math.clamp(x, self.headerW(), @max(self.headerW(), self.width - 1));
        const cy = std.math.clamp(y, self.headerH(), @max(self.headerH(), self.height - 1));
        return .{
            .row = self.rowAt(cy) orelse row_count - 1,
            .col = self.colAt(cx) orelse @intCast(col_count - 1),
        };
    }

    /// Where the fill handle is drawn: the bottom-right corner of a cell selection.
    pub fn fillHandle(self: *const Viewport) ?struct { x: f64, y: f64 } {
        if (self.selection.kind != .cells) return null;
        const range = self.selection.range(self.sheet);
        const rect = self.cellRect(range.last);
        const x = rect.x + rect.w;
        const y = rect.y + rect.h;
        const page = self.pageRect();
        if (range.last.col >= self.frozen_cols and (x <= page.x or x > self.width)) return null;
        if (range.last.row >= self.frozen_rows and (y <= page.y or y > self.height)) return null;
        return .{ .x = x, .y = y };
    }

    pub fn hit(self: *const Viewport, x: f64, y: f64) Hit {
        if (x < 0 or y < 0 or x >= self.width or y >= self.height) return .outside;
        const in_col_header = y < self.headerH();
        const in_row_header = x < self.headerW();
        if (in_col_header and in_row_header) return .corner;
        const grab = self.metrics.grab;
        if (in_col_header) {
            // The divider belongs to the column on its left, and wins over the header beside it.
            if (self.colAt(x - grab)) |left| {
                const rect = self.cellRect(.{ .row = 0, .col = left });
                if (@abs(x - (rect.x + rect.w)) <= grab) return .{ .col_resize = left };
            }
            if (self.colAt(x)) |col| return .{ .col_header = col };
            return .outside;
        }
        if (in_row_header) {
            if (self.rowAt(y - grab)) |above| {
                const rect = self.cellRect(.{ .row = above, .col = 0 });
                if (@abs(y - (rect.y + rect.h)) <= grab) return .{ .row_resize = above };
            }
            if (self.rowAt(y)) |row| return .{ .row_header = row };
            return .outside;
        }
        if (self.fillHandle()) |handle| {
            const reach = self.metrics.handle;
            if (@abs(x - handle.x) <= reach and @abs(y - handle.y) <= reach) return .fill_handle;
        }
        const col = self.colAt(x) orelse return .outside;
        const row = self.rowAt(y) orelse return .outside;
        return .{ .cell = .{ .row = row, .col = col } };
    }

    // Resizing

    pub fn clampSize(self: *const Viewport, size: f64) u32 {
        const lo: f64 = @floatFromInt(self.metrics.min_size);
        const hi: f64 = @floatFromInt(self.metrics.max_size);
        if (std.math.isNan(size)) return self.metrics.min_size;
        return @intFromFloat(@round(std.math.clamp(size, lo, hi)));
    }

    pub fn resizeCol(self: *Viewport, gpa: std.mem.Allocator, col: u16, size: f64) !void {
        try self.cols.resize(gpa, col, self.clampSize(size));
        self.scrollToPx(self.scroll_x, self.scroll_y);
    }

    pub fn resizeRow(self: *Viewport, gpa: std.mem.Allocator, row: u32, size: f64) !void {
        try self.rows.resize(gpa, row, self.clampSize(size));
        self.scrollToPx(self.scroll_x, self.scroll_y);
    }

    // Scrolling to a cell

    /// Scrolls the least distance that puts the whole cell on screen. A cell
    /// larger than the page shows its top-left corner.
    pub fn ensureVisible(self: *Viewport, at: t.CellCoord) void {
        var x = self.scroll_x;
        var y = self.scroll_y;
        if (at.row >= self.frozen_rows) {
            const start = @as(f64, @floatFromInt(self.rows.offset(at.row))) - self.frozenH();
            const end = start + @as(f64, @floatFromInt(self.rows.size(at.row)));
            if (end > y + self.pageHeight()) y = end - self.pageHeight();
            if (start < y) y = start;
        }
        // Rows first: a longer row number widens the header and narrows the page.
        self.scrollToPx(x, y);
        if (at.col >= self.frozen_cols) {
            const start = @as(f64, @floatFromInt(self.cols.offset(at.col))) - self.frozenW();
            const end = start + @as(f64, @floatFromInt(self.cols.size(at.col)));
            if (end > x + self.pageWidth()) x = end - self.pageWidth();
            if (start < x) x = start;
        }
        self.scrollToPx(x, y);
    }

    // Selection

    pub fn select(self: *Viewport, selection: Selection) void {
        self.selection = selection;
    }

    fn step(at: t.CellCoord, d_row: i64, d_col: i64) t.CellCoord {
        return .{
            .row = @intCast(std.math.clamp(@as(i64, at.row) + d_row, 0, row_count - 1)),
            .col = @intCast(std.math.clamp(@as(i64, at.col) + d_col, 0, col_count - 1)),
        };
    }

    /// Collapses the selection onto the active cell moved by this much, and shows it.
    pub fn moveActive(self: *Viewport, d_row: i64, d_col: i64) void {
        self.goTo(step(self.selection.active, d_row, d_col));
    }

    pub fn goTo(self: *Viewport, at: t.CellCoord) void {
        self.selection = .single(at);
        self.ensureVisible(at);
    }

    /// Moves the free corner. Whole rows only grow by rows, whole columns by columns.
    pub fn extend(self: *Viewport, d_row: i64, d_col: i64) void {
        const sel = &self.selection;
        const moved = switch (sel.kind) {
            .cells => step(sel.cursor, d_row, d_col),
            .rows => step(sel.cursor, d_row, 0),
            .columns => step(sel.cursor, 0, d_col),
            .all => return,
        };
        self.extendTo(moved);
    }

    pub fn extendTo(self: *Viewport, at: t.CellCoord) void {
        const sel = &self.selection;
        switch (sel.kind) {
            .cells => sel.cursor = at,
            .rows => sel.cursor.row = at.row,
            .columns => sel.cursor.col = at.col,
            .all => return,
        }
        var show = sel.cursor;
        // A whole row or column runs to the far edge. Follow only the axis that moved.
        if (sel.kind == .rows) show.col = self.firstVisibleCol();
        if (sel.kind == .columns) show.row = self.firstVisibleRow();
        self.ensureVisible(show);
    }

    fn firstVisibleCol(self: *const Viewport) u16 {
        return @intCast(self.cols.indexAt(self.cols.offset(self.frozen_cols) + @as(u64, @intFromFloat(self.scroll_x))));
    }

    fn firstVisibleRow(self: *const Viewport) u32 {
        return self.rows.indexAt(self.rows.offset(self.frozen_rows) + @as(u64, @intFromFloat(self.scroll_y)));
    }

    fn tabStart(self: *const Viewport) ?u16 {
        const run = self.tab_run orelse return null;
        if (!self.selection.isSingle() or !std.meta.eql(run.at, self.selection.active)) return null;
        return run.col;
    }

    /// Tab and Shift+Tab. Across single cells it remembers where the run began, for `enter`.
    pub fn tab(self: *Viewport, direction: Direction) void {
        const start = self.tabStart() orelse self.selection.active.col;
        self.advance(direction);
        self.tab_run = if (self.selection.isSingle()) .{ .col = start, .at = self.selection.active } else null;
    }

    /// Enter and Shift+Enter. After a run of tabs along a row, Enter lands on
    /// the next row in the column where the run began, ready for the next record.
    pub fn enter(self: *Viewport, direction: Direction) void {
        const start = self.tabStart();
        self.tab_run = null;
        if (start != null and direction == .down) {
            return self.goTo(.{ .row = @min(self.selection.active.row + 1, row_count - 1), .col = start.? });
        }
        self.advance(direction);
    }

    /// Enter and Tab: inside a multi-cell selection the active cell walks the
    /// rectangle and wraps; otherwise the selection moves one cell.
    pub fn advance(self: *Viewport, direction: Direction) void {
        const sel = &self.selection;
        if (sel.isSingle()) {
            switch (direction) {
                .up => self.moveActive(-1, 0),
                .down => self.moveActive(1, 0),
                .left => self.moveActive(0, -1),
                .right => self.moveActive(0, 1),
            }
            return;
        }
        const r = sel.range(self.sheet);
        var at = sel.active;
        switch (direction) {
            .down => if (at.row < r.last.row) {
                at.row += 1;
            } else {
                at.row = r.first.row;
                at.col = if (at.col < r.last.col) at.col + 1 else r.first.col;
            },
            .up => if (at.row > r.first.row) {
                at.row -= 1;
            } else {
                at.row = r.last.row;
                at.col = if (at.col > r.first.col) at.col - 1 else r.last.col;
            },
            .right => if (at.col < r.last.col) {
                at.col += 1;
            } else {
                at.col = r.first.col;
                at.row = if (at.row < r.last.row) at.row + 1 else r.first.row;
            },
            .left => if (at.col > r.first.col) {
                at.col -= 1;
            } else {
                at.col = r.last.col;
                at.row = if (at.row > r.first.row) at.row - 1 else r.last.row;
            },
        }
        sel.active = at;
        self.ensureVisible(at);
    }
};

// A1 notation

/// The longest label is "XFD".
pub const max_col_label = 3;
/// "XFD1000000" is the longest cell name.
pub const max_cell_label = max_col_label + 7;

pub fn colLabel(buf: *[max_col_label]u8, col: u32) []const u8 {
    std.debug.assert(col < col_count);
    var n = col + 1;
    var at: usize = buf.len;
    while (n > 0) {
        n -= 1;
        at -= 1;
        buf[at] = 'A' + @as(u8, @intCast(n % 26));
        n /= 26;
    }
    std.mem.copyForwards(u8, buf[0 .. buf.len - at], buf[at..]);
    return buf[0 .. buf.len - at];
}

pub fn cellLabel(buf: *[max_cell_label]u8, at: t.CellCoord) []const u8 {
    var letters: [max_col_label]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s}{d}", .{ colLabel(&letters, at.col), @as(u64, at.row) + 1 }) catch unreachable;
}

/// "A1" for one cell, "A1:B5" for a rectangle.
pub fn rangeLabel(buf: *[2 * max_cell_label + 1]u8, range: t.Range) []const u8 {
    var first: [max_cell_label]u8 = undefined;
    var last: [max_cell_label]u8 = undefined;
    if (range.count() == 1) return std.fmt.bufPrint(buf, "{s}", .{cellLabel(&first, range.first)}) catch unreachable;
    return std.fmt.bufPrint(buf, "{s}:{s}", .{ cellLabel(&first, range.first), cellLabel(&last, range.last) }) catch unreachable;
}

pub const ParseError = error{ InvalidReference, OutOfBounds };

/// One cell name, such as "B7", "b7" or "$B$7". Nothing may follow it.
pub fn parseCell(text: []const u8) ParseError!t.CellCoord {
    var rest = text;
    if (rest.len > 0 and rest[0] == '$') rest = rest[1..];
    var col: u64 = 0;
    var letters: usize = 0;
    while (letters < rest.len and std.ascii.isAlphabetic(rest[letters])) : (letters += 1) {
        if (letters == max_col_label) return error.OutOfBounds;
        col = col * 26 + (std.ascii.toUpper(rest[letters]) - 'A' + 1);
    }
    if (letters == 0) return error.InvalidReference;
    rest = rest[letters..];
    if (rest.len > 0 and rest[0] == '$') rest = rest[1..];
    if (rest.len == 0) return error.InvalidReference;
    var row: u64 = 0;
    for (rest) |ch| {
        if (!std.ascii.isDigit(ch)) return error.InvalidReference;
        row = row * 10 + (ch - '0');
        if (row > row_count) return error.OutOfBounds;
    }
    if (row == 0) return error.OutOfBounds;
    return t.CellCoord.init(row - 1, col - 1);
}

pub const Target = struct { from: t.CellCoord, to: t.CellCoord };

/// What a go-to box accepts: a cell or "first:last", with spaces around either ignored.
pub fn parseTarget(text: []const u8) ParseError!Target {
    const trimmed = std.mem.trim(u8, text, " \t");
    if (std.mem.indexOfScalar(u8, trimmed, ':')) |colon| {
        return .{
            .from = try parseCell(std.mem.trim(u8, trimmed[0..colon], " \t")),
            .to = try parseCell(std.mem.trim(u8, trimmed[colon + 1 ..], " \t")),
        };
    }
    const at = try parseCell(trimmed);
    return .{ .from = at, .to = at };
}
