//! Owns the versioned `.zksheet` file format, which changes when a workbook feature must survive save and reopen.
//!
//! All integers are little-endian. The header is the magic, u32 version, u64
//! body length, and the CRC-32 of those fields and the body. The body is:
//! - u32 active sheet, u32 sheet count, then each sheet's ID, name and view.
//! - For each sheet again, a u64 cell count and its cells in row, column order.
//!
//! Sheets come first because loading a formula resolves the names it mentions.
//! One workbook has one encoding. Any change to these bytes needs a new version.
const std = @import("std");
const g = @import("reactive_graph");
const t = @import("../types.zig");
const reduce = @import("../formula/reduce.zig");
const Grid = @import("../model/grid.zig").Grid;

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const format_version: u32 = 1;
/// The non-ASCII byte and mixed line endings expose a file mangled as text.
pub const magic = "\x89ZKS\r\n\x1a\n";
pub const header_len = magic.len + 4 + 8 + 4;
/// Finding a sheet by name is linear, so a hostile file could otherwise stall loading.
pub const max_sheets = 10_000;

/// A row or column whose size differs from the default.
pub const Size = struct { index: u32, size: u16 };

pub const Selection = struct {
    kind: enum { cells, rows, columns, all } = .cells,
    anchor: t.CellCoord = .{ .row = 0, .col = 0 },
    cursor: t.CellCoord = .{ .row = 0, .col = 0 },
    /// Inside the rectangle spanned by the other two corners.
    active: t.CellCoord = .{ .row = 0, .col = 0 },
};

pub const SheetView = struct {
    sheet: t.SheetId,
    /// Both lists ascend by index. Sizes are nonzero pixels.
    column_widths: []const Size = &.{},
    row_heights: []const Size = &.{},
    frozen_rows: u32 = 0,
    frozen_cols: u16 = 0,
    selection: Selection = .{},
    /// Finite, nonnegative pixels. The window clamps them to its own size.
    scroll_x: f64 = 0,
    scroll_y: f64 = 0,
};

pub const View = struct {
    active_sheet: t.SheetId = .first,
    /// Ascends by sheet. A sheet without an entry opens with the defaults.
    sheets: []const SheetView = &.{},
};

/// The caller owns the grid. The view borrows the arena passed to the load.
pub const Opened = struct { grid: Grid, view: View };

/// Writes the workbook over `path`, or leaves the file there as it was.
pub fn save(io: Io, dir: Io.Dir, path: []const u8, grid: *const Grid, view: View) !void {
    const gpa = grid.owner.rt.allocator;
    const bytes = try encode(gpa, grid, view);
    defer gpa.free(bytes);
    try saveFileAtomic(io, dir, path, bytes);
}

/// Builds a separate grid under `owner`, so a refused file changes nothing
/// that is open. Replace the open grid only after this succeeds.
pub fn load(arena: Allocator, io: Io, dir: Io.Dir, path: []const u8, owner: g.Owner, limits: t.WorkbookLimits) !Opened {
    const gpa = owner.rt.allocator;
    // The reader refuses a file that reaches its limit.
    const bytes = dir.readFileAlloc(io, path, gpa, .limited(limits.max_import_bytes +| 1)) catch |err| return switch (err) {
        error.StreamTooLong => error.ImportLimit,
        else => |e| e,
    };
    defer gpa.free(bytes);
    return decode(arena, bytes, owner, limits);
}

/// Replaces the contents of `path` in one step. On any error the old file is
/// untouched and removal of the temporary file beside it is attempted.
///
/// The new contents reach the disk before the rename, but the directory is not
/// synced. A power loss soon after success can therefore undo the rename,
/// leaving the old file, or no file if there was none.
///
/// A link to a file stays a link. One that cannot be followed is refused with
/// `UnresolvedLink`. An existing file keeps its permissions.
pub fn saveFileAtomic(io: Io, dir: Io.Dir, path: []const u8, bytes: []const u8) !void {
    var buffer: [Io.Dir.max_path_bytes]u8 = undefined;
    const target = if (dir.realPathFile(io, path, &buffer)) |len| buffer[0..len] else |err| switch (err) {
        error.FileNotFound, error.OperationUnsupported => unresolved: {
            // Renaming over a link would replace the link itself.
            if (dir.statFile(io, path, .{ .follow_symlinks = false })) |stat| {
                if (stat.kind == .sym_link) return error.UnresolvedLink;
            } else |e| if (e != error.FileNotFound) return e;
            break :unresolved path;
        },
        else => |e| return e,
    };
    const existing: ?Io.File.Stat = dir.statFile(io, target, .{}) catch |err| switch (err) {
        error.FileNotFound => null,
        else => |e| return e,
    };
    if (existing) |stat| {
        if (stat.kind != .file) return error.NotRegularFile;
        // Renaming over a read-only file would succeed.
        try dir.access(io, target, .{ .write = true });
    }

    var file = try dir.createFileAtomic(io, target, .{ .replace = true });
    defer file.deinit(io);
    if (existing) |stat| try file.file.setPermissions(io, stat.permissions);
    try file.file.writeStreamingAll(io, bytes);
    try file.file.sync(io);
    try file.replace(io);
}

