//! Owns the work behind the File menu, which changes when a workbook or CSV has to be read, written, previewed or explained.
//!
//! The jobs run on pool threads and see only their own input. The rest runs
//! on the UI thread. Nothing here changes the open workbook: the view does
//! that, once a file has proved good.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const t = @import("../types.zig");
const csv = @import("../io/csv.zig");
const workbook = @import("../io/workbook.zig");
const Grid = @import("../model/grid.zig").Grid;
const Engine = @import("../recalc/engine.zig").Engine;
const ed = @import("editor.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const workbook_extension = ".zksheet";

/// The most fields one export writes, blank ones included. A single cell in
/// the sheet's far corner would otherwise ask for sixteen billion.
const max_export_fields = 20_000_000;

// Names and reasons

/// The file's own name, short enough for a notice. Never bytes that are not text.
pub fn shownName(path: []const u8) []const u8 {
    const name = std.fs.path.basename(path);
    if (name.len == 0 or !std.unicode.utf8ValidateSlice(name)) return "the file";
    return ed.prefix(name, 60);
}

pub fn hasExtension(path: []const u8, extension: []const u8) bool {
    return std.ascii.eqlIgnoreCase(std.fs.path.extension(path), extension);
}

/// True for the names of files that are imported rather than opened.
pub fn isDelimitedText(path: []const u8) bool {
    for ([_][]const u8{ ".csv", ".tsv", ".tab", ".txt" }) |extension| if (hasExtension(path, extension)) return true;
    return false;
}

/// Says in plain words what went wrong with a file.
pub fn problem(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "there is no such file or folder",
        error.AccessDenied, error.PermissionDenied => "permission was denied",
        error.ReadOnlyFileSystem => "the disk is read-only",
        error.NoSpaceLeft, error.DiskQuota => "the disk is full",
        error.InputOutput => "the disk reported an error",
        error.NameTooLong => "its name is too long",
        error.IsDir, error.NotRegularFile => "it is not an ordinary file",
        error.UnresolvedLink => "it is a link that leads nowhere",
        error.OutOfMemory => "there is not enough memory",
        error.ImportLimit => "it is too large",
        error.CellLimit => "it holds more than a workbook can",
        error.SheetLimit => "it has too many sheets",
        error.OutOfBounds => "it runs off the edge of the sheet",
        error.TooLarge => "the filled cells are too far apart",
        error.NothingToExport => "this sheet is empty",
        error.NotWorkbook => "it is not a Z-Kit Sheets workbook",
        error.UnsupportedVersion => "a newer version of Z-Kit Sheets made it",
        error.Truncated => "part of the file is missing",
        error.ChecksumMismatch => "the file is damaged",
        error.InvalidUtf8 => "it holds bytes that are not UTF-8 text",
        error.MalformedQuote => "a quoted field is not written correctly",
        error.InvalidLineEnding => "a line ends in a lone carriage return",
        error.InvalidSheetName, error.DuplicateSheetName, error.InvalidView, error.InvalidDate, error.Malformed => "its contents do not make sense",
        else => "an unexpected error",
    };
}

// Jobs

fn readWhole(io: Io, gpa: Allocator, path: []const u8, limit: usize) ![]u8 {
    const cwd = Io.Dir.cwd();
    // Reading a pipe or a device could wait for ever.
    if ((try cwd.statFile(io, path, .{})).kind != .file) return error.NotRegularFile;
    // The reader refuses a file that reaches its limit.
    return cwd.readFileAlloc(io, path, gpa, .limited(limit +| 1)) catch |err| switch (err) {
        error.StreamTooLong => error.ImportLimit,
        else => |e| e,
    };
}