// A value's position in its table is its byte in the file. Only append to
// these. The enums in types.zig can be reordered freely.
const Alignment = @FieldType(t.Style, "alignment");
const SelectionKind = @FieldType(Selection, "kind");
const number_formats = [_]t.NumberFormat{ .general, .decimal, .thousands, .currency, .percent, .date, .time };
const alignments = [_]Alignment{ .automatic, .left, .center, .right };
const error_codes = [_]t.ErrorCode{ .div_zero, .value, .ref, .name, .na, .num, .cycle };
const selection_kinds = [_]SelectionKind{ .cells, .rows, .columns, .all };

const Tag = enum(u7) { blank, number, text, boolean, date, err, formula };
const CellHead = packed struct(u8) { tag: u7, formatted: bool };
const Flags = packed struct(u8) {
    bold: bool,
    italic: bool,
    underline: bool,
    wrap: bool,
    decimals: bool,
    currency: bool,
    text_rgb: bool,
    fill_rgb: bool,
};
const Borders = packed struct(u8) { top: bool, right: bool, bottom: bool, left: bool, unused: u4 = 0 };

comptime {
    // A new member must reach this file, not vanish on save.
    for (.{
        .{ t.NumberFormat, number_formats.len }, .{ Alignment, alignments.len },
        .{ t.ErrorCode, error_codes.len },       .{ SelectionKind, selection_kinds.len },
        .{ t.Value, 6 },                         .{ t.CellContent, 2 },
        .{ t.Cell, 2 },                          .{ t.Format, 4 },
        .{ t.Style, 8 },                         .{ @FieldType(t.Style, "borders"), 4 },
    }) |known| if (std.meta.fieldNames(known[0]).len != known[1])
        @compileError("the .zksheet format does not cover all of " ++ @typeName(known[0]));
}

/// Refuses whatever `decode` would refuse, so a saved file can be opened
/// again under the grid's own limits. The caller owns the bytes.
pub fn encode(gpa: Allocator, grid: *const Grid, view: View) ![]u8 {
    const sheets = grid.sheets();
    if (sheets.len > max_sheets) return error.SheetLimit;
    try checkView(view, sheets.len);

    var out: Encoder = .{ .gpa = gpa };
    defer out.bytes.deinit(gpa);
    try out.bytes.appendNTimes(gpa, 0, header_len);
    try out.int(u32, @backingInt(view.active_sheet));
    try out.int(u32, @intCast(sheets.len));
    var views = view.sheets;
    for (sheets) |sheet| {
        try out.int(u32, @backingInt(sheet.id));
        try out.text(sheet.name);
        const viewed = views.len != 0 and views[0].sheet == sheet.id;
        try out.int(u8, @intFromBool(viewed));
        if (viewed) {
            try out.sheetView(views[0]);
            views = views[1..];
        }
    }

    const addresses = try gpa.dupe(t.Address, grid.populatedAddresses());
    defer gpa.free(addresses);
    std.mem.sortUnstable(t.Address, addresses, {}, before);
    var rest: []const t.Address = addresses;
    for (sheets) |sheet| {
        const count = if (grid.sheetExtent(sheet.id)) |extent| extent.count else 0;
        try out.int(u64, count);
        for (rest[0..count]) |at| try out.cell(at.cell, try grid.read(at), grid.sheetBindings(at));
        rest = rest[count..];
    }
    std.debug.assert(rest.len == 0);

    if (out.bytes.items.len > grid.limits.max_import_bytes) return error.ImportLimit;
    const header = out.bytes.items[0..header_len];
    header[0..magic.len].* = magic.*;
    std.mem.writeInt(u32, header[8..12], format_version, .little);
    std.mem.writeInt(u64, header[12..20], out.bytes.items.len - header_len, .little);
    std.mem.writeInt(u32, header[20..24], checksum(out.bytes.items), .little);
    return out.bytes.toOwnedSlice(gpa);
}

fn before(_: void, a: t.Address, b: t.Address) bool {
    if (a.sheet != b.sheet) return @backingInt(a.sheet) < @backingInt(b.sheet);
    return position(a.cell) < position(b.cell);
}

fn position(at: t.CellCoord) u64 {
    return @as(u64, at.row) << 16 | at.col;
}

/// Covers every byte except the checksum itself.
fn checksum(file: []const u8) u32 {
    var crc: std.hash.Crc32 = .init();
    crc.update(file[0 .. header_len - 4]);
    crc.update(file[header_len..]);
    return crc.final();
}

const Encoder = struct {
    gpa: Allocator,
    bytes: std.ArrayList(u8) = .empty,

    fn int(self: *Encoder, comptime T: type, value: T) !void {
        std.mem.writeInt(T, try self.bytes.addManyAsArray(self.gpa, @divExact(@bitSizeOf(T), 8)), value, .little);
    }

    fn text(self: *Encoder, value: []const u8) !void {
        if (!std.unicode.utf8ValidateSlice(value)) return error.InvalidUtf8;
        try self.int(u32, std.math.cast(u32, value.len) orelse return error.CellLimit);
        try self.bytes.appendSlice(self.gpa, value);
    }

    fn member(self: *Encoder, comptime table: anytype, value: @TypeOf(table[0])) !void {
        const index = std.mem.indexOfScalar(@TypeOf(value), &table, value).?;
        try self.int(u8, @intCast(index));
    }

    fn coord(self: *Encoder, at: t.CellCoord) !void {
        _ = try t.CellCoord.init(at.row, at.col);
        try self.int(u32, at.row);
        try self.int(u16, at.col);
    }

    fn sheetView(self: *Encoder, view: SheetView) !void {
        for ([_][]const Size{ view.column_widths, view.row_heights }) |sizes| {
            try self.int(u32, @intCast(sizes.len));
            for (sizes) |size| {
                try self.int(u32, size.index);
                try self.int(u16, size.size);
            }
        }
        try self.int(u32, view.frozen_rows);
        try self.int(u16, view.frozen_cols);
        try self.member(selection_kinds, view.selection.kind);
        try self.coord(view.selection.anchor);
        try self.coord(view.selection.cursor);
        try self.coord(view.selection.active);
        try self.int(u64, @bitCast(view.scroll_x));
        try self.int(u64, @bitCast(view.scroll_y));
    }

    fn cell(self: *Encoder, at: t.CellCoord, value: t.Cell, bindings: []const t.SheetId) !void {
        const tag: Tag = switch (value.content) {
            .formula => .formula,
            .literal => |literal| switch (literal) {
                .blank => .blank,
                .number => .number,
                .text => .text,
                .boolean => .boolean,
                .date => .date,
                .err => .err,
            },
        };
        const formatted = !std.meta.eql(value.format, t.Format{});
        try self.coord(at);
        try self.int(u8, @bitCast(CellHead{ .tag = @backingInt(tag), .formatted = formatted }));
        if (formatted) try self.format(value.format);
        switch (value.content) {
            .formula => |source| {
                try self.text(source);
                // The sheets this formula was entered against. After a rename
                // its text alone would point at a missing or different sheet.
                try self.int(u32, @intCast(bindings.len));
                for (bindings) |id| try self.int(u32, @backingInt(id));
            },
            .literal => |literal| switch (literal) {
                .blank => {},
                .number => |number| try self.int(u64, @bitCast(number)),
                .text => |bytes| try self.text(bytes),
                .boolean => |boolean| try self.int(u8, @intFromBool(boolean)),
                .date => |date| {
                    if (!validDate(date)) return error.InvalidDate;
                    try self.int(i32, date.year);
                    try self.int(u8, date.month);
                    try self.int(u8, date.day);
                },
                .err => |err| {
                    try self.member(error_codes, err.code);
                    try self.int(u8, @intFromBool(err.origin != null));
                    if (err.origin) |origin| {
                        try self.int(u32, @backingInt(origin.sheet));
                        try self.coord(origin.cell);
                    }
                },
            },
        }
    }

    fn format(self: *Encoder, value: t.Format) !void {
        const style = value.style;
        try self.member(number_formats, value.number);
        try self.member(alignments, style.alignment);
        try self.int(u8, @bitCast(Borders{
            .top = style.borders.top,
            .right = style.borders.right,
            .bottom = style.borders.bottom,
            .left = style.borders.left,
        }));
        try self.int(u8, @bitCast(Flags{
            .bold = style.bold,
            .italic = style.italic,
            .underline = style.underline,
            .wrap = style.wrap,
            .decimals = value.decimals != null,
            .currency = value.currency != null,
            .text_rgb = style.text_rgb != null,
            .fill_rgb = style.fill_rgb != null,
        }));
        if (value.decimals) |decimals| try self.int(u8, decimals);
        if (value.currency) |code| {
            if (!std.unicode.utf8ValidateSlice(&code)) return error.InvalidUtf8;
            try self.bytes.appendSlice(self.gpa, &code);
        }
        if (style.text_rgb) |rgb| try self.int(u24, rgb);
        if (style.fill_rgb) |rgb| try self.int(u24, rgb);
    }
};