/// As `readWhole`, but a file past the limit gives its first `limit + 1`
/// bytes: enough to say where it passes, however large it is.
fn readBounded(io: Io, gpa: Allocator, path: []const u8, limit: usize) ![]u8 {
    return readWhole(io, gpa, path, limit) catch |err| {
        if (err != error.ImportLimit) return err;
        var file = try Io.Dir.cwd().openFile(io, path, .{});
        defer file.close(io);
        const start = try gpa.alloc(u8, limit + 1);
        errdefer gpa.free(start);
        // Shortened since it was found too large. It is not the file we looked at.
        if (try file.readPositionalAll(io, start, 0) != start.len) return error.ImportLimit;
        return start;
    };
}

pub const Bytes = struct {
    gpa: Allocator,
    items: []u8,

    pub fn deinit(self: *Bytes) void {
        self.gpa.free(self.items);
    }
};

pub const Read = struct {
    gpa: Allocator,
    path: []u8,
    limit: usize,

    pub fn init(gpa: Allocator, path: []const u8, limit: usize) !Read {
        return .{ .gpa = gpa, .path = try gpa.dupe(u8, path), .limit = limit };
    }

    pub fn deinit(self: *Read) void {
        self.gpa.free(self.path);
    }

    pub fn run(ctl: g.Control, self: *const Read) anyerror!Bytes {
        return .{ .gpa = ctl.gpa, .items = try readWhole(ctl.io, ctl.gpa, self.path, self.limit) };
    }
};

/// Puts finished bytes in place of a file in one step, or leaves it as it was.
pub const Write = struct {
    gpa: Allocator,
    path: []u8,
    bytes: []u8,

    /// Takes `bytes`, on failure too.
    pub fn init(gpa: Allocator, path: []const u8, bytes: []u8) !Write {
        errdefer gpa.free(bytes);
        return .{ .gpa = gpa, .path = try gpa.dupe(u8, path), .bytes = bytes };
    }

    pub fn deinit(self: *Write) void {
        self.gpa.free(self.path);
        self.gpa.free(self.bytes);
    }

    pub fn run(ctl: g.Control, self: *const Write) anyerror!void {
        try workbook.saveFileAtomic(ctl.io, Io.Dir.cwd(), self.path, self.bytes);
    }
};

/// The bytes of a file being imported. A preview that is still being read
/// again and the one on screen hold the same bytes, on different threads.
pub const Source = struct {
    shared: *Shared,

    const Shared = struct { refs: std.atomic.Value(usize), gpa: Allocator, bytes: []u8 };

    fn read(io: Io, gpa: Allocator, path: []const u8, limit: usize) !Source {
        const bytes = try readBounded(io, gpa, path, limit);
        errdefer gpa.free(bytes);
        const shared = try gpa.create(Shared);
        shared.* = .{ .refs = .init(1), .gpa = gpa, .bytes = bytes };
        return .{ .shared = shared };
    }

    fn hold(self: Source) Source {
        _ = self.shared.refs.fetchAdd(1, .monotonic);
        return self;
    }

    fn deinit(self: *Source) void {
        const shared = self.shared;
        if (shared.refs.fetchSub(1, .acq_rel) != 1) return;
        shared.gpa.free(shared.bytes);
        shared.gpa.destroy(shared);
    }
};

/// A file read as a table under one choice of options, or the reason it could not be.
pub const Parsed = struct {
    source: Source,
    arena: std.heap.ArenaAllocator,
    options: csv.Options,
    /// Rows and text live in the arena.
    table: csv.Table = &.{},
    width: usize = 0,
    failure: ?anyerror = null,
    where: ?csv.Diagnostic = null,

    pub fn deinit(self: *Parsed) void {
        self.arena.deinit();
        self.source.deinit();
    }
};