/// A date the formula language can hold, in years 1 to 9999.
fn validDate(date: reduce.Date) bool {
    const real = reduce.dateFromSerial(reduce.serialFromDate(date)) orelse return false;
    return std.meta.eql(real, date);
}

fn checkView(view: View, sheet_count: usize) !void {
    const active = @backingInt(view.active_sheet);
    if (active == 0 or active > sheet_count) return error.InvalidView;
    var last: u32 = 0;
    for (view.sheets) |sheet| {
        const id = @backingInt(sheet.sheet);
        if (id <= last or id > sheet_count) return error.InvalidView;
        last = id;
        try checkSizes(sheet.column_widths, t.WorkbookLimits.columns);
        try checkSizes(sheet.row_heights, t.WorkbookLimits.rows);
        if (sheet.frozen_rows >= t.WorkbookLimits.rows or sheet.frozen_cols >= t.WorkbookLimits.columns) return error.InvalidView;
        const corners = sheet.selection;
        for ([_]t.CellCoord{ corners.anchor, corners.cursor, corners.active }) |at| _ = try t.CellCoord.init(at.row, at.col);
        const range: t.Range = .init(sheet.sheet, corners.anchor, corners.cursor);
        if (corners.active.row < range.first.row or corners.active.row > range.last.row or
            corners.active.col < range.first.col or corners.active.col > range.last.col) return error.InvalidView;
        for ([_]f64{ sheet.scroll_x, sheet.scroll_y }) |scroll| {
            if (!std.math.isFinite(scroll) or scroll < 0) return error.InvalidView;
        }
    }
}

fn checkSizes(sizes: []const Size, count: u32) !void {
    for (sizes, 0..) |size, i| {
        if (size.size == 0 or size.index >= count) return error.InvalidView;
        if (i != 0 and size.index <= sizes[i - 1].index) return error.InvalidView;
    }
}

/// Refuses a file for these reasons, checked in this order:
/// - `ImportLimit`: larger than `max_import_bytes`.
/// - `NotWorkbook`, `UnsupportedVersion`: another kind of file, or a newer one.
/// - `Truncated`, `ChecksumMismatch`: incomplete or damaged.
/// - Limit, bounds, sheet name and view errors, or `Malformed` for anything
///   else this version does not write.
pub fn decode(arena: Allocator, bytes: []const u8, owner: g.Owner, limits: t.WorkbookLimits) !Opened {
    if (bytes.len > limits.max_import_bytes) return error.ImportLimit;
    var in: Decoder = .{ .rest = try openBody(bytes) };

    var grid = try Grid.init(owner, limits);
    errdefer grid.deinit();
    const active: t.SheetId = @fromBackingInt(try in.int(u32));
    const sheet_count = try in.int(u32);
    if (sheet_count == 0) return error.Malformed;
    if (sheet_count > max_sheets) return error.SheetLimit;
    var views: std.ArrayList(SheetView) = .empty;
    for (1..sheet_count + 1) |n| {
        // Grid numbers sheets from 1 without gaps.
        const id = try in.int(u32);
        if (id != n) return error.Malformed;
        const name = try in.text();
        if (n == 1) try grid.renameSheet(.first, name) else _ = try grid.addSheetNamed(name);
        if (try in.boolean()) try views.append(arena, try in.sheetView(arena, @fromBackingInt(id)));
    }
    const view: View = .{ .active_sheet = active, .sheets = views.items };
    try checkView(view, sheet_count);

    var batch: Batch = .{ .grid = &grid };
    var cells_left = limits.max_cells;
    for (1..sheet_count + 1) |n| {
        const count = try in.int(u64);
        if (count > cells_left) return error.CellLimit;
        cells_left -= @intCast(count);
        var last: ?u64 = null;
        for (0..@intCast(count)) |_| {
            const at = try in.coord();
            if (last) |previous| if (position(at) <= previous) return error.Malformed;
            last = position(at);
            const cell, const bindings = try in.cell();
            try batch.add(.{ .sheet = @fromBackingInt(@intCast(n)), .cell = at }, cell, bindings);
        }
    }
    if (in.rest.len != 0) return error.Malformed;
    try batch.flush();
    return .{ .grid = grid, .view = view };
}

fn openBody(bytes: []const u8) ![]const u8 {
    const shared = @min(bytes.len, magic.len);
    if (!std.mem.eql(u8, bytes[0..shared], magic[0..shared])) return error.NotWorkbook;
    if (bytes.len < magic.len + 4) return error.Truncated;
    // A later version may change everything after its number.
    if (std.mem.readInt(u32, bytes[8..12], .little) != format_version) return error.UnsupportedVersion;
    if (bytes.len < header_len) return error.Truncated;
    const body = bytes[header_len..];
    const body_len = std.mem.readInt(u64, bytes[12..20], .little);
    if (body.len < body_len) return error.Truncated;
    if (checksum(bytes) != std.mem.readInt(u32, bytes[20..24], .little)) return error.ChecksumMismatch;
    if (body.len != body_len) return error.Malformed;
    return body;
}

/// Applies cells in small groups, so memory follows the cells actually read
/// and not a count that the file claims.
const Batch = struct {
    grid: *Grid,
    changes: [256]t.EditDelta.Change = undefined,
    /// The raw little-endian IDs saved with each formula.
    bindings: [256][]const u8 = undefined,
    len: usize = 0,

    fn add(self: *Batch, at: t.Address, cell: t.Cell, bindings: []const u8) !void {
        self.changes[self.len] = .{ .address = at, .before = .{}, .after = cell };
        self.bindings[self.len] = bindings;
        self.len += 1;
        if (self.len == self.changes.len) try self.flush();
    }

    fn flush(self: *Batch) !void {
        const changes = self.changes[0..self.len];
        try self.grid.apply(changes);
        for (changes, self.bindings[0..self.len]) |change, bindings| try self.rebind(change.address, bindings);
        self.len = 0;
    }

    /// Entering the formula bound each name to the sheet that has it now.
    /// Put back the sheets it meant when the workbook was saved.
    fn rebind(self: *Batch, at: t.Address, saved: []const u8) !void {
        const current = self.grid.sheetBindings(at);
        if (saved.len != current.len * 4) return error.Malformed;
        if (current.len == 0) return;
        const allocator = self.grid.owner.rt.allocator;
        const ids = try allocator.alloc(t.SheetId, current.len);
        errdefer allocator.free(ids);
        for (ids, 0..) |*id, i| {
            const raw = std.mem.readInt(u32, saved[i * 4 ..][0..4], .little);
            // Zero is a name that was missing when the formula was entered.
            if (raw > self.grid.sheets().len) return error.Malformed;
            id.* = @fromBackingInt(raw);
        }
        self.grid.bindings.getPtr(at).?.* = ids;
        allocator.free(current);
    }
};