/// Reads a file, or reads bytes already here again with other options.
pub const Parse = struct {
    gpa: Allocator,
    path: []u8,
    source: ?Source = null,
    /// Null means whatever the file itself suggests.
    options: ?csv.Options = null,
    limits: t.WorkbookLimits,

    pub fn first(gpa: Allocator, path: []const u8, limits: t.WorkbookLimits) !Parse {
        return .{ .gpa = gpa, .path = try gpa.dupe(u8, path), .limits = limits };
    }

    pub fn again(gpa: Allocator, source: Source, options: csv.Options, limits: t.WorkbookLimits) !Parse {
        return .{ .gpa = gpa, .path = try gpa.dupe(u8, ""), .source = source.hold(), .options = options, .limits = limits };
    }

    pub fn deinit(self: *Parse) void {
        self.gpa.free(self.path);
        if (self.source) |*source| source.deinit();
    }

    /// Only a file that cannot be read at all is an error. One that is not
    /// sound CSV comes back with the place where it goes wrong, because
    /// another delimiter may still read it.
    pub fn run(ctl: g.Control, self: *const Parse) anyerror!Parsed {
        var source = if (self.source) |held| held.hold() else try Source.read(ctl.io, ctl.gpa, self.path, self.limits.max_import_bytes);
        errdefer source.deinit();
        try ctl.check();
        const bytes = source.shared.bytes;
        // A file past the limit is refused under any options, so none are looked for.
        const options = self.options orelse if (bytes.len > self.limits.max_import_bytes) csv.Options{} else csv.detect(bytes);
        try ctl.check();
        var arena = std.heap.ArenaAllocator.init(ctl.gpa);
        errdefer arena.deinit();
        var where: ?csv.Diagnostic = null;
        const table = csv.decodeWithDiagnostics(arena.allocator(), bytes, options, self.limits, &where) catch |err| {
            if (err == error.OutOfMemory) return err;
            _ = arena.reset(.free_all);
            return .{ .source = source, .arena = arena, .options = options, .failure = err, .where = where };
        };
        var width: usize = 0;
        for (table) |row| width = @max(width, row.len);
        return .{ .source = source, .arena = arena, .options = options, .table = table, .width = width };
    }
};

// Between tables and cells

/// Where a table lands with its first field at `at`.
pub fn landing(table: csv.Table, width: usize, at: t.Address) !t.Range {
    std.debug.assert(table.len != 0 and width != 0);
    return .{ .sheet = at.sheet, .first = at.cell, .last = try t.CellCoord.init(at.cell.row + table.len - 1, at.cell.col + width - 1) };
}

/// How many cells in `range` hold something an import there would replace.
pub fn filledIn(grid: *const Grid, range: t.Range) !u64 {
    var count: u64 = 0;
    try grid.forEachInRange(range, &count, struct {
        fn visit(total: *u64, _: t.Address, cell: t.Cell) !void {
            if (!isBlank(cell)) total.* += 1;
        }
    }.visit);
    return count;
}

fn isBlank(cell: t.Cell) bool {
    return cell.content == .literal and cell.content.literal == .blank;
}

/// Every change that puts the table at `at`. The cells keep their formats.
/// Each field is a literal, so nothing in a file becomes a formula. The
/// changes borrow the table and the grid.
pub fn importChanges(arena: Allocator, grid: *const Grid, table: csv.Table, width: usize, at: t.Address) ![]const t.EditDelta.Change {
    const range = try landing(table, width, at);
    // Rows may differ wildly in length, so count fields and not the rectangle.
    var most: usize = @intCast(try filledIn(grid, range));
    for (table) |row| most += row.len;
    var changes: std.ArrayList(t.EditDelta.Change) = try .initCapacity(arena, most);
    for (table, 0..) |row, r| {
        for (row, 0..) |value, col| {
            if (isNothing(value)) continue;
            const to: t.Address = .{ .sheet = at.sheet, .cell = .{ .row = @intCast(at.cell.row + r), .col = @intCast(at.cell.col + col) } };
            const before = try grid.read(to);
            const after: t.Cell = .{ .content = .{ .literal = value }, .format = before.format };
            if (!ed.cellEql(before, after)) changes.appendAssumeCapacity(.{ .address = to, .before = before, .after = after });
        }
    }
    // What was there and has no field over it, or an empty one, is emptied.
    var rest: Rest = .{ .table = table, .at = at.cell, .changes = &changes };
    try grid.forEachInRange(range, &rest, Rest.visit);
    return changes.items;
}