const Decoder = struct {
    rest: []const u8,

    fn take(self: *Decoder, len: usize) ![]const u8 {
        if (len > self.rest.len) return error.Malformed;
        defer self.rest = self.rest[len..];
        return self.rest[0..len];
    }

    fn int(self: *Decoder, comptime T: type) !T {
        const len = @divExact(@bitSizeOf(T), 8);
        return std.mem.readInt(T, (try self.take(len))[0..len], .little);
    }

    fn boolean(self: *Decoder) !bool {
        return switch (try self.int(u8)) {
            0 => false,
            1 => true,
            else => error.Malformed,
        };
    }

    fn text(self: *Decoder) ![]const u8 {
        const bytes = try self.take(try self.int(u32));
        if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
        return bytes;
    }

    fn member(self: *Decoder, comptime table: anytype) !@TypeOf(table[0]) {
        const index = try self.int(u8);
        return if (index < table.len) table[index] else error.Malformed;
    }

    fn coord(self: *Decoder) !t.CellCoord {
        const row = try self.int(u32);
        return t.CellCoord.init(row, try self.int(u16));
    }

    fn sizes(self: *Decoder, arena: Allocator) ![]const Size {
        const count = try self.int(u32);
        // Check the claim before allocating for it.
        if (count > self.rest.len / 6) return error.Malformed;
        const list = try arena.alloc(Size, count);
        for (list) |*size| size.* = .{ .index = try self.int(u32), .size = try self.int(u16) };
        return list;
    }

    fn sheetView(self: *Decoder, arena: Allocator, id: t.SheetId) !SheetView {
        // Fields are read in the order they are written.
        return .{
            .sheet = id,
            .column_widths = try self.sizes(arena),
            .row_heights = try self.sizes(arena),
            .frozen_rows = try self.int(u32),
            .frozen_cols = try self.int(u16),
            .selection = .{
                .kind = try self.member(selection_kinds),
                .anchor = try self.coord(),
                .cursor = try self.coord(),
                .active = try self.coord(),
            },
            .scroll_x = @bitCast(try self.int(u64)),
            .scroll_y = @bitCast(try self.int(u64)),
        };
    }

    /// Text and bindings borrow the file.
    fn cell(self: *Decoder) !struct { t.Cell, []const u8 } {
        const head: CellHead = @bitCast(try self.int(u8));
        const tag = std.enums.fromInt(Tag, head.tag) orelse return error.Malformed;
        const format_: t.Format = if (head.formatted) try self.format() else .{};
        var bindings: []const u8 = "";
        const content: t.CellContent = switch (tag) {
            .formula => formula: {
                const source = try self.text();
                const count = try self.int(u32);
                if (count > self.rest.len / 4) return error.Malformed;
                bindings = try self.take(@as(usize, count) * 4);
                break :formula .{ .formula = source };
            },
            .blank => blank: {
                // Grid does not store these.
                if (!head.formatted) return error.Malformed;
                break :blank .{ .literal = .blank };
            },
            .number => .{ .literal = .{ .number = @bitCast(try self.int(u64)) } },
            .text => .{ .literal = .{ .text = try self.text() } },
            .boolean => .{ .literal = .{ .boolean = try self.boolean() } },
            .date => date: {
                const date: reduce.Date = .{ .year = try self.int(i32), .month = try self.int(u8), .day = try self.int(u8) };
                if (!validDate(date)) return error.InvalidDate;
                break :date .{ .literal = .{ .date = date } };
            },
            .err => err: {
                const code = try self.member(error_codes);
                const origin: ?t.Address = if (try self.boolean())
                    .{ .sheet = @fromBackingInt(try self.int(u32)), .cell = try self.coord() }
                else
                    null;
                break :err .{ .literal = .{ .err = .{ .code = code, .origin = origin } } };
            },
        };
        return .{ .{ .content = content, .format = format_ }, bindings };
    }

    fn format(self: *Decoder) !t.Format {
        const number = try self.member(number_formats);
        const alignment = try self.member(alignments);
        const borders: Borders = @bitCast(try self.int(u8));
        if (borders.unused != 0) return error.Malformed;
        const flags: Flags = @bitCast(try self.int(u8));
        const decimals: ?u8 = if (flags.decimals) try self.int(u8) else null;
        const currency: ?[3]u8 = if (flags.currency) (try self.take(3))[0..3].* else null;
        if (currency) |code| if (!std.unicode.utf8ValidateSlice(&code)) return error.InvalidUtf8;
        const value: t.Format = .{
            .number = number,
            .decimals = decimals,
            .currency = currency,
            .style = .{
                .bold = flags.bold,
                .italic = flags.italic,
                .underline = flags.underline,
                .text_rgb = if (flags.text_rgb) try self.int(u24) else null,
                .fill_rgb = if (flags.fill_rgb) try self.int(u24) else null,
                .alignment = alignment,
                .wrap = flags.wrap,
                .borders = .{ .top = borders.top, .right = borders.right, .bottom = borders.bottom, .left = borders.left },
            },
        };
        // The flag bit already says when a cell has the default format.
        if (std.meta.eql(value, t.Format{})) return error.Malformed;
        return value;
    }
};