fn isNothing(value: t.Value) bool {
    return switch (value) {
        .blank => true,
        .text => |text| text.len == 0,
        else => false,
    };
}

const Rest = struct {
    table: csv.Table,
    at: t.CellCoord,
    changes: *std.ArrayList(t.EditDelta.Change),

    fn visit(self: *Rest, at: t.Address, before: t.Cell) !void {
        if (isBlank(before)) return;
        const row = self.table[at.cell.row - self.at.row];
        const col = at.cell.col - self.at.col;
        if (col < row.len and !isNothing(row[col])) return;
        self.changes.appendAssumeCapacity(.{ .address = at, .before = before, .after = .{ .format = before.format } });
    }
};

/// The values of one sheet as delimited text, from A1 to its last filled
/// row and column. The caller owns the bytes.
pub fn exportText(gpa: Allocator, grid: *const Grid, engine: *const Engine, sheet: t.SheetId, options: csv.Options) ![]u8 {
    var end: ?t.CellCoord = null;
    for (grid.populatedAddresses()) |at| {
        if (at.sheet != sheet or isBlank(try grid.read(at))) continue;
        const so_far = end orelse at.cell;
        end = .{ .row = @max(so_far.row, at.cell.row), .col = @max(so_far.col, at.cell.col) };
    }
    const last = end orelse return error.NothingToExport;
    if ((@as(u64, last.row) + 1) * (@as(u64, last.col) + 1) > max_export_fields) return error.TooLarge;

    const row = try gpa.alloc(t.Value, @as(usize, last.col) + 1);
    defer gpa.free(row);
    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    for (0..@as(usize, last.row) + 1) |r| {
        for (row, 0..) |*value, col| value.* = try engine.value(.{ .sheet = sheet, .cell = .{ .row = @intCast(r), .col = @intCast(col) } });
        if (r != 0) out.writer.writeAll("\r\n") catch return error.OutOfMemory;
        csv.encode(&out.writer, &.{row}, options) catch |err| return if (err == error.WriteFailed) error.OutOfMemory else err;
    }
    return out.toOwnedSlice();
}

// The import preview

const delimiters = [_]struct { byte: u8, label: [*:0]const u8 }{
    .{ .byte = ',', .label = "Comma  ," },
    .{ .byte = '\t', .label = "Tab" },
    .{ .byte = ';', .label = "Semicolon  ;" },
};
const decimals = [_]struct { byte: u8, label: [*:0]const u8 }{
    .{ .byte = '.', .label = "Point  1.5" },
    .{ .byte = ',', .label = "Comma  1,5" },
};
const text_note = "Every field arrives as text, exactly as written, leading zeros included. Text is not added up by SUM. " ++
    "Nothing in the file becomes a formula: =1+1 stays as those four characters.";
const infer_note = "Plain numbers, TRUE and FALSE, and dates such as 2026-03-01 are converted, and their original spelling is lost: " ++
    "1.50 becomes 1.5, 1e5 becomes 100000, and digits past about the 16th are rounded. IDs with leading zeros stay text. Nothing becomes a formula.";
const preview_rows = 8;
const preview_cols = 12;

/// The window that shows how a file will be read before anything is imported.
/// It only reports what the user chose. Lives at a stable address.
pub const ImportDialog = struct {
    pub const Host = struct {
        data: *anyopaque,
        changed: *const fn (*anyopaque, csv.Options) void,
        /// Import or Cancel. The host may close the dialog from inside either.
        accept: *const fn (*anyopaque) void,
        cancel: *const fn (*anyopaque) void,
    };

    gpa: Allocator,
    host: Host,
    window: *c.GtkWindow,
    delimiter: *c.GtkWidget,
    decimal: *c.GtkWidget,
    convert: *c.GtkWidget,
    skip: *c.GtkWidget,
    preview: *c.GtkWidget,
    where: *c.GtkWidget,
    note: *c.GtkWidget,
    accept: *c.GtkWidget,
    cancel: *c.GtkWidget,
    keys: *c.GtkEventController,
    syncing: bool = false,

    pub fn open(gpa: Allocator, host: Host, parent: *c.GtkWindow, name: []const u8, dark: bool) !*ImportDialog {
        const self = try gpa.create(ImportDialog);
        errdefer gpa.destroy(self);
        const heading = try std.fmt.allocPrintSentinel(gpa, "Import {s}", .{name}, 0);
        defer gpa.free(heading);

        const window: *c.GtkWindow = @ptrCast(c.gtk_window_new());
        c.gtk_window_set_title(window, heading.ptr);
        c.gtk_window_set_transient_for(window, parent);
        c.gtk_window_set_modal(window, 1);
        c.gtk_window_set_default_size(window, 680, 520);

        const root = widget(c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 10));
        for ([_][*:0]const u8{ "sheet-root", "sheet-dialog" }) |class| c.gtk_widget_add_css_class(root, class);
        if (dark) c.gtk_widget_add_css_class(root, "dark");

        // The choices wrap onto more lines in a narrow window.
        const choices = widget(c.gtk_flow_box_new());
        c.gtk_flow_box_set_selection_mode(@ptrCast(choices), c.GTK_SELECTION_NONE);
        c.gtk_flow_box_set_max_children_per_line(@ptrCast(choices), 3);
        c.gtk_flow_box_set_column_spacing(@ptrCast(choices), 12);
        c.gtk_flow_box_set_row_spacing(@ptrCast(choices), 6);
        const delimiter = choice(choices, "Fields separated by", &.{ delimiters[0].label, delimiters[1].label, delimiters[2].label, null });
        const decimal = choice(choices, "Decimal separator", &.{ decimals[0].label, decimals[1].label, null });
        const convert = choice(choices, "Fields arrive as", &.{ "Text, unchanged", "Numbers and dates", null });
        const skip = widget(c.gtk_check_button_new_with_label("The first row is a header: leave it out"));

        const preview = widget(c.gtk_scrolled_window_new());
        c.gtk_widget_add_css_class(preview, "sheet-preview");
        c.gtk_widget_set_vexpand(preview, 1);
        const where = paragraph("sheet-dialog-where");
        const note = paragraph("sheet-dialog-note");

        const buttons = widget(c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 8));
        c.gtk_widget_set_halign(buttons, c.GTK_ALIGN_END);
        const cancel = widget(c.gtk_button_new_with_label("Cancel"));
        const accept = widget(c.gtk_button_new_with_label("Import"));
        c.gtk_widget_add_css_class(accept, "suggested-action");
        for ([_]*c.GtkWidget{ cancel, accept }) |button| c.gtk_box_append(@ptrCast(buttons), button);

        for ([_]*c.GtkWidget{ choices, skip, preview, where, note, buttons }) |child| c.gtk_box_append(@ptrCast(root), child);
        c.gtk_window_set_child(window, root);
        c.gtk_window_set_default_widget(window, accept);

        const keys = c.gtk_event_controller_key_new().?;
        self.* = .{
            .gpa = gpa,
            .host = host,
            .window = window,
            .delimiter = delimiter,
            .decimal = decimal,
            .convert = convert,
            .skip = skip,
            .preview = preview,
            .where = where,
            .note = note,
            .accept = accept,
            .cancel = cancel,
            .keys = keys,
        };
        for ([_]*c.GtkWidget{ delimiter, decimal, convert }) |drop| connect(drop, "notify::selected", onSelected, self);
        connect(skip, "toggled", onToggled, self);
        connect(accept, "clicked", onAccept, self);
        connect(cancel, "clicked", onCancel, self);
        connect(window, "close-request", onCloseRequest, self);
        connect(keys, "key-pressed", onKey, self);
        c.gtk_widget_add_controller(widget(window), keys);
        return self;
    }

    /// Safe from inside the dialog's own callbacks.
    pub fn close(self: *ImportDialog) void {
        // Widgets may still report changes while they are taken apart.
        // GTK may also hold any of them past this call, so every handler from `open` goes.
        for ([_]*anyopaque{ self.delimiter, self.decimal, self.convert, self.skip, self.accept, self.cancel, self.window, self.keys }) |from| {
            _ = c.g_signal_handlers_disconnect_matched(@ptrCast(@alignCast(from)), c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);
        }
        c.gtk_window_destroy(self.window);
        self.gpa.destroy(self);
    }

    pub fn present(self: *ImportDialog) void {
        c.gtk_window_present(self.window);
        _ = c.gtk_widget_grab_focus(self.accept);
    }

    /// Greys the way forward while the file is read again.
    pub fn wait(self: *ImportDialog) void {
        c.gtk_widget_set_sensitive(self.accept, 0);
    }

    /// Shows one reading of the file. `where` says where it lands or why it cannot.
    pub fn show(self: *ImportDialog, parsed: *const Parsed, where: [:0]const u8, ready: bool) void {
        self.syncing = true;
        defer self.syncing = false;
        const options = parsed.options;
        for (delimiters, 0..) |entry, i| if (entry.byte == options.delimiter) c.gtk_drop_down_set_selected(@ptrCast(self.delimiter), @intCast(i));
        for (decimals, 0..) |entry, i| if (entry.byte == options.decimal_separator) c.gtk_drop_down_set_selected(@ptrCast(self.decimal), @intCast(i));
        c.gtk_drop_down_set_selected(@ptrCast(self.convert), @intFromBool(options.mode == .infer));
        c.gtk_check_button_set_active(@ptrCast(self.skip), @intFromBool(options.header));
        // Text is never read as a number, so its decimal separator does not matter.
        c.gtk_widget_set_sensitive(self.decimal, @intFromBool(options.mode == .infer));
        c.gtk_label_set_text(@ptrCast(self.note), if (options.mode == .infer) infer_note else text_note);
        c.gtk_label_set_text(@ptrCast(self.where), where.ptr);
        if (ready) c.gtk_widget_remove_css_class(self.where, "bad") else c.gtk_widget_add_css_class(self.where, "bad");
        c.gtk_widget_set_sensitive(self.accept, @intFromBool(ready));

        const cells = widget(c.gtk_grid_new());
        for (parsed.table[0..@min(parsed.table.len, preview_rows)], 0..) |row, r| {
            for (0..@min(parsed.width, preview_cols)) |col| {
                c.gtk_grid_attach(@ptrCast(cells), previewCell(if (col < row.len) row[col] else .blank), @intCast(col), @intCast(r), 1, 1);
            }
        }
        c.gtk_scrolled_window_set_child(@ptrCast(self.preview), cells);
    }

    fn previewCell(value: t.Value) *c.GtkWidget {
        var digits: [ed.number_text_max]u8 = undefined;
        var buf: [128]u8 = undefined;
        const shown: []const u8 = switch (value) {
            .blank => "",
            .text => |text| ed.prefix(text, 100),
            .number => |number| ed.numberText(&digits, number, .shown),
            .boolean => |boolean| if (boolean) "TRUE" else "FALSE",
            .date => |date| std.fmt.bufPrint(&digits, "{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u32, @intCast(date.year)), date.month, date.day }) catch "",
            .err => |err| err.code.label(),
        };
        const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{shown}, 0) catch "";
        const label = widget(c.gtk_label_new(z.ptr));
        c.gtk_label_set_single_line_mode(@ptrCast(label), 1);
        c.gtk_label_set_ellipsize(@ptrCast(label), c.PANGO_ELLIPSIZE_END);
        // Wide enough to read. The preview scrolls sideways instead of squeezing its columns.
        c.gtk_label_set_width_chars(@ptrCast(label), @intCast(@min((std.unicode.utf8CountCodepoints(shown) catch 0) * 5 / 4 + 1, 24)));
        c.gtk_label_set_max_width_chars(@ptrCast(label), 24);
        c.gtk_label_set_xalign(@ptrCast(label), if (value == .number or value == .date) 1 else 0);
        c.gtk_widget_add_css_class(label, "sheet-preview-cell");
        return label;
    }

    fn chosen(self: *ImportDialog) csv.Options {
        return .{
            .delimiter = delimiters[@min(c.gtk_drop_down_get_selected(@ptrCast(self.delimiter)), delimiters.len - 1)].byte,
            .decimal_separator = decimals[@min(c.gtk_drop_down_get_selected(@ptrCast(self.decimal)), decimals.len - 1)].byte,
            .header = c.gtk_check_button_get_active(@ptrCast(self.skip)) != 0,
            .mode = if (c.gtk_drop_down_get_selected(@ptrCast(self.convert)) == 1) .infer else .text,
        };
    }

    fn report(self: *ImportDialog) void {
        if (!self.syncing) self.host.changed(self.host.data, self.chosen());
    }

    fn of(data: ?*anyopaque) *ImportDialog {
        return @ptrCast(@alignCast(data));
    }

    fn onSelected(_: ?*c.GtkDropDown, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
        of(data).report();
    }

    fn onToggled(_: ?*c.GtkCheckButton, data: ?*anyopaque) callconv(.c) void {
        of(data).report();
    }

    fn onAccept(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const host = of(data).host;
        host.accept(host.data);
    }

    fn onCancel(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const host = of(data).host;
        host.cancel(host.data);
    }

    fn onCloseRequest(_: ?*c.GtkWindow, data: ?*anyopaque) callconv(.c) c.gboolean {
        const host = of(data).host;
        host.cancel(host.data);
        return 1;
    }

    fn onKey(_: ?*c.GtkEventControllerKey, keyval: c.guint, _: c.guint, _: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        if (keyval != c.GDK_KEY_Escape) return 0;
        const host = of(data).host;
        host.cancel(host.data);
        return 1;
    }

    fn choice(into: *c.GtkWidget, label: [*:0]const u8, labels: []const ?[*:0]const u8) *c.GtkWidget {
        const box = widget(c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 3));
        const caption = widget(c.gtk_label_new(label));
        c.gtk_label_set_xalign(@ptrCast(caption), 0);
        c.gtk_widget_add_css_class(caption, "sheet-dialog-caption");
        const drop = widget(c.gtk_drop_down_new_from_strings(@ptrCast(labels.ptr)));
        c.gtk_accessible_update_property(@ptrCast(drop), c.GTK_ACCESSIBLE_PROPERTY_LABEL, label, @as(c_int, -1));
        c.gtk_box_append(@ptrCast(box), caption);
        c.gtk_box_append(@ptrCast(box), drop);
        c.gtk_flow_box_append(@ptrCast(into), box);
        // The row wraps the choice in a child of its own. Tab goes to the choice.
        c.gtk_widget_set_focusable(c.gtk_widget_get_parent(box), 0);
        return drop;
    }

    fn paragraph(class: [*:0]const u8) *c.GtkWidget {
        const label = widget(c.gtk_label_new(""));
        c.gtk_label_set_wrap(@ptrCast(label), 1);
        c.gtk_label_set_xalign(@ptrCast(label), 0);
        c.gtk_widget_add_css_class(label, class);
        return label;
    }

    fn connect(instance: anytype, signal: [*:0]const u8, handler: anytype, data: *ImportDialog) void {
        _ = c.g_signal_connect_data(@ptrCast(@alignCast(instance)), signal, @ptrCast(&handler), data, null, 0);
    }
};

fn widget(p: anytype) *c.GtkWidget {
    return @ptrCast(@alignCast(p));
}
