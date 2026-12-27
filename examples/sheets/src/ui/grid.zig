//! Owns the sheet widget tree when grid presentation changes.
//!
//! The view keeps no copy of the workbook. Reactive effects read the engine for
//! the cells on screen and for the selection's totals, and redraw when either
//! changes. GTK callbacks only move the viewport, start or finish an edit, or
//! submit one undo step; they never draw and nothing polls.
//!
//! Shared rules this file keeps:
//! - Every signal handler is recorded in `connections` and disconnected when
//!   the root widget is destroyed or the view closes, whichever comes first.
//! - Effects are created in `mount`, once the view is at its final address,
//!   and all belong to `owner`.
//! - `syncing` is set while the view writes to a widget, so the widget's own
//!   change handler does not answer back.
//! - `scratch` belongs to the one user action in progress, from `borrow` to
//!   `giveBack`. Effects run on the executor's schedule, not the action's,
//!   so they never use it.
//! - One file task runs at a time (`task`), and at most one file chooser or
//!   question is open (`asking`). Whatever a file task needs of the workbook
//!   it copies when it starts, and what it brings back changes the workbook
//!   only once all of it has proved good.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const t = @import("../types.zig");
const Grid = @import("../model/grid.zig").Grid;
const History = @import("../model/history.zig").History;
const Engine = @import("../recalc/engine.zig").Engine;
const vp = @import("viewport.zig");
const ed = @import("editor.zig");
const files = @import("files.zig");
const workbook = @import("../io/workbook.zig");
const Jobs = @import("../recalc/jobs.zig").Jobs;
const Viewport = vp.Viewport;
const Editor = ed.Editor;

const log = std.log.scoped(.sheets);

/// The most cells one action may touch or one selection may total. Larger
/// requests are refused whole, with a notice, before anything is read.
const bulk_cells = 1_000_000;
/// Up to this many selected cells, formatting gives every cell the format,
/// empty ones included. Past it, and for any whole row or column, only cells
/// that hold something are formatted: one whole column of formatted blanks
/// would be half of what a workbook holds.
const format_every = 100_000;
/// What `scratch` keeps between actions. A huge paste gives the rest back.
const scratch_keep = 64 * 1024;
/// What a formula shows when the engine failed to calculate it at all.
const failed_label = "#ERROR!";
/// A cell shows at most this much of a long text. The full text stays in the workbook.
const shown_bytes = 1024;
/// The longest text the edit fields take. GTK's own text buffer stops a little
/// above this and would drop the rest without a word, so the view refuses first.
const edit_bytes = 65_000;
const max_spans = 1024;
const pad = 6;

// What a cell shows

pub const display_max = 96;

/// The text a value shows under a number format. Text values are returned as they are.
pub fn displayText(buf: *[display_max]u8, value: t.Value, format: t.Format) []const u8 {
    return switch (value) {
        .blank => "",
        .text => |text| text,
        .boolean => |boolean| if (boolean) "TRUE" else "FALSE",
        .date => |date| isoDate(buf, date.year, date.month, date.day),
        .err => |err| err.code.label(),
        .number => |number| numberDisplay(buf, number, format),
    };
}

fn isoDate(buf: []u8, year: i32, month: u8, day: u8) []const u8 {
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u32, @intCast(@max(year, 0))), month, day }) catch "";
}

fn general(buf: *[display_max]u8, number: f64) []const u8 {
    return ed.numberText(buf[0..ed.number_text_max], number, .shown);
}

fn numberDisplay(buf: *[display_max]u8, number: f64, format: t.Format) []const u8 {
    // Too large for fixed digits: show the general form whole instead of cutting it.
    if (!std.math.isFinite(number) or @abs(number) >= 1e15) return general(buf, number);
    const places: usize = @min(format.decimals orelse 2, 20);
    var out: std.Io.Writer = .fixed(buf);
    switch (format.number) {
        .general => return general(buf, number),
        .decimal => writeFixed(&out, number, places, false) catch return general(buf, number),
        .thousands => writeFixed(&out, number, places, true) catch return general(buf, number),
        .currency => {
            var digits: [64]u8 = undefined;
            var plain: std.Io.Writer = .fixed(&digits);
            writeFixed(&plain, @abs(number), places, true) catch return general(buf, number);
            const zero = std.mem.indexOfNone(u8, plain.buffered(), "0.,") == null;
            const code = format.currency orelse "USD".*;
            const sign: []const u8 = if (number < 0 and !zero) "-" else "";
            if (std.mem.eql(u8, &code, "USD")) {
                out.print("{s}${s}", .{ sign, plain.buffered() }) catch return general(buf, number);
            } else {
                out.print("{s}{s} {s}", .{ sign, code, plain.buffered() }) catch return general(buf, number);
            }
        },
        .percent => {
            if (format.decimals == null) {
                var digits: [ed.number_text_max]u8 = undefined;
                out.print("{s}%", .{ed.numberText(&digits, number * 100, .shown)}) catch return general(buf, number);
            } else {
                writeFixed(&out, number * 100, places, false) catch return general(buf, number);
                out.writeByte('%') catch return general(buf, number);
            }
        },
        .date => {
            // Day 1 is 1899-12-31, the count LibreOffice Calc uses.
            const civil = civilFromDays(@as(i64, @intFromFloat(@floor(number))) - 25569);
            if (civil.year < 1 or civil.year > 9999) return general(buf, number);
            return isoDate(buf, civil.year, civil.month, civil.day);
        },
        .time => {
            const part = number - @floor(number);
            const seconds: u32 = @as(u32, @intFromFloat(@round(part * 86400))) % 86400;
            out.print("{d:0>2}:{d:0>2}:{d:0>2}", .{ seconds / 3600, seconds / 60 % 60, seconds % 60 }) catch return general(buf, number);
        },
    }
    return out.buffered();
}

/// Fixed decimals, with a comma between thousands when grouped. Never writes "-0.00".
fn writeFixed(out: *std.Io.Writer, number: f64, places: usize, grouped: bool) !void {
    var raw: [400]u8 = undefined;
    var text = try std.fmt.float.render(&raw, number, .{ .mode = .decimal, .precision = places });
    const negative = text[0] == '-';
    if (negative) text = text[1..];
    if (negative and std.mem.indexOfNone(u8, text, "0.") != null) try out.writeByte('-');
    const whole = std.mem.indexOfScalar(u8, text, '.') orelse text.len;
    if (!grouped) return out.writeAll(text);
    for (text[0..whole], 0..) |digit, i| {
        if (i > 0 and (whole - i) % 3 == 0) try out.writeByte(',');
        try out.writeByte(digit);
    }
    try out.writeAll(text[whole..]);
}

const Civil = struct { year: i32, month: u8, day: u8 };

/// Days since 1970-01-01 to a Gregorian date.
fn civilFromDays(days: i64) Civil {
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const month: i64 = if (mp < 10) mp + 3 else mp - 9;
    const year = yoe + era * 400 + @intFromBool(month <= 2);
    return .{
        .year = @intCast(std.math.clamp(year, -1, 100_000)),
        .month = @intCast(month),
        .day = @intCast(doy - @divFloor(153 * mp + 2, 5) + 1),
    };
}

/// What the status bar says about the selection, as the engine summed it.
pub const Totals = struct {
    sum: f64 = 0,
    average: ?f64 = null,
    /// Cells that hold a number.
    numbers: u64 = 0,
    /// Cells that hold anything.
    filled: u64 = 0,
    cells: u64 = 0,
    /// A selected cell shows an error. It is counted as filled and left out of the sum.
    has_error: bool = false,
    /// The engine could not read the selection, so only its size is known.
    failed: ?anyerror = null,
};

// Colours the canvas is drawn with. The chrome takes the same ones from style.css.

const Palette = struct {
    base: u24,
    text: u24,
    muted: u24,
    line: u24,
    header: u24,
    header_text: u24,
    header_line: u24,
    accent: u24,
    on_accent: u24,
    bad: u24,
    bad_fill: u24,
    /// The cells a formula being typed is pointed at.
    point: u24,

    const light: Palette = .{
        .base = 0xffffff,
        .text = 0x1f2328,
        .muted = 0x6b7280,
        .line = 0xdadde2,
        .header = 0xf5f6f8,
        .header_text = 0x5b6370,
        .header_line = 0xd3d7dd,
        .accent = 0x2563eb,
        .on_accent = 0xffffff,
        .bad = 0xb42318,
        .bad_fill = 0xfdecea,
        .point = 0x188038,
    };
    const dark: Palette = .{
        .base = 0x1c1e22,
        .text = 0xe7e9ec,
        .muted = 0x9aa1ac,
        .line = 0x363a42,
        .header = 0x25282d,
        .header_text = 0xa3aab5,
        .header_line = 0x3d424a,
        .accent = 0x6aa1ff,
        .on_accent = 0x0f1115,
        .bad = 0xff8f85,
        .bad_fill = 0x4b2522,
        .point = 0x81c995,
    };
};

// One picture of the cells on screen

const Kind = enum { text, number, boolean, date, err };

const Shown = struct {
    at: t.CellCoord,
    /// Positions in the frame's own column and row lists.
    col: u16,
    row: u16,
    text: []const u8,
    kind: Kind,
    format: t.Format,
};

/// What a cell shows. `failure` is set when the engine could not calculate a
/// formula at all, which is not one of the workbook's own error values.
const Read = struct { value: t.Value, failure: ?anyerror = null };

/// Built by the frame effect and drawn as it stands, so a paint never mixes
/// two states of the workbook.
const Frame = struct {
    arena: std.heap.ArenaAllocator,
    cols: []vp.Span = &.{},
    rows: []vp.Span = &.{},
    /// Row by row, left to right. Blank cells with default format are left out.
    cells: []Shown = &.{},
};

/// What this view last copied or cut.
const Clip = struct {
    arena: std.heap.ArenaAllocator,
    /// The text offered to other applications.
    text: [:0]const u8,
    range: t.Range,
    /// Row by row, as positions in the range. Cells that were blank and unformatted are left out.
    offsets: []const u64,
    cells: []const t.Cell,
    values: []const t.Value,
    cut: bool,
    /// What this view put on the system clipboard. The copy counts as ours
    /// only while the clipboard still holds this very object.
    provider: ?*c.GdkContentProvider = null,

    fn deinit(self: *Clip) void {
        if (self.provider) |provider| c.g_object_unref(provider);
        self.arena.deinit();
    }
};

/// Finds the copied cell behind each destination cell while a paste walks its
/// rows in order. The cursor only moves forward within one pass over the
/// source rows, so a paste costs its own size and not rows times cells.
pub const ClipWalker = struct {
    offsets: []const u64,
    cols: u64,
    row: u64 = 0,
    /// The first entry at or after the start of `row`.
    row_at: usize = 0,
    at: usize = 0,
    /// Entries stepped over, for the test that guards the cost.
    steps: u64 = 0,

    pub fn find(self: *ClipWalker, row: u64, col: u64) ?usize {
        if (row < self.row) self.row_at = 0;
        if (row != self.row or col == 0) {
            self.row = row;
            while (self.row_at < self.offsets.len and self.offsets[self.row_at] < row * self.cols) : (self.steps += 1) self.row_at += 1;
            self.at = self.row_at;
        }
        const offset = row * self.cols + col;
        while (self.at < self.offsets.len and self.offsets[self.at] < offset) : (self.steps += 1) self.at += 1;
        return if (self.at < self.offsets.len and self.offsets[self.at] == offset) self.at else null;
    }
};

const Drag = union(enum) {
    none,
    cells,
    rows,
    columns,
    resize_col: struct { col: u16, size: f64 },
    resize_row: struct { row: u32, size: f64 },
    fill: t.Range,
    /// Pointing a formula being typed at cells, from this first cell.
    point: t.CellCoord,
};

/// What is being done with a file. The first three may not be cut short.
const FileTask = enum { none, saving, exporting, opening, importing };

/// What waits on the answer to "save your changes?" or on the save it led to.
const Next = enum { none, close, open };

pub const Answer = enum(c_int) { cancel, discard, save };

/// The workbook as a file task found it.
const Mark = struct { edits: u64, sizes: u64 };

/// A CSV between being chosen and being imported or turned down.
const Import = struct {
    path: []u8,
    at: t.Address,
    parsed: ?files.Parsed = null,
    dialog: ?*files.ImportDialog = null,
    /// Other options were chosen, and the file is being read again under them.
    stale: bool = false,
};

const Notice = struct {
    buf: [480]u8 = undefined,
    len: usize = 0,
    bad: bool = false,
};

const Widgets = struct {
    window: *c.GtkWindow,
    root: *c.GtkWidget,
    area: *c.GtkWidget,
    overlay: *c.GtkWidget,
    cell_text: *c.GtkWidget,
    name: *c.GtkWidget,
    formula: *c.GtkWidget,
    hbar: *c.GtkAdjustment,
    vbar: *c.GtkAdjustment,
    file: *c.GtkWidget,
    undo: *c.GtkWidget,
    redo: *c.GtkWidget,
    menu: *c.GtkWidget,
    bold: *c.GtkWidget,
    italic: *c.GtkWidget,
    underline: *c.GtkWidget,
    number_format: *c.GtkWidget,
    theme: *c.GtkWidget,
    mode: *c.GtkWidget,
    notice: *c.GtkWidget,
    sum: *c.GtkWidget,
    average: *c.GtkWidget,
    count: *c.GtkWidget,
    size: *c.GtkWidget,
};

/// Signal connections whose callback data dies before the widgets might.
const Connections = struct {
    items: [96]Item = undefined,
    len: usize = 0,

    const Item = struct { instance: *c.GObject, id: c.gulong };

    fn connect(self: *Connections, instance: anytype, signal: [*:0]const u8, handler: anytype, data: ?*anyopaque) void {
        if (self.len == self.items.len) @panic("sheets: raise the capacity of Connections");
        const object: *c.GObject = @ptrCast(@alignCast(instance));
        const id = c.g_signal_connect_data(object, signal, @ptrCast(&handler), data, null, 0);
        self.items[self.len] = .{ .instance = @ptrCast(@alignCast(c.g_object_ref(object))), .id = id };
        self.len += 1;
    }

    fn disconnectAll(self: *Connections) void {
        for (self.items[0..self.len]) |item| {
            c.g_signal_handler_disconnect(item.instance, item.id);
            c.g_object_unref(item.instance);
        }
        self.len = 0;
    }
};

fn widget(p: anytype) *c.GtkWidget {
    return @ptrCast(@alignCast(p));
}

/// Text as GTK wants it. Running out of memory shows nothing rather than failing the callback.
fn zText(arena: std.mem.Allocator, text: []const u8) [:0]const u8 {
    return arena.dupeSentinel(u8, text, 0) catch "";
}

fn has(state: c.GdkModifierType, mask: c_uint) bool {
    return (state & mask) != 0;
}

const name_tip = "Go to a cell or range, such as B7 or A1:C10";

const MenuItem = enum { cut, copy, paste, paste_values, clear, fit };

/// The context menu, top to bottom. A new section starts where `rule` is set.
const menu_items = [_]struct { item: MenuItem, label: [*:0]const u8, action: [:0]const u8, rule: bool = false }{
    .{ .item = .cut, .label = "Cut", .action = "cut" },
    .{ .item = .copy, .label = "Copy", .action = "copy" },
    .{ .item = .paste, .label = "Paste", .action = "paste" },
    .{ .item = .paste_values, .label = "Paste Values Only", .action = "paste-values" },
    .{ .item = .clear, .label = "Clear Contents", .action = "clear", .rule = true },
    .{ .item = .fit, .label = "Auto-Fit Column", .action = "fit", .rule = true },
};

pub const FileItem = enum { open, save, save_as, import_csv, export_csv };

/// The File menu. The keys work wherever the focus is: see `onRootKey`.
const file_items = [_]struct { item: FileItem, label: [*:0]const u8, action: [:0]const u8, keys: ?[*:0]const u8 = null, rule: bool = false }{
    .{ .item = .open, .label = "Open…", .action = "open", .keys = "<Control>o" },
    .{ .item = .save, .label = "Save", .action = "save", .keys = "<Control>s" },
    .{ .item = .save_as, .label = "Save As…", .action = "save-as", .keys = "<Control><Shift>s" },
    .{ .item = .import_csv, .label = "Import CSV…", .action = "import-csv", .rule = true },
    .{ .item = .export_csv, .label = "Export CSV…", .action = "export-csv" },
};

/// One change made to every selected cell in a single step.
const Edit = union(enum) {
    clear,
    style: struct { flag: GridView.StyleFlag, on: bool },
    number: t.NumberFormat,

    /// The cell after the change, or null when it would be no different.
    fn of(self: Edit, before: t.Cell) ?t.Cell {
        var after = before;
        switch (self) {
            .clear => {
                if (before.content == .literal and before.content.literal == .blank) return null;
                after = .{ .format = before.format };
            },
            .style => |style| switch (style.flag) {
                .bold => after.format.style.bold = style.on,
                .italic => after.format.style.italic = style.on,
                .underline => after.format.style.underline = style.on,
            },
            .number => |number| {
                if (before.format.number == number) return null;
                after.format.number = number;
                after.format.decimals = null;
            },
        }
        return if (ed.cellEql(before, after)) null else after;
    }
};

/// Gathers the change for each filled cell `Grid.forEachInRange` visits.
const Gather = struct {
    arena: std.mem.Allocator,
    edit: Edit,
    changes: std.ArrayList(t.EditDelta.Change) = .empty,

    fn visit(self: *Gather, at: t.Address, before: t.Cell) !void {
        const after = self.edit.of(before) orelse return;
        if (self.changes.items.len == bulk_cells) return error.TooLarge;
        try self.changes.append(self.arena, .{ .address = at, .before = before, .after = after });
    }
};

const number_formats = [_]struct { format: t.NumberFormat, label: [*:0]const u8 }{
    .{ .format = .general, .label = "General" },
    .{ .format = .decimal, .label = "Number  0.00" },
    .{ .format = .thousands, .label = "Thousands  1,000.00" },
    .{ .format = .currency, .label = "Currency  $1,000.00" },
    .{ .format = .percent, .label = "Percent  10%" },
    .{ .format = .date, .label = "Date  2026-03-01" },
    .{ .format = .time, .label = "Time  13:30:00" },
};

pub const GridView = struct {
    owner: g.Owner,
    /// The scope the workbook itself lives in. A workbook being opened joins it there.
    root: g.Owner,
    grid: *Grid,
    history: *History,
    engine: *Engine,
    gpa: std.mem.Allocator,
    viewport: Viewport = .{},
    editor: Editor = .{},

    // Written by GTK callbacks, read by the effects.
    /// Scroll offset, widget size, or a row or column size changed.
    layout: g.Trigger,
    selected: g.Trigger,
    /// A committed step, undo or redo changed cells or formats.
    document: g.Trigger,
    /// The mode or the notice changed.
    status: g.Trigger,
    dark: g.RwSignal(bool),
    /// The file's name, or whether everything in it is saved, may have changed.
    file: g.Trigger,
    totals: ?g.Memo(Totals) = null,

    /// Lives for one user action. See `borrow`.
    scratch: std.heap.ArenaAllocator,
    frame: Frame,
    clip: ?Clip = null,
    notice: Notice = .{},
    /// The furthest row and column this view has seen filled.
    extent: t.CellCoord = .{ .row = 0, .col = 0 },
    drag: Drag = .none,
    /// Where the pointer is during a drag, and where the drag began.
    drag_x: f64 = 0,
    drag_y: f64 = 0,
    drag_start_x: f64 = 0,
    drag_start_y: f64 = 0,
    fill_to: ?t.Range = null,
    tick: c_uint = 0,
    syncing: bool = false,
    /// The reference the last click or drag put into the formula being typed,
    /// as bytes of the edit text and as cells. Typing anything ends both.
    pointed: ?ed.Pointed = null,
    point_range: ?t.Range = null,
    /// The open edit is being typed in the formula bar, not in the cell.
    typing_in_bar: bool = false,
    /// A double-click already answered this press, so the drag it also starts is ignored.
    press_answered: bool = false,
    /// An edit committed at the start of the action in progress left a notice. See `settle`.
    edit_said: bool = false,
    /// How many undo steps history had dropped when the view last said so.
    dropped_seen: usize = 0,
    /// The last engine failure written to the log, so one stuck cell is not logged on every frame.
    logged: ?struct { at: t.Address, err: anyerror } = null,
    /// The text the open edit began with, when it began with the cell's content.
    edit_offered: std.ArrayList(u8) = .empty,
    edit_has_offer: bool = false,
    /// A clipboard read in flight, with where and how it will land.
    paste_cancel: ?*c.GCancellable = null,
    paste_target: t.Range = undefined,
    paste_values: bool = false,
    /// Where the workbook is saved. Null until it has been.
    path: ?[]u8 = null,
    /// The views of every sheet as the file had them. The sheet on screen has
    /// a newer one in `viewport`.
    views: std.heap.ArenaAllocator,
    sheet_views: []const workbook.SheetView = &.{},
    /// Counts changes to row and column sizes, which the file keeps but undo does not.
    sizes: u64 = 0,
    sizes_saved: u64 = 0,
    jobs: Jobs,
    task: FileTask = .none,
    /// The file and the workbook's state when the save or open in progress began.
    task_path: ?[]u8 = null,
    task_mark: Mark = undefined,
    import: ?Import = null,
    next: Next = .none,
    /// The question or file chooser now open.
    asking: ?*c.GCancellable = null,
    /// The idle source that returns the keys after the File menu closes.
    refocus: c_uint = 0,
    /// The user has settled what happens to unsaved changes, so the window may go.
    may_close: bool = false,
    widgets: ?Widgets = null,
    connections: Connections = .{},

    pub fn init(owner: g.Owner, grid: *Grid, history: *History, engine: *Engine) !GridView {
        const scope = try owner.child();
        errdefer scope.deinit();
        const gpa = owner.rt.allocator;
        return .{
            .owner = scope,
            .root = owner,
            .file = try .new(scope),
            .views = .init(gpa),
            .jobs = try .init(scope, engine.jobs.worker),
            .grid = grid,
            .history = history,
            .engine = engine,
            .gpa = gpa,
            .layout = try .new(scope),
            .selected = try .new(scope),
            .document = try .new(scope),
            .status = try .new(scope),
            .dark = try .new(scope, false),
            .scratch = .init(gpa),
            .frame = .{ .arena = .init(gpa) },
        };
    }

    pub fn deinit(self: *GridView) void {
        self.unmount();
        self.dropImport();
        self.jobs.deinit();
        self.owner.deinit();
        if (self.path) |path| self.gpa.free(path);
        if (self.task_path) |path| self.gpa.free(path);
        self.views.deinit();
        if (self.clip) |*clip| clip.deinit();
        self.edit_offered.deinit(self.gpa);
        self.frame.arena.deinit();
        self.scratch.deinit();
        self.viewport.deinit(self.gpa);
    }

    /// The window owns all child widgets until destruction.
    pub fn mount(self: *GridView, window: *c.GtkWindow) void {
        if (self.widgets != null) return;
        self.build(window);
        self.react() catch |err| log.err("could not start the sheet view: {t}", .{err});
    }

    /// Cuts every callback off from this view. Safe to call twice.
    fn unmount(self: *GridView) void {
        const w = self.widgets orelse return;
        self.stopTick();
        self.cancelPaste();
        self.withdrawQuestion();
        if (self.refocus != 0) _ = c.g_source_remove(self.refocus);
        self.refocus = 0;
        if (self.import) |*import| if (import.dialog) |dialog| {
            dialog.close();
            import.dialog = null;
        };
        c.gtk_drawing_area_set_draw_func(@ptrCast(w.area), null, null, null);
        // The canvas must not be finalized with the menu still its child.
        c.gtk_widget_unparent(w.menu);
        self.connections.disconnectAll();
        self.widgets = null;
    }

    fn doc(self: *GridView) ed.Document {
        return .{ .grid = self.grid, .history = self.history, .engine = self.engine };
    }

    fn address(self: *const GridView, at: t.CellCoord) t.Address {
        return .{ .sheet = self.viewport.sheet, .cell = at };
    }

    fn touch(_: *GridView, trigger: g.Trigger) void {
        trigger.notify() catch |err| log.err("reactive write failed: {t}", .{err});
    }

    fn say(self: *GridView, bad: bool, comptime fmt: []const u8, args: anytype) void {
        const text = std.fmt.bufPrint(&self.notice.buf, fmt, args) catch self.notice.buf[0..0];
        self.notice.len = text.len;
        self.notice.bad = bad;
        self.touch(self.status);
    }

    fn refuse(self: *GridView, action: []const u8, err: anyerror) void {
        const text = ed.refusal(&self.notice.buf, action, err);
        self.notice.len = text.len;
        self.notice.bad = true;
        self.touch(self.status);
        if (self.widgets) |w| c.gtk_widget_error_bell(w.area);
    }

    fn quiet(self: *GridView) void {
        self.edit_said = false;
        if (self.notice.len == 0) return;
        self.notice.len = 0;
        self.touch(self.status);
    }

    /// As `quiet`, for an action that began by finishing an open edit: what
    /// that edit had to say is about the cell just left, and stays up.
    fn settle(self: *GridView) void {
        if (!self.edit_said) self.quiet();
    }

    /// The last word on a step that is in the workbook: that something failed
    /// after it, that history dropped old steps to hold it, or nothing.
    fn landed(self: *GridView, action: []const u8, failure: ?anyerror) void {
        const dropped = self.history.droppedSteps();
        defer self.dropped_seen = dropped;
        if (failure) |err| {
            log.warn("{s} was applied, but the update after it failed: {t}", .{ action, err });
            self.say(true, "{s} was applied, but the sheet could not finish updating ({t}). Some values may be out of date. Undo still works.", .{ action, err });
            if (self.widgets) |w| c.gtk_widget_error_bell(w.area);
        } else if (dropped > self.dropped_seen) {
            const gone = dropped - self.dropped_seen;
            self.say(false, "Undo history is full: the oldest {d} step{s} dropped to make room and can no longer be undone.", .{ gone, if (gone == 1) " was" else "s were" });
        } else self.settle();
    }

    /// The arena for the user action now starting. Every borrow is paired with `giveBack`.
    fn borrow(self: *GridView) std.mem.Allocator {
        self.giveBack();
        return self.scratch.allocator();
    }

    /// Empties the action's arena and returns all but a little of it, so one
    /// huge paste does not stay in memory after it is done.
    fn giveBack(self: *GridView) void {
        _ = self.scratch.reset(.{ .retain_with_limit = scratch_keep });
    }

    // Building the widgets

    fn build(self: *GridView, window: *c.GtkWindow) void {
        const root = widget(c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0));
        c.gtk_widget_add_css_class(root, "sheet-root");

        // Toolbar
        const bar = widget(c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 2));
        c.gtk_widget_add_css_class(bar, "sheet-toolbar");
        const file = widget(c.gtk_menu_button_new());
        c.gtk_widget_add_css_class(file, "sheet-file");
        c.gtk_menu_button_set_label(@ptrCast(file), "File");
        c.gtk_menu_button_set_has_frame(@ptrCast(file), 0);
        c.gtk_widget_set_focus_on_click(file, 0);
        c.gtk_widget_set_tooltip_text(file, "Open, save, import and export  (Alt+F)");
        const undo = toolButton("edit-undo-symbolic", "Undo", "Undo  (Ctrl+Z)");
        const redo = toolButton("edit-redo-symbolic", "Redo", "Redo  (Ctrl+Shift+Z)");
        const bold = styleToggle("B", "sheet-bold", "Bold  (Ctrl+B)");
        const italic = styleToggle("I", "sheet-italic", "Italic  (Ctrl+I)");
        const underline = styleToggle("U", "sheet-underline", "Underline  (Ctrl+U)");
        var labels: [number_formats.len + 1]?[*:0]const u8 = undefined;
        for (number_formats, 0..) |entry, i| labels[i] = entry.label;
        labels[number_formats.len] = null;
        const number_format = widget(c.gtk_drop_down_new_from_strings(@ptrCast(&labels)));
        c.gtk_widget_add_css_class(number_format, "sheet-number-format");
        c.gtk_widget_set_tooltip_text(number_format, "Number format");
        c.gtk_widget_set_focus_on_click(number_format, 0);
        // The button may cut its label short in a narrow window. The list keeps
        // GTK's own rows, which show each label whole and tick the chosen one.
        c.gtk_drop_down_set_list_factory(@ptrCast(number_format), c.gtk_drop_down_get_factory(@ptrCast(number_format)));
        const chosen = c.gtk_signal_list_item_factory_new().?;
        defer c.g_object_unref(chosen);
        _ = c.g_signal_connect_data(chosen, "setup", @ptrCast(&onFormatSetup), null, null, 0);
        _ = c.g_signal_connect_data(chosen, "bind", @ptrCast(&onFormatBind), null, null, 0);
        c.gtk_drop_down_set_factory(@ptrCast(number_format), chosen);
        const spacer = widget(c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0));
        c.gtk_widget_set_hexpand(spacer, 1);
        // The label and tooltip are written by `themeEffect`, which knows which look is on.
        const theme = widget(c.gtk_button_new_with_label(""));
        c.gtk_widget_add_css_class(theme, "sheet-theme");
        // In a narrow column its label gives way first, so every tool stays in reach.
        c.gtk_button_set_can_shrink(@ptrCast(theme), 1);
        c.gtk_widget_set_focus_on_click(theme, 0);
        for ([_]*c.GtkWidget{ file, separator(), undo, redo, separator(), bold, italic, underline, separator(), number_format, spacer, theme }) |child| {
            c.gtk_box_append(@ptrCast(bar), child);
        }

        // Name box and formula bar
        const row = widget(c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0));
        c.gtk_widget_add_css_class(row, "sheet-formula-row");
        const name = widget(c.gtk_entry_new());
        c.gtk_widget_add_css_class(name, "sheet-name");
        // Wide enough for the whole sheet's name, A1:XFD1000000, with a little air.
        c.gtk_editable_set_width_chars(@ptrCast(name), 15);
        c.gtk_editable_set_max_width_chars(@ptrCast(name), 15);
        c.gtk_widget_set_tooltip_text(name, name_tip);
        c.gtk_accessible_update_property(@ptrCast(name), c.GTK_ACCESSIBLE_PROPERTY_LABEL, "Go to cell", @as(c_int, -1));
        const fx = widget(c.gtk_label_new("fx"));
        c.gtk_widget_add_css_class(fx, "sheet-fx");
        const formula = widget(c.gtk_entry_new());
        c.gtk_widget_add_css_class(formula, "sheet-formula");
        c.gtk_widget_set_hexpand(formula, 1);
        c.gtk_accessible_update_property(@ptrCast(formula), c.GTK_ACCESSIBLE_PROPERTY_LABEL, "Cell contents", @as(c_int, -1));
        for ([_]*c.GtkWidget{ name, fx, formula }) |child| c.gtk_box_append(@ptrCast(row), child);

        // Canvas, in-cell editor and scrollbars
        const area = widget(c.gtk_drawing_area_new());
        c.gtk_widget_add_css_class(area, "sheet-canvas");
        c.gtk_widget_set_hexpand(area, 1);
        c.gtk_widget_set_vexpand(area, 1);
        c.gtk_widget_set_focusable(area, 1);
        c.gtk_widget_set_can_focus(area, 1);
        c.gtk_widget_set_has_tooltip(area, 1);
        const cell_text = widget(c.gtk_text_new());
        c.gtk_widget_add_css_class(cell_text, "sheet-cell-editor");
        c.gtk_widget_set_visible(cell_text, 0);
        const overlay = widget(c.gtk_overlay_new());
        c.gtk_widget_set_overflow(overlay, c.GTK_OVERFLOW_HIDDEN);
        c.gtk_overlay_set_child(@ptrCast(overlay), area);
        c.gtk_overlay_add_overlay(@ptrCast(overlay), cell_text);

        const hbar = c.gtk_adjustment_new(0, 0, 1, 1, 1, 1).?;
        const vbar = c.gtk_adjustment_new(0, 0, 1, 1, 1, 1).?;
        const hscroll = widget(c.gtk_scrollbar_new(c.GTK_ORIENTATION_HORIZONTAL, hbar));
        const vscroll = widget(c.gtk_scrollbar_new(c.GTK_ORIENTATION_VERTICAL, vbar));
        c.gtk_widget_add_css_class(hscroll, "sheet-scroll");
        c.gtk_widget_add_css_class(vscroll, "sheet-scroll");
        const corner = widget(c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0));
        c.gtk_widget_add_css_class(corner, "sheet-scroll-corner");
        const body = widget(c.gtk_grid_new());
        c.gtk_widget_add_css_class(body, "sheet-body");
        c.gtk_widget_set_vexpand(body, 1);
        c.gtk_grid_attach(@ptrCast(body), overlay, 0, 0, 1, 1);
        c.gtk_grid_attach(@ptrCast(body), vscroll, 1, 0, 1, 1);
        c.gtk_grid_attach(@ptrCast(body), hscroll, 0, 1, 1, 1);
        c.gtk_grid_attach(@ptrCast(body), corner, 1, 1, 1, 1);

        // Status bar
        const status = widget(c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0));
        c.gtk_widget_add_css_class(status, "sheet-status");
        const mode = widget(c.gtk_label_new("READY"));
        c.gtk_widget_add_css_class(mode, "sheet-mode");
        const notice = widget(c.gtk_label_new(""));
        c.gtk_widget_add_css_class(notice, "sheet-notice");
        c.gtk_widget_set_hexpand(notice, 1);
        c.gtk_label_set_xalign(@ptrCast(notice), 0);
        c.gtk_label_set_ellipsize(@ptrCast(notice), c.PANGO_ELLIPSIZE_END);
        const sum = statLabel();
        const average = statLabel();
        const count = statLabel();
        const size = statLabel();
        for ([_]*c.GtkWidget{ mode, notice, sum, average, count, size }) |child| c.gtk_box_append(@ptrCast(status), child);

        for ([_]*c.GtkWidget{ bar, row, body, status }) |child| c.gtk_box_append(@ptrCast(root), child);
        c.gtk_window_set_child(window, root);

        // Context menu. Its actions live on the canvas under the name "sheet".
        const actions = c.g_simple_action_group_new();
        defer c.g_object_unref(actions);
        const model = c.g_menu_new();
        defer c.g_object_unref(model);
        var section = c.g_menu_new();
        inline for (menu_items) |entry| {
            if (entry.rule) {
                c.g_menu_append_section(model, null, @ptrCast(@alignCast(section)));
                c.g_object_unref(section);
                section = c.g_menu_new();
            }
            const action = c.g_simple_action_new(entry.action.ptr, null);
            defer c.g_object_unref(action);
            self.connections.connect(action, "activate", menuHandler(entry.item), self);
            c.g_action_map_add_action(@ptrCast(actions), @ptrCast(action));
            c.g_menu_append(section, entry.label, "sheet." ++ entry.action);
        }
        c.g_menu_append_section(model, null, @ptrCast(@alignCast(section)));
        c.g_object_unref(section);
        c.gtk_widget_insert_action_group(area, "sheet", @ptrCast(actions));
        const menu = widget(c.gtk_popover_menu_new_from_model(@ptrCast(@alignCast(model))));
        c.gtk_widget_add_css_class(menu, "sheet-menu");
        c.gtk_popover_set_has_arrow(@ptrCast(menu), 0);
        c.gtk_widget_set_halign(menu, c.GTK_ALIGN_START);
        c.gtk_widget_set_parent(menu, area);

        // The File menu. Its actions live on the root under the name "file".
        const file_actions = c.g_simple_action_group_new();
        defer c.g_object_unref(file_actions);
        const file_model = c.g_menu_new();
        defer c.g_object_unref(file_model);
        section = c.g_menu_new();
        inline for (file_items) |entry| {
            if (entry.rule) {
                c.g_menu_append_section(file_model, null, @ptrCast(@alignCast(section)));
                c.g_object_unref(section);
                section = c.g_menu_new();
            }
            const action = c.g_simple_action_new(entry.action.ptr, null);
            defer c.g_object_unref(action);
            self.connections.connect(action, "activate", fileHandler(entry.item), self);
            c.g_action_map_add_action(@ptrCast(file_actions), @ptrCast(action));
            const line = c.g_menu_item_new(entry.label, "file." ++ entry.action);
            defer c.g_object_unref(line);
            if (entry.keys) |keys| c.g_menu_item_set_attribute(line, "accel", "s", keys);
            c.g_menu_append_item(section, line);
        }
        c.g_menu_append_section(file_model, null, @ptrCast(@alignCast(section)));
        c.g_object_unref(section);
        c.gtk_widget_insert_action_group(root, "file", @ptrCast(file_actions));
        c.gtk_menu_button_set_menu_model(@ptrCast(file), @ptrCast(@alignCast(file_model)));

        self.widgets = .{
            .window = window,
            .root = root,
            .area = area,
            .overlay = overlay,
            .cell_text = cell_text,
            .name = name,
            .formula = formula,
            .hbar = hbar,
            .vbar = vbar,
            .file = file,
            .undo = undo,
            .redo = redo,
            .menu = menu,
            .bold = bold,
            .italic = italic,
            .underline = underline,
            .number_format = number_format,
            .theme = theme,
            .mode = mode,
            .notice = notice,
            .sum = sum,
            .average = average,
            .count = count,
            .size = size,
        };

        const on = &self.connections;
        on.connect(root, "destroy", onDestroy, self);
        on.connect(c.gtk_menu_button_get_popover(@ptrCast(file)).?, "closed", onFileMenuClosed, self);
        on.connect(undo, "clicked", onUndo, self);
        on.connect(redo, "clicked", onRedo, self);
        on.connect(bold, "toggled", onBold, self);
        on.connect(italic, "toggled", onItalic, self);
        on.connect(underline, "toggled", onUnderline, self);
        on.connect(number_format, "notify::selected", onNumberFormat, self);
        on.connect(theme, "clicked", onTheme, self);
        on.connect(name, "activate", onGoTo, self);
        on.connect(name, "changed", onNameChanged, self);
        on.connect(formula, "changed", onFormulaChanged, self);
        on.connect(cell_text, "changed", onCellTextChanged, self);
        on.connect(overlay, "get-child-position", onPlaceEditor, self);
        on.connect(area, "resize", onResize, self);
        on.connect(area, "query-tooltip", onTooltip, self);
        on.connect(area, "notify::has-focus", onFocusChanged, self);
        on.connect(hbar, "value-changed", onScrollbar, self);
        on.connect(vbar, "value-changed", onScrollbar, self);
        c.gtk_drawing_area_set_draw_func(@ptrCast(area), onDraw, self, null);

        // The File keys come first, whatever has the focus.
        const file_keys = c.gtk_event_controller_key_new();
        c.gtk_event_controller_set_propagation_phase(file_keys, c.GTK_PHASE_CAPTURE);
        on.connect(file_keys, "key-pressed", onRootKey, self);
        c.gtk_widget_add_controller(root, file_keys);

        const keys = c.gtk_event_controller_key_new();
        on.connect(keys, "key-pressed", onGridKey, self);
        c.gtk_widget_add_controller(area, keys);

        const drag = c.gtk_gesture_drag_new();
        c.gtk_gesture_single_set_button(@ptrCast(drag), 1);
        on.connect(drag, "drag-begin", onDragBegin, self);
        on.connect(drag, "drag-update", onDragUpdate, self);
        on.connect(drag, "drag-end", onDragEnd, self);
        c.gtk_widget_add_controller(area, @ptrCast(drag));

        const click = c.gtk_gesture_click_new();
        c.gtk_gesture_single_set_button(@ptrCast(click), 1);
        on.connect(click, "pressed", onPressed, self);
        on.connect(click, "released", onReleased, self);
        c.gtk_widget_add_controller(area, @ptrCast(click));

        const right = c.gtk_gesture_click_new();
        c.gtk_gesture_single_set_button(@ptrCast(right), 3);
        on.connect(right, "pressed", onMenuPress, self);
        c.gtk_widget_add_controller(area, @ptrCast(right));

        const motion = c.gtk_event_controller_motion_new();
        on.connect(motion, "motion", onMotion, self);
        c.gtk_widget_add_controller(area, motion);

        const scroll = c.gtk_event_controller_scroll_new(c.GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES | c.GTK_EVENT_CONTROLLER_SCROLL_KINETIC);
        on.connect(scroll, "scroll", onScroll, self);
        c.gtk_widget_add_controller(area, scroll);

        // Both editors answer Enter, Tab and Escape before their own text handling does.
        for ([_]*c.GtkWidget{ cell_text, formula }) |field| {
            const field_keys = c.gtk_event_controller_key_new();
            c.gtk_event_controller_set_propagation_phase(field_keys, c.GTK_PHASE_CAPTURE);
            on.connect(field_keys, "key-pressed", onEditKey, self);
            c.gtk_widget_add_controller(field, field_keys);
        }
        // Text that would not fit whole is turned away rather than cut short.
        on.connect(cell_text, "insert-text", onInsertText, self);
        if (c.gtk_editable_get_delegate(@ptrCast(formula))) |inner| on.connect(inner, "insert-text", onInsertText, self);
        on.connect(c.gtk_widget_get_clipboard(area), "changed", onClipboardChanged, self);
        const bar_focus = c.gtk_event_controller_focus_new();
        on.connect(bar_focus, "enter", onFormulaFocus, self);
        c.gtk_widget_add_controller(formula, bar_focus);
        const cell_focus = c.gtk_event_controller_focus_new();
        on.connect(cell_focus, "enter", onCellFocus, self);
        c.gtk_widget_add_controller(cell_text, cell_focus);
        // The name box explains itself when the pointer arrives, not while it is typed in.
        const name_hover = c.gtk_event_controller_motion_new();
        on.connect(name_hover, "enter", onNameHover, self);
        c.gtk_widget_add_controller(name, name_hover);

        // Follow the desktop's light or dark preference until the user chooses.
        self.dark.set(systemDark()) catch {};
        _ = c.gtk_widget_grab_focus(area);
    }

    const color_scheme = "gtk-interface-color-scheme";
    const prefer_dark = "gtk-application-prefer-dark-theme";

    /// Newer GTK replaces the dark-theme switch with a colour scheme, and warns about the old one.
    fn hasColorScheme(settings: *c.GtkSettings) bool {
        const instance: *c.GTypeInstance = @ptrCast(@alignCast(settings));
        return c.g_object_class_find_property(@ptrCast(@alignCast(instance.g_class)), color_scheme) != null;
    }

    fn systemDark() bool {
        const settings = c.gtk_settings_get_default() orelse return false;
        if (hasColorScheme(settings)) {
            var scheme: c_int = 0;
            c.g_object_get(settings, color_scheme, &scheme, @as(?*anyopaque, null));
            return scheme == c.GTK_INTERFACE_COLOR_SCHEME_DARK;
        }
        var dark: c.gboolean = 0;
        c.g_object_get(settings, prefer_dark, &dark, @as(?*anyopaque, null));
        return dark != 0;
    }

    fn toolButton(icon: [*:0]const u8, fallback: [*:0]const u8, tip: [*:0]const u8) *c.GtkWidget {
        const theme = c.gtk_icon_theme_get_for_display(c.gdk_display_get_default());
        const button = widget(if (c.gtk_icon_theme_has_icon(theme, icon) != 0)
            c.gtk_button_new_from_icon_name(icon)
        else
            c.gtk_button_new_with_label(fallback));
        c.gtk_widget_add_css_class(button, "sheet-tool");
        c.gtk_widget_set_tooltip_text(button, tip);
        c.gtk_widget_set_focus_on_click(button, 0);
        c.gtk_accessible_update_property(@ptrCast(button), c.GTK_ACCESSIBLE_PROPERTY_LABEL, fallback, @as(c_int, -1));
        return button;
    }

    fn styleToggle(text: [*:0]const u8, class: [*:0]const u8, tip: [*:0]const u8) *c.GtkWidget {
        const button = widget(c.gtk_toggle_button_new_with_label(text));
        c.gtk_widget_add_css_class(button, "sheet-tool");
        c.gtk_widget_add_css_class(button, class);
        c.gtk_widget_set_tooltip_text(button, tip);
        c.gtk_widget_set_focus_on_click(button, 0);
        return button;
    }

    fn separator() *c.GtkWidget {
        const line = widget(c.gtk_separator_new(c.GTK_ORIENTATION_VERTICAL));
        c.gtk_widget_add_css_class(line, "sheet-divider");
        return line;
    }

    fn statLabel() *c.GtkWidget {
        const label = widget(c.gtk_label_new(""));
        c.gtk_widget_add_css_class(label, "sheet-stat");
        c.gtk_label_set_ellipsize(@ptrCast(label), c.PANGO_ELLIPSIZE_END);
        return label;
    }

    fn onFormatSetup(_: ?*c.GtkSignalListItemFactory, item: ?*c.GtkListItem, _: ?*anyopaque) callconv(.c) void {
        const label = c.gtk_label_new(null);
        c.gtk_label_set_xalign(@ptrCast(label), 0);
        c.gtk_label_set_ellipsize(@ptrCast(label), c.PANGO_ELLIPSIZE_END);
        c.gtk_list_item_set_child(item, label);
    }

    fn onFormatBind(_: ?*c.GtkSignalListItemFactory, item: ?*c.GtkListItem, _: ?*anyopaque) callconv(.c) void {
        c.gtk_label_set_text(@ptrCast(c.gtk_list_item_get_child(item)), c.gtk_string_object_get_string(@ptrCast(c.gtk_list_item_get_item(item))));
    }

    // Reactive effects

    fn react(self: *GridView) !void {
        self.totals = try g.Memo(Totals).new(self.owner, self, computeTotals);
        _ = try g.RenderEffect.new(self.owner, self, frameEffect);
        _ = try g.RenderEffect.new(self.owner, self, selectionEffect);
        _ = try g.RenderEffect.new(self.owner, self, statusEffect);
        _ = try g.RenderEffect.new(self.owner, self, themeEffect);
        _ = try g.RenderEffect.new(self.owner, self, titleEffect);
    }

    /// What a cell shows. A literal is its own value whatever the engine
    /// says. A formula the engine failed on shows an explicit failure, never
    /// its own source text passed off as a result.
    fn readValue(self: *GridView, at: t.Address, cell: t.Cell) Read {
        const value = self.engine.value(at) catch |err| {
            const repeat = if (self.logged) |last| std.meta.eql(last.at, at) and last.err == err else false;
            if (!repeat) {
                var name: [vp.max_cell_label]u8 = undefined;
                log.warn("the engine could not give a value for {s}: {t}", .{ vp.cellLabel(&name, at.cell), err });
                self.logged = .{ .at = at, .err = err };
            }
            return switch (cell.content) {
                .literal => |literal| .{ .value = literal },
                .formula => .{ .value = .{ .err = .{ .code = .value } }, .failure = err },
            };
        };
        return .{ .value = value };
    }

    /// What the tooltip and the screen reader say about the error a cell
    /// shows, or null when it shows none. A formula that could not be read is
    /// said to be just that, not a value of the wrong type.
    pub fn errorNote(self: *GridView, buf: []u8, at: t.CellCoord) ?[:0]const u8 {
        const where = self.address(at);
        const cell = self.grid.read(where) catch return null;
        const read = self.readValue(where, cell);
        if (read.failure) |err| {
            return std.fmt.bufPrintSentinel(buf, failed_label ++ "  This cell could not be calculated ({t}). Its formula is unchanged.", .{err}, 0) catch null;
        }
        if (read.value != .err) return null;
        const code = read.value.err.code;
        if (cell.content == .formula) {
            if (self.engine.syntaxError(where) catch null) |err| {
                return std.fmt.bufPrintSentinel(buf, "{s}  This formula could not be read: {s}.", .{ code.label(), ed.syntaxMessage(err) }, 0) catch null;
            }
        }
        var name: [vp.max_cell_label]u8 = undefined;
        if (read.value.err.origin) |origin| {
            if (!std.meta.eql(origin, where)) {
                return std.fmt.bufPrintSentinel(buf, "{s}  {s}\nIt starts in cell {s}.", .{ code.label(), code.explanation(), vp.cellLabel(&name, origin.cell) }, 0) catch null;
            }
        }
        return std.fmt.bufPrintSentinel(buf, "{s}  {s}", .{ code.label(), code.explanation() }, 0) catch null;
    }

    /// Sum, Average and Count for the selection, however large: the engine
    /// walks only the cells that hold something.
    pub fn selectionTotals(self: *GridView) Totals {
        const range = self.viewport.selection.range(self.viewport.sheet);
        const summary = self.engine.rangeSummary(range) catch |err| {
            log.warn("the selection could not be totalled: {t}", .{err});
            return .{ .cells = range.count(), .failed = err };
        };
        return .{
            .sum = summary.sum,
            .average = summary.average,
            .numbers = summary.numeric_count,
            .filled = summary.count,
            .cells = range.count(),
            .has_error = summary.has_error,
        };
    }

    fn computeTotals(self: *GridView) anyerror!Totals {
        try self.selected.track();
        try self.document.track();
        return self.selectionTotals();
    }

    fn frameEffect(self: *GridView) anyerror!void {
        try self.layout.track();
        try self.document.track();
        const w = self.widgets orelse return;
        const v = &self.viewport;
        const frame = &self.frame;
        _ = frame.arena.reset(.retain_capacity);
        frame.* = .{ .arena = frame.arena };
        const arena = frame.arena.allocator();

        var cols: std.ArrayList(vp.Span) = .empty;
        var spans = v.visibleCols();
        while (spans.next()) |span| {
            if (cols.items.len == max_spans) break;
            try cols.append(arena, span);
        }
        var rows: std.ArrayList(vp.Span) = .empty;
        spans = v.visibleRows();
        while (spans.next()) |span| {
            if (rows.items.len == max_spans) break;
            try rows.append(arena, span);
        }
        var cells: std.ArrayList(Shown) = .empty;
        var buf: [display_max]u8 = undefined;
        for (rows.items, 0..) |row, ri| {
            for (cols.items, 0..) |col, ci| {
                const at = self.address(.{ .row = row.index, .col = @intCast(col.index) });
                const cell = self.grid.read(at) catch continue;
                const read = self.readValue(at, cell);
                const value = read.value;
                if (value == .blank and std.meta.eql(cell.format, t.Format{})) continue;
                var text = if (read.failure != null) failed_label else ed.prefix(displayText(&buf, value, cell.format), shown_bytes);
                // Bytes that are not text would make Pango complain on every frame.
                if (!std.unicode.utf8ValidateSlice(text)) text = "\u{FFFD}";
                try cells.append(arena, .{
                    .at = at.cell,
                    .col = @intCast(ci),
                    .row = @intCast(ri),
                    .text = try arena.dupe(u8, text),
                    .kind = switch (value) {
                        .number => .number,
                        .boolean => .boolean,
                        .date => .date,
                        .err => .err,
                        .blank, .text => .text,
                    },
                    .format = cell.format,
                });
            }
        }
        frame.cols = cols.items;
        frame.rows = rows.items;
        frame.cells = cells.items;

        self.syncing = true;
        defer self.syncing = false;
        const page_w = v.pageWidth();
        const page_h = v.pageHeight();
        // The scrollbars span what has been filled or reached plus one more
        // page, not all sixteen thousand columns and a million rows. Over the
        // whole sheet the thumb shrinks to a stub that reads as a stray mark
        // and cannot be aimed. Scrolling to the end of the bar reaches further.
        const used_w = @as(f64, @floatFromInt(v.cols.offset(@as(u32, self.extent.col) + 1))) - @as(f64, @floatFromInt(v.cols.offset(v.frozen_cols)));
        const used_h = @as(f64, @floatFromInt(v.rows.offset(self.extent.row + 1))) - @as(f64, @floatFromInt(v.rows.offset(v.frozen_rows)));
        const reach_w = @min(v.contentWidth(), @max(used_w, v.scroll_x + page_w) + page_w);
        const reach_h = @min(v.contentHeight(), @max(used_h, v.scroll_y + page_h) + page_h);
        c.gtk_adjustment_configure(w.hbar, v.scroll_x, 0, @max(reach_w, page_w), @floatFromInt(v.metrics.col_width), @max(page_w - 104, 104), page_w);
        c.gtk_adjustment_configure(w.vbar, v.scroll_y, 0, @max(reach_h, page_h), @floatFromInt(v.metrics.row_height), @max(page_h - 26, 26), page_h);
        if (self.editor.editing != null) c.gtk_widget_queue_allocate(w.overlay);
        c.gtk_widget_queue_draw(w.area);
    }

    fn selectionEffect(self: *GridView) anyerror!void {
        try self.selected.track();
        try self.document.track();
        const w = self.widgets orelse return;
        const sel = self.viewport.selection;
        self.syncing = true;
        defer self.syncing = false;

        var label: [2 * vp.max_cell_label + 2]u8 = undefined;
        const shown = vp.rangeLabel(label[0 .. 2 * vp.max_cell_label + 1], sel.range(self.viewport.sheet));
        label[shown.len] = 0;
        c.gtk_editable_set_text(@ptrCast(w.name), @ptrCast(shown.ptr));
        // A name too long for the box shows its beginning.
        c.gtk_editable_set_position(@ptrCast(w.name), 0);
        c.gtk_widget_remove_css_class(w.name, "error");
        c.gtk_widget_set_sensitive(w.undo, @intFromBool(self.doc().canUndo()));
        c.gtk_widget_set_sensitive(w.redo, @intFromBool(self.doc().canRedo()));

        const at = self.address(sel.active);
        const cell = self.grid.read(at) catch t.Cell{};
        // Its own arena: `scratch` belongs to user actions.
        var arena_state = std.heap.ArenaAllocator.init(self.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        if (self.editor.editing == null) {
            // Display only. Editing reads the cell again and refuses what it cannot hold whole.
            const source = ed.sourceText(arena, cell) catch "";
            c.gtk_editable_set_text(@ptrCast(w.formula), zText(arena, if (fitsField(source)) source else ed.prefix(source, shown_bytes)).ptr);
        }
        c.gtk_toggle_button_set_active(@ptrCast(w.bold), @intFromBool(cell.format.style.bold));
        c.gtk_toggle_button_set_active(@ptrCast(w.italic), @intFromBool(cell.format.style.italic));
        c.gtk_toggle_button_set_active(@ptrCast(w.underline), @intFromBool(cell.format.style.underline));
        for (number_formats, 0..) |entry, i| {
            if (entry.format == cell.format.number) c.gtk_drop_down_set_selected(@ptrCast(w.number_format), @intCast(i));
        }

        // What a screen reader hears: the address, what the cell shows, and its formula.
        var name: [vp.max_cell_label]u8 = undefined;
        var buf: [display_max]u8 = undefined;
        var note_buf: [320]u8 = undefined;
        const note: ?[:0]const u8 = self.errorNote(&note_buf, sel.active);
        const text = displayText(&buf, self.readValue(at, cell).value, cell.format);
        const spoken = std.fmt.allocPrintSentinel(arena, "{s}, {s}{s}{s}", .{
            vp.cellLabel(&name, sel.active),
            if (note) |said| said else if (text.len == 0) "blank" else ed.prefix(text, 200),
            if (cell.content == .formula) ", formula " else "",
            if (cell.content == .formula) ed.prefix(cell.content.formula, 200) else "",
        }, 0) catch "";
        c.gtk_accessible_update_property(@ptrCast(w.area), c.GTK_ACCESSIBLE_PROPERTY_LABEL, spoken.ptr, @as(c_int, -1));
        c.gtk_widget_queue_draw(w.area);
    }

    fn statusEffect(self: *GridView) anyerror!void {
        try self.status.track();
        const memo = self.totals orelse return;
        const totals = try memo.get();
        const w = self.widgets orelse return;

        const editing = self.editor.editing != null;
        c.gtk_label_set_text(@ptrCast(w.mode), if (editing) "EDIT" else "READY");
        if (editing) c.gtk_widget_add_css_class(w.mode, "editing") else c.gtk_widget_remove_css_class(w.mode, "editing");

        var buf: [500]u8 = undefined;
        const notice = std.fmt.bufPrintSentinel(&buf, "{s}", .{self.notice.buf[0..self.notice.len]}, 0) catch "";
        c.gtk_label_set_text(@ptrCast(w.notice), notice.ptr);
        c.gtk_widget_set_tooltip_text(w.notice, if (notice.len == 0) null else notice.ptr);
        if (self.notice.bad and notice.len > 0) c.gtk_widget_add_css_class(w.notice, "bad") else c.gtk_widget_remove_css_class(w.notice, "bad");

        // Totals appear once there is something to total: more than one cell, with a number among them.
        const several = totals.cells > 1;
        const numeric = several and totals.failed == null and totals.numbers > 0;
        var digits: [display_max]u8 = undefined;
        if (numeric) {
            setStat(w.sum, if (totals.has_error) "Sum without errors" else "Sum", grouped(&digits, totals.sum));
            setStat(w.average, "Average", grouped(&digits, totals.average orelse 0));
            setStat(w.count, "Count", grouped(&digits, @floatFromInt(totals.numbers)));
        }
        c.gtk_widget_set_visible(w.sum, @intFromBool(numeric));
        c.gtk_widget_set_visible(w.average, @intFromBool(numeric));
        c.gtk_widget_set_visible(w.count, @intFromBool(numeric));
        c.gtk_widget_set_tooltip_text(w.sum, if (totals.has_error) "Cells that show an error are left out of the sum and the average." else null);
        c.gtk_widget_set_tooltip_text(w.count, "How many of the selected cells hold a number");
        if (several) setStat(w.size, "Cells", grouped(&digits, @floatFromInt(totals.cells)));
        c.gtk_widget_set_visible(w.size, @intFromBool(several));
        c.gtk_widget_set_tooltip_text(w.size, if (totals.failed != null) "Sum, Average and Count could not be worked out for this selection." else null);
    }

    fn setStat(label: *c.GtkWidget, caption: []const u8, value: []const u8) void {
        var buf: [200]u8 = undefined;
        const markup = std.fmt.bufPrintSentinel(&buf, "<span alpha=\"62%\">{s}</span>  {s}", .{ caption, value }, 0) catch return;
        c.gtk_label_set_markup(@ptrCast(label), markup.ptr);
    }

    /// A number as the status bar shows it: thousands grouped, and rounded to
    /// four decimals unless that would hide a small value altogether.
    fn grouped(buf: *[display_max]u8, number: f64) []const u8 {
        var plain: [ed.number_text_max]u8 = undefined;
        var text = ed.numberText(&plain, number, .shown);
        var rounded: [400]u8 = undefined;
        if (@abs(number) >= 0.0001 and @abs(number) < 1e15) {
            if (std.fmt.float.render(&rounded, number, .{ .mode = .decimal, .precision = 4 })) |fixed| {
                const trimmed = std.mem.trimEnd(u8, std.mem.trimEnd(u8, fixed, "0"), ".");
                if (trimmed.len < text.len) text = trimmed;
            } else |_| {}
        }
        if (std.mem.indexOfScalar(u8, text, 'E') != null or !std.math.isFinite(number)) return std.fmt.bufPrint(buf, "{s}", .{text}) catch "";
        var out: std.Io.Writer = .fixed(buf);
        var digits = text;
        if (digits[0] == '-') {
            out.writeByte('-') catch return "";
            digits = digits[1..];
        }
        const whole = std.mem.indexOfScalar(u8, digits, '.') orelse digits.len;
        for (digits[0..whole], 0..) |digit, i| {
            if (i > 0 and (whole - i) % 3 == 0) out.writeByte(',') catch return "";
            out.writeByte(digit) catch return "";
        }
        out.writeAll(digits[whole..]) catch return "";
        return out.buffered();
    }

    fn themeEffect(self: *GridView) anyerror!void {
        const dark = try self.dark.get();
        const w = self.widgets orelse return;
        if (dark) c.gtk_widget_add_css_class(w.root, "dark") else c.gtk_widget_remove_css_class(w.root, "dark");
        // Menus, tooltips and scrollbars belong to GTK's own theme, so it follows too.
        if (c.gtk_settings_get_default()) |settings| {
            if (hasColorScheme(settings)) {
                const scheme: c_int = if (dark) c.GTK_INTERFACE_COLOR_SCHEME_DARK else c.GTK_INTERFACE_COLOR_SCHEME_LIGHT;
                c.g_object_set(settings, color_scheme, scheme, @as(?*anyopaque, null));
            } else {
                c.g_object_set(settings, prefer_dark, @as(c.gboolean, @intFromBool(dark)), @as(?*anyopaque, null));
            }
        }
        // The button names the look that is on, and the tooltip says what a click does.
        c.gtk_button_set_label(@ptrCast(w.theme), if (dark) "\u{263E}  Dark theme" else "\u{2600}  Light theme");
        const tip: [*:0]const u8 = if (dark) "The dark theme is on. Click to switch to the light theme." else "The light theme is on. Click to switch to the dark theme.";
        c.gtk_widget_set_tooltip_text(w.theme, tip);
        c.gtk_accessible_update_property(@ptrCast(w.theme), c.GTK_ACCESSIBLE_PROPERTY_LABEL, tip, @as(c_int, -1));
        c.gtk_widget_queue_draw(w.area);
    }

    /// The file's name, with a dot in front while anything in it is unsaved.
    fn titleEffect(self: *GridView) anyerror!void {
        try self.file.track();
        try self.document.track();
        const w = self.widgets orelse return;
        var buf: [160]u8 = undefined;
        const title = std.fmt.bufPrintSentinel(&buf, "{s}{s} - Z-Kit Sheets", .{ if (self.isDirty()) "• " else "", self.fileName() }, 0) catch return;
        c.gtk_window_set_title(w.window, title.ptr);
    }

    // Drawing

    fn onDraw(_: ?*c.GtkDrawingArea, cr: ?*c.cairo_t, width: c_int, height: c_int, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return;
        var painter: Painter = .{
            .view = self,
            .cr = cr.?,
            .width = @floatFromInt(width),
            .height = @floatFromInt(height),
            .palette = if (self.dark.getUntracked() catch false) .dark else .light,
            .scale = deviceScale(w.area),
            .layout = c.gtk_widget_create_pango_layout(w.area, null).?,
            .focused = c.gtk_widget_has_focus(w.area) != 0 or self.editor.editing != null,
        };
        defer painter.deinit();
        painter.paint();
    }

    fn deviceScale(area: *c.GtkWidget) f64 {
        const native = c.gtk_widget_get_native(area) orelse return 1;
        const surface = c.gtk_native_get_surface(native) orelse return 1;
        return @max(1, c.gdk_surface_get_scale(surface));
    }

    // Starting and finishing an edit

    fn editorText(self: *GridView) []const u8 {
        const w = self.widgets orelse return "";
        return std.mem.span(@as([*:0]const u8, c.gtk_editable_get_text(@ptrCast(w.cell_text))));
    }

    /// Whether the edit fields can hold this text and hand it back unchanged.
    fn fitsField(text: []const u8) bool {
        if (text.len > edit_bytes or std.mem.indexOfScalar(u8, text, 0) != null) return false;
        return std.unicode.utf8ValidateSlice(text);
    }

    /// F2: opens the active cell with its current content.
    pub fn editInPlace(self: *GridView) void {
        self.beginEdit(.in_place, false);
    }

    /// Opens the active cell for editing: empty to type over it, or holding its
    /// current content. A cell the fields cannot hold whole is not opened at
    /// all, so it can never be saved back shorter than it was.
    fn beginEdit(self: *GridView, entry: ed.Entry, from_bar: bool) void {
        const w = self.widgets orelse return;
        if (self.editor.editing != null) return;
        self.cancelPaste();
        const at = self.address(self.viewport.selection.active);
        const arena = self.borrow();
        defer self.giveBack();
        const cell = self.grid.read(at) catch |err| return self.declineEdit(from_bar, err);
        const offered: []const u8 = if (entry == .replace) "" else ed.sourceText(arena, cell) catch |err| return self.declineEdit(from_bar, err);
        if (!fitsField(offered)) return self.declineEdit(from_bar, error.TooLongToEdit);
        const text = arena.dupeSentinel(u8, offered, 0) catch |err| return self.declineEdit(from_bar, err);
        self.edit_offered.clearRetainingCapacity();
        self.edit_offered.appendSlice(self.gpa, offered) catch |err| return self.declineEdit(from_bar, err);
        self.edit_has_offer = entry == .in_place;
        self.editor.beginAs(at, entry) catch return;
        self.typing_in_bar = from_bar;
        self.endPointing();
        {
            self.syncing = true;
            defer self.syncing = false;
            c.gtk_editable_set_text(@ptrCast(w.cell_text), text.ptr);
            const bar = std.mem.span(@as([*:0]const u8, c.gtk_editable_get_text(@ptrCast(w.formula))));
            if (!from_bar or !std.mem.eql(u8, bar, offered)) c.gtk_editable_set_text(@ptrCast(w.formula), text.ptr);
        }
        // The field must hand back exactly what it was given, or an untouched Enter would rewrite the cell.
        if (!std.mem.eql(u8, self.editorText(), offered)) {
            self.editor.cancel();
            return self.declineEdit(from_bar, error.TooLongToEdit);
        }
        self.viewport.select(.single(at.cell));
        self.viewport.ensureVisible(at.cell);
        const style = cell.format.style;
        if (style.bold) c.gtk_widget_add_css_class(w.cell_text, "bold") else c.gtk_widget_remove_css_class(w.cell_text, "bold");
        if (style.italic) c.gtk_widget_add_css_class(w.cell_text, "italic") else c.gtk_widget_remove_css_class(w.cell_text, "italic");
        c.gtk_widget_set_visible(w.cell_text, 1);
        c.gtk_widget_queue_allocate(w.overlay);
        if (!from_bar) {
            _ = c.gtk_widget_grab_focus(w.cell_text);
            c.gtk_editable_set_position(@ptrCast(w.cell_text), -1);
        }
        self.quiet();
        self.touch(self.status);
        self.touch(self.selected);
        self.touch(self.layout);
    }

    /// The cell stays as it is and the reason goes to the status bar.
    fn declineEdit(self: *GridView, from_bar: bool, err: anyerror) void {
        const w = self.widgets orelse return;
        if (err == error.TooLongToEdit) {
            self.say(true, "This cell is too long to edit here (the limit is {d} bytes), so it was left as it is.", .{edit_bytes});
            c.gtk_widget_error_bell(w.area);
        } else self.refuse("Edit", err);
        // The formula bar goes back to showing the cell, and the grid takes the keys again.
        if (from_bar) _ = c.gtk_widget_grab_focus(w.area);
        self.touch(self.selected);
    }

    fn closeEditor(self: *GridView) void {
        const w = self.widgets orelse return;
        self.endPointing();
        c.gtk_widget_set_visible(w.cell_text, 0);
        _ = c.gtk_widget_grab_focus(w.area);
        self.touch(self.status);
        self.touch(self.selected);
    }

    pub fn cancelEdit(self: *GridView) void {
        if (self.editor.editing == null) return;
        self.editor.cancel();
        self.closeEditor();
    }

    /// Enter without moving: true when no edit is left open. A refused commit
    /// keeps the edit and its text.
    pub fn commitEdit(self: *GridView) bool {
        self.edit_said = false;
        if (self.editor.editing == null) return true;
        const at = self.editor.editing.?;
        const range = t.Range.init(at.sheet, at.cell, at.cell);
        const offered: ?[]const u8 = if (self.edit_has_offer) self.edit_offered.items else null;
        const done = self.editor.commit(self.doc(), self.editorText(), offered, range, range) catch |err| {
            self.refuse("Edit", err);
            return false;
        };
        self.grow(at.cell);
        self.closeEditor();
        if (done.changed) {
            self.staleCut();
            self.touch(self.document);
        }
        self.landed("Edit", done.failure);
        if (self.notice.len == 0) {
            // A formula that cannot be read is stored as typed. Say what is wrong with it now.
            if (self.engine.syntaxError(at) catch null) |err| {
                self.say(true, "This formula could not be read: {s}. The cell shows #VALUE! until it is corrected.", .{ed.syntaxMessage(err)});
            } else if (done.kept) |kept| self.say(false, "{s}", .{kept.message()});
        }
        self.edit_said = self.notice.len != 0;
        return true;
    }

    // Pointing a formula at cells

    /// The field the open edit is being typed in.
    fn editField(self: *GridView, w: Widgets) *c.GtkEditable {
        return @ptrCast(if (self.typing_in_bar) w.formula else w.cell_text);
    }

    fn endPointing(self: *GridView) void {
        if (self.point_range != null) {
            if (self.widgets) |w| c.gtk_widget_queue_draw(w.area);
        }
        self.pointed = null;
        self.point_range = null;
    }

    /// Puts the name of the cells `from`..`to` into the formula being typed,
    /// at the caret, in place of the reference pointed last if the caret
    /// still follows it. False when no formula is waiting for a reference
    /// there, and then nothing is touched. The selection never moves.
    pub fn pointAt(self: *GridView, from: t.CellCoord, to: t.CellCoord) bool {
        const w = self.widgets orelse return false;
        if (self.editor.editing == null) return false;
        const field = self.editField(w);
        const raw: [*:0]const u8 = c.gtk_editable_get_text(field);
        const text = std.mem.span(raw);
        const caret = @intFromPtr(c.g_utf8_offset_to_pointer(raw, c.gtk_editable_get_position(field))) - @intFromPtr(raw);
        const range = t.Range.init(self.viewport.sheet, from, to);
        var label: [2 * vp.max_cell_label + 1]u8 = undefined;
        const arena = self.borrow();
        defer self.giveBack();
        const made = (ed.pointAt(arena, text, caret, self.pointed, vp.rangeLabel(&label, range)) catch return false) orelse return false;
        if (made.text.len > edit_bytes) {
            self.say(true, "A cell holds at most {d} bytes here, so nothing was added.", .{edit_bytes});
            return true;
        }
        const z = arena.dupeSentinel(u8, made.text, 0) catch return false;
        {
            self.syncing = true;
            defer self.syncing = false;
            c.gtk_editable_set_text(@ptrCast(w.cell_text), z.ptr);
            c.gtk_editable_set_text(@ptrCast(w.formula), z.ptr);
        }
        c.gtk_editable_set_position(field, @intCast(c.g_utf8_pointer_to_offset(z.ptr, z.ptr + made.span.end())));
        self.pointed = made.span;
        self.point_range = range;
        c.gtk_widget_queue_allocate(w.overlay);
        c.gtk_widget_queue_draw(w.area);
        return true;
    }

    fn grow(self: *GridView, at: t.CellCoord) void {
        self.extent.row = @max(self.extent.row, at.row);
        self.extent.col = @max(self.extent.col, at.col);
    }

    // Whole-step changes

    /// Submits one undo step and selects `after`. False when it was refused.
    /// The notice afterwards is the step's own: see `landed`.
    fn apply(self: *GridView, action: []const u8, changes: []const t.EditDelta.Change, after: vp.Selection) bool {
        const before = self.viewport.selection.range(self.viewport.sheet);
        var failure: ?anyerror = null;
        if (changes.len > 0) {
            const step = self.doc().submit(.{
                .changes = changes,
                .selection_before = before,
                .selection_after = after.range(self.viewport.sheet),
            }) catch |err| {
                self.refuse(action, err);
                return false;
            };
            failure = step.failure;
            for (changes) |change| {
                if (!ed.cellEql(change.after, .{})) self.grow(change.address.cell);
            }
            self.staleCut();
            self.touch(self.document);
        }
        self.viewport.select(after);
        self.touch(self.selected);
        self.landed(action, failure);
        return true;
    }

    /// Makes one change to every selected cell as one undo step.
    ///
    /// Clearing touches only cells that hold something, so it takes a whole
    /// column or the whole sheet. So does formatting when the selection is a
    /// whole row or column, or too large to give every empty cell a format of
    /// its own: then the filled cells are formatted, and the notice says so.
    fn editCells(self: *GridView, action: []const u8, edit: Edit) void {
        const range = self.viewport.selection.range(self.viewport.sheet);
        const arena = self.borrow();
        defer self.giveBack();
        var gather: Gather = .{ .arena = arena, .edit = edit };
        // A whole row or column is mostly empty by its nature, however few cells it counts.
        const whole = (range.first.row == 0 and range.last.row == vp.row_count - 1) or (range.first.col == 0 and range.last.col == vp.col_count - 1);
        const every = edit != .clear and !whole and range.count() <= format_every;
        if (every) {
            var cells = Cells.over(range);
            while (cells.next()) |at| {
                const before = self.grid.read(self.address(at)) catch continue;
                gather.visit(self.address(at), before) catch |err| return self.refuse(action, err);
            }
        } else {
            self.grid.forEachInRange(range, &gather, Gather.visit) catch |err| return self.refuse(action, err);
        }
        if (!self.apply(action, gather.changes.items, self.viewport.selection)) return;
        if (every or edit == .clear or self.notice.len != 0) return;
        if (gather.changes.items.len == 0) {
            self.say(false, "No filled cells to format. In a whole row, a whole column or a very large selection, empty cells keep their format.", .{});
        } else {
            var digits: [display_max]u8 = undefined;
            self.say(false, "Formatted the {s} filled cells. In a whole row, a whole column or a very large selection, empty cells keep their format.", .{grouped(&digits, @floatFromInt(gather.changes.items.len))});
        }
    }

    /// Delete: empties the selected cells and keeps their formats.
    pub fn clearContents(self: *GridView) void {
        self.editCells("Delete", .clear);
    }

    pub const StyleFlag = enum { bold, italic, underline };

    pub fn setStyle(self: *GridView, flag: StyleFlag, on: bool) void {
        self.editCells("Format", .{ .style = .{ .flag = flag, .on = on } });
        // A refusal leaves the button showing the cell as it still is.
        self.touch(self.selected);
    }

    fn toggleStyle(self: *GridView, flag: StyleFlag) void {
        if (!self.commitEdit()) return;
        const cell = self.grid.read(self.address(self.viewport.selection.active)) catch t.Cell{};
        const now = switch (flag) {
            .bold => cell.format.style.bold,
            .italic => cell.format.style.italic,
            .underline => cell.format.style.underline,
        };
        self.setStyle(flag, !now);
    }

    fn setNumberFormat(self: *GridView, number: t.NumberFormat) void {
        self.editCells("Format", .{ .number = number });
        self.touch(self.selected);
    }

    fn stepHistory(self: *GridView, forward: bool) void {
        if (!self.commitEdit()) return;
        const action: []const u8 = if (forward) "Redo" else "Undo";
        const stepped = (if (forward) self.doc().redo() else self.doc().undo()) catch |err| return self.refuse(action, err);
        const step = stepped orelse return self.say(false, "Nothing to {s}.", .{if (forward) "redo" else "undo"});
        const range = if (forward) step.delta.selection_after else step.delta.selection_before;
        self.viewport.select(.span(range.first, range.last));
        self.viewport.ensureVisible(range.first);
        self.staleCut();
        self.touch(self.document);
        self.touch(self.selected);
        self.touch(self.layout);
        self.landed(action, step.failure);
    }

    // Clipboard

    /// Remembers the selection as copied or cut. Putting it on the system clipboard is `copy`'s part.
    pub fn snapshotSelection(self: *GridView, is_cut: bool) !void {
        const range = self.viewport.selection.range(self.viewport.sheet);
        if (range.count() > bulk_cells) return error.TooLarge;
        var arena_state = std.heap.ArenaAllocator.init(self.gpa);
        errdefer arena_state.deinit();
        const arena = arena_state.allocator();

        var text: std.ArrayList(u8) = .empty;
        var offsets: std.ArrayList(u64) = .empty;
        var cells: std.ArrayList(t.Cell) = .empty;
        var values: std.ArrayList(t.Value) = .empty;
        var buf: [display_max]u8 = undefined;
        var offset: u64 = 0;
        var row = range.first.row;
        while (row <= range.last.row) : (row += 1) {
            var col: u32 = range.first.col;
            while (col <= range.last.col) : ({
                col += 1;
                offset += 1;
            }) {
                if (col > range.first.col) try text.append(arena, '\t');
                const at = self.address(.{ .row = row, .col = @intCast(col) });
                const cell = try self.grid.read(at);
                if (ed.cellEql(cell, .{})) continue;
                // A formula the engine failed on has no value to copy.
                const read = self.readValue(at, cell);
                if (read.failure) |err| return err;
                const value = read.value;
                try ed.appendTsvField(arena, &text, displayText(&buf, value, cell.format));
                try offsets.append(arena, offset);
                try cells.append(arena, try dupeCell(arena, cell));
                try values.append(arena, try dupeValue(arena, value));
            }
            try text.append(arena, '\n');
        }
        const made: Clip = .{
            .arena = arena_state,
            .text = try text.toOwnedSliceSentinel(arena, 0),
            .range = range,
            .offsets = offsets.items,
            .cells = cells.items,
            .values = values.items,
            .cut = is_cut,
        };
        self.forgetClip();
        self.clip = made;
        self.clip.?.arena = arena_state;
    }

    pub fn hasPendingCut(self: *const GridView) bool {
        return if (self.clip) |clip| clip.cut else false;
    }

    fn forgetClip(self: *GridView) void {
        if (self.clip) |*clip| clip.deinit();
        self.clip = null;
        if (self.widgets) |w| c.gtk_widget_queue_draw(w.area);
    }

    /// Any change to the workbook ends a pending cut: what was cut may no longer be what is there.
    fn staleCut(self: *GridView) void {
        if (self.hasPendingCut()) self.forgetClip();
    }

    fn copy(self: *GridView, is_cut: bool) void {
        const w = self.widgets orelse return;
        const action: []const u8 = if (is_cut) "Cut" else "Copy";
        self.snapshotSelection(is_cut) catch |err| return self.refuse(action, err);
        const clip = &self.clip.?;
        const clipboard = c.gtk_widget_get_clipboard(w.area);
        c.gdk_clipboard_set_text(clipboard, clip.text.ptr);
        if (c.gdk_clipboard_get_content(clipboard)) |provider| clip.provider = @ptrCast(@alignCast(c.g_object_ref(provider)));
        var label: [2 * vp.max_cell_label + 1]u8 = undefined;
        self.say(false, "{s} {s}. {s}", .{
            if (is_cut) "Cut" else "Copied",
            vp.rangeLabel(&label, clip.range),
            if (is_cut) "Paste to move it; Esc to keep it here." else "",
        });
    }

    /// True while the system clipboard still holds what this view last put there.
    fn ownsClipboard(self: *GridView) bool {
        const w = self.widgets orelse return false;
        const clip = self.clip orelse return false;
        const provider = clip.provider orelse return false;
        return c.gdk_clipboard_get_content(c.gtk_widget_get_clipboard(w.area)) == provider;
    }

    /// Another copy, here or in another application, retires ours.
    fn onClipboardChanged(_: ?*c.GdkClipboard, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const clip = self.clip orelse return;
        if (clip.provider != null and !self.ownsClipboard()) self.forgetClip();
    }

    fn dupeValue(arena: std.mem.Allocator, value: t.Value) !t.Value {
        return switch (value) {
            .text => |text| .{ .text = try arena.dupe(u8, text) },
            else => value,
        };
    }

    fn dupeCell(arena: std.mem.Allocator, cell: t.Cell) !t.Cell {
        return .{
            .format = cell.format,
            .content = switch (cell.content) {
                .formula => |source| .{ .formula = try arena.dupe(u8, source) },
                .literal => |value| .{ .literal = try dupeValue(arena, value) },
            },
        };
    }

    fn paste(self: *GridView, values_only: bool) void {
        const w = self.widgets orelse return;
        self.cancelPaste();
        if (self.ownsClipboard()) return self.pasteOwn(values_only) catch |err| self.refuse("Paste", err);
        // Someone else's text arrives later. Where it lands is fixed now, not when it arrives.
        self.paste_cancel = c.g_cancellable_new();
        self.paste_target = self.viewport.selection.range(self.viewport.sheet);
        self.paste_values = values_only;
        c.gdk_clipboard_read_text_async(c.gtk_widget_get_clipboard(w.area), self.paste_cancel, onPasteText, self);
    }

    /// Esc, a new edit or closing the view withdraws a read that has not landed.
    fn cancelPaste(self: *GridView) void {
        const cancel = self.paste_cancel orelse return;
        c.g_cancellable_cancel(cancel);
        c.g_object_unref(cancel);
        self.paste_cancel = null;
    }

    fn onPasteText(source: ?*c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        var failure: ?*c.GError = null;
        const text = c.gdk_clipboard_read_text_finish(@ptrCast(source), result, &failure);
        defer c.g_free(text);
        if (failure) |err| {
            const canceled = c.g_error_matches(err, c.g_io_error_quark(), c.G_IO_ERROR_CANCELLED) != 0;
            c.g_error_free(err);
            // A cancelled read may arrive after the view has gone, so it touches nothing.
            if (canceled) return;
        }
        const self: *GridView = @ptrCast(@alignCast(data));
        if (self.widgets == null) return;
        // Only the read this view is still waiting for may write.
        const cancel = self.paste_cancel orelse return;
        c.g_object_unref(cancel);
        self.paste_cancel = null;
        if (text == null) return self.say(true, "Nothing was pasted: the clipboard holds no text.", .{});
        self.pasteForeign(std.mem.span(@as([*:0]const u8, text)), self.paste_target) catch |err| self.refuse("Paste", err);
    }

    fn reveal(self: *GridView, after: vp.Selection) void {
        self.viewport.ensureVisible(after.cursor);
        self.viewport.ensureVisible(after.anchor);
        self.touch(self.layout);
    }

    /// Pastes this view's own copy at the selection: contents, formulas and
    /// formats, or values alone.
    ///
    /// A copy shifts each formula's unlocked references by the distance
    /// pasted. A cut is a move, and a move changes no formula's meaning: the
    /// moved formulas keep their references, and every formula in the
    /// workbook that referred to a moved cell now names its new place. The
    /// paste, the emptied source and those rewritten formulas are one undo step.
    pub fn pasteOwn(self: *GridView, values_only: bool) !void {
        const clip = if (self.clip) |*held| held else return error.NothingCopied;
        const arena = self.borrow();
        defer self.giveBack();
        const target = self.viewport.selection.range(self.viewport.sheet);
        const rows: u64 = clip.range.last.row - clip.range.first.row + 1;
        const cols: u64 = clip.range.last.col - clip.range.first.col + 1;

        if (clip.cut) {
            // A move is only safe if the cells are still what was cut.
            var walker: ClipWalker = .{ .offsets = clip.offsets, .cols = cols };
            var source = Cells.over(clip.range);
            while (source.next()) |at| {
                const entry = walker.find(at.row - clip.range.first.row, at.col - clip.range.first.col);
                const expected: t.Cell = if (entry) |i| clip.cells[i] else .{};
                if (!ed.cellEql(try self.grid.read(.{ .sheet = clip.range.sheet, .cell = at }), expected)) {
                    self.forgetClip();
                    return error.CutChanged;
                }
            }
        }

        // A selection that is a whole number of copies is filled with them.
        const t_rows: u64 = target.last.row - target.first.row + 1;
        const t_cols: u64 = target.last.col - target.first.col + 1;
        const tiles = !clip.cut and t_rows % rows == 0 and t_cols % cols == 0;
        const out_rows = if (tiles) t_rows else rows;
        const out_cols = if (tiles) t_cols else cols;
        const last = try t.CellCoord.init(target.first.row + out_rows - 1, target.first.col + out_cols - 1);
        if (out_rows * out_cols > bulk_cells) return error.TooLarge;
        const dest = t.Range.init(target.sheet, target.first, last);
        // References follow a move within one sheet. Across sheets they would
        // need a sheet name they do not have, and a paste back onto the cut
        // cells moves nothing.
        const d_row = @as(i64, dest.first.row) - clip.range.first.row;
        const d_col = @as(i64, dest.first.col) - clip.range.first.col;
        const shift: ?ed.Move = if (clip.cut and clip.range.sheet == dest.sheet and (d_row != 0 or d_col != 0))
            .{ .from = clip.range, .d_row = d_row, .d_col = d_col }
        else
            null;

        var changes: std.ArrayList(t.EditDelta.Change) = .empty;
        var walker: ClipWalker = .{ .offsets = clip.offsets, .cols = cols };
        var r: u64 = 0;
        while (r < out_rows) : (r += 1) {
            var col: u64 = 0;
            while (col < out_cols) : (col += 1) {
                const entry = walker.find(r % rows, col % cols);
                const at = self.address(.{ .row = @intCast(target.first.row + r), .col = @intCast(target.first.col + col) });
                const before = try self.grid.read(at);
                if (clip.cut) try self.bindingsHold(arena, at, before);
                var cell: t.Cell = if (entry) |i| clip.cells[i] else .{};
                if (values_only) {
                    cell = .{ .content = .{ .literal = if (entry) |i| clip.values[i] else .blank }, .format = before.format };
                } else if (cell.content == .formula) {
                    const from: t.Address = .{ .sheet = clip.range.sheet, .cell = .{
                        .row = @intCast(clip.range.first.row + r % rows),
                        .col = @intCast(clip.range.first.col + col % cols),
                    } };
                    cell.content = .{ .formula = if (clip.cut)
                        (if (shift) |by| try ed.retargetFormula(arena, cell.content.formula, from.sheet, self.grid.sheetBindings(from), self.grid, by) else cell.content.formula)
                    else
                        try ed.shiftFormula(arena, cell.content.formula, @as(i64, at.cell.row) - from.cell.row, @as(i64, at.cell.col) - from.cell.col) };
                }
                if (!ed.cellEql(before, cell)) try changes.append(arena, .{ .address = at, .before = before, .after = cell });
            }
        }
        const after: vp.Selection = .span(dest.first, dest.last);
        if (!clip.cut) {
            if (self.apply("Paste", changes.items, after)) self.reveal(after);
            return;
        }
        // The move is one step: the source empties only if the paste lands.
        var source = Cells.over(clip.range);
        while (source.next()) |at| {
            const from: t.Address = .{ .sheet = clip.range.sheet, .cell = at };
            try self.bindingsHold(arena, from, try self.grid.read(from));
            if (clip.range.sheet == dest.sheet and inside(dest, at)) continue;
            const before = try self.grid.read(from);
            if (!ed.cellEql(before, .{})) try changes.append(arena, .{ .address = .{ .sheet = clip.range.sheet, .cell = at }, .before = before, .after = .{} });
        }
        // Every other formula that referred to a moved cell follows it. Those
        // inside the source moved with it above, and those under the paste are gone.
        if (shift) |by| {
            for (self.grid.populatedAddresses()) |at| {
                const before = try self.grid.read(at);
                if (before.content != .formula) continue;
                if (at.sheet == dest.sheet and inside(dest, at.cell)) continue;
                if (at.sheet == clip.range.sheet and inside(clip.range, at.cell)) continue;
                const written = before.content.formula;
                const rewritten = try ed.retargetFormula(arena, written, at.sheet, self.grid.sheetBindings(at), self.grid, by);
                if (rewritten.ptr == written.ptr) continue;
                try self.bindingsHold(arena, at, before);
                try changes.append(arena, .{ .address = at, .before = before, .after = .{ .content = .{ .formula = rewritten }, .format = before.format } });
            }
        }
        // The changes borrow the clip, so it is set aside rather than freed until they are applied.
        var taken = self.clip.?;
        self.clip = null;
        if (self.apply("Paste", changes.items, after)) {
            taken.deinit();
            self.reveal(after);
        } else {
            // Refused: the cut is still pending and its source untouched.
            self.clip = taken;
        }
    }

    /// A cut stores formulas again: the moved ones in a new place, the ones
    /// that referred to them with new text, and on undo all of them once
    /// more. The grid binds a formula's sheet names afresh each time, so the
    /// move is refused whole when that would bind any of them differently.
    fn bindingsHold(self: *GridView, arena: std.mem.Allocator, at: t.Address, cell: t.Cell) !void {
        if (cell.content != .formula) return;
        if (!try ed.bindingsHold(arena, cell.content.formula, self.grid.sheetBindings(at), self.grid)) return error.StaleSheetName;
    }

    /// Pastes text from elsewhere with its top-left cell at `target`. Every
    /// field is a literal: nothing from outside becomes a formula.
    pub fn pasteForeign(self: *GridView, text: []const u8, target: t.Range) !void {
        const arena = self.borrow();
        defer self.giveBack();
        const rows = try ed.splitTsv(arena, text);
        if (rows.len == 0) return self.say(true, "Nothing was pasted: the clipboard holds no text.", .{});
        var width: usize = 0;
        for (rows) |fields| width = @max(width, fields.len);
        const last = try t.CellCoord.init(target.first.row + rows.len - 1, target.first.col + width - 1);
        if (rows.len * width > bulk_cells) return error.TooLarge;
        var changes: std.ArrayList(t.EditDelta.Change) = .empty;
        for (rows, 0..) |fields, r| {
            var col: usize = 0;
            while (col < width) : (col += 1) {
                const at = self.address(.{ .row = @intCast(target.first.row + r), .col = @intCast(target.first.col + col) });
                const before = try self.grid.read(at);
                const got = ed.recognizeLiteral(if (col < fields.len) fields[col] else "");
                var cell: t.Cell = .{ .content = got.content, .format = before.format };
                if (got.format) |format| {
                    if (cell.format.number == .general) cell.format.number = format;
                }
                if (!ed.cellEql(before, cell)) try changes.append(arena, .{ .address = at, .before = before, .after = cell });
            }
        }
        const after: vp.Selection = .span(target.first, last);
        if (self.apply("Paste", changes.items, after)) self.reveal(after);
    }

    // Fill handle

    /// The selection stretched along one axis to reach the pointer.
    fn fillTarget(source: t.Range, to: t.CellCoord) t.Range {
        const below: i64 = @as(i64, to.row) - source.last.row;
        const above: i64 = @as(i64, source.first.row) - to.row;
        const right: i64 = @as(i64, to.col) - source.last.col;
        const left: i64 = @as(i64, source.first.col) - to.col;
        const vertical = @max(below, above);
        const horizontal = @max(right, left);
        var out = source;
        if (vertical <= 0 and horizontal <= 0) return out;
        if (vertical >= horizontal) {
            if (below > 0) out.last.row = to.row else out.first.row = to.row;
        } else {
            if (right > 0) out.last.col = to.col else out.first.col = to.col;
        }
        return out;
    }

    /// Fills `target` from `source`, which it contains. Along the direction
    /// of the fill, numbers a constant step apart carry on (1, 2 gives 3, 4,
    /// 5) and so does text ending in a number (Week 1 gives Week 2). Anything
    /// else repeats, a formula shifting its references as a copy would.
    pub fn fill(self: *GridView, source: t.Range, target: t.Range) void {
        if (target.count() == source.count()) return;
        if (target.count() > bulk_cells) return self.refuse("Fill", error.TooLarge);
        const arena = self.borrow();
        defer self.giveBack();
        const rows: i64 = source.last.row - source.first.row + 1;
        const cols: i64 = source.last.col - source.first.col + 1;
        const down = target.first.row != source.first.row or target.last.row != source.last.row;
        // One series for each source column of a fill down, or each source row of a fill across.
        const lines = arena.alloc(?ed.Series, @intCast(if (down) cols else rows)) catch return self.refuse("Fill", error.OutOfMemory);
        @memset(lines, null);
        var changes: std.ArrayList(t.EditDelta.Change) = .empty;
        var cells = Cells.over(target);
        while (cells.next()) |at| {
            if (inside(source, at)) continue;
            const from: t.CellCoord = .{
                .row = @intCast(source.first.row + @mod(@as(i64, at.row) - source.first.row, rows)),
                .col = @intCast(source.first.col + @mod(@as(i64, at.col) - source.first.col, cols)),
            };
            const line: usize = if (down) at.col - source.first.col else at.row - source.first.row;
            if (lines[line] == null) lines[line] = self.seriesAlong(arena, source, down, line) catch return self.refuse("Fill", error.OutOfMemory);
            const index: i64 = if (down) @as(i64, at.row) - source.first.row else @as(i64, at.col) - source.first.col;
            // The source cell is read into the arena first: a later read may move the grid's own copy.
            var cell = dupeCell(arena, self.grid.read(self.address(from)) catch continue) catch return self.refuse("Fill", error.OutOfMemory);
            if (ed.seriesContent(arena, lines[line].?, index) catch return self.refuse("Fill", error.OutOfMemory)) |content| {
                cell.content = content;
            } else if (cell.content == .formula) {
                cell.content = .{ .formula = ed.shiftFormula(arena, cell.content.formula, @as(i64, at.row) - from.row, @as(i64, at.col) - from.col) catch return self.refuse("Fill", error.OutOfMemory) };
            }
            const before = self.grid.read(self.address(at)) catch continue;
            if (ed.cellEql(before, cell)) continue;
            changes.append(arena, .{ .address = self.address(at), .before = before, .after = cell }) catch return self.refuse("Fill", error.OutOfMemory);
        }
        var after: vp.Selection = .span(target.first, target.last);
        after.active = self.viewport.selection.active;
        _ = self.apply("Fill", changes.items, after);
    }

    /// The series one line of the fill's source continues as. A source longer
    /// than this along the fill is repeated rather than read for a pattern.
    fn seriesAlong(self: *GridView, arena: std.mem.Allocator, source: t.Range, down: bool, line: usize) !ed.Series {
        const count: usize = if (down) source.last.row - source.first.row + 1 else @as(usize, source.last.col - source.first.col) + 1;
        if (count > 4096) return .repeat;
        const cells = try arena.alloc(t.Cell, count);
        for (cells, 0..) |*cell, i| {
            const at: t.CellCoord = if (down)
                .{ .row = @intCast(source.first.row + i), .col = @intCast(source.first.col + line) }
            else
                .{ .row = @intCast(source.first.row + line), .col = @intCast(source.first.col + i) };
            cell.* = try dupeCell(arena, self.grid.read(self.address(at)) catch t.Cell{});
        }
        return ed.seriesOf(cells);
    }

    // Keyboard

    fn filled(self: *GridView, at: t.CellCoord) bool {
        const cell = self.grid.read(self.address(at)) catch return false;
        return !(cell.content == .literal and cell.content.literal == .blank);
    }

    /// Ctrl+Arrow: the end of the run of filled cells, the next filled cell, or the sheet's edge.
    fn edge(self: *GridView, from: t.CellCoord, d_row: i64, d_col: i64) t.CellCoord {
        var at = from;
        const Step = struct {
            fn next(cell: t.CellCoord, dr: i64, dc: i64) ?t.CellCoord {
                const row = @as(i64, cell.row) + dr;
                const col = @as(i64, cell.col) + dc;
                if (row < 0 or col < 0 or row >= vp.row_count or col >= vp.col_count) return null;
                return .{ .row = @intCast(row), .col = @intCast(col) };
            }
        };
        const first = Step.next(at, d_row, d_col) orelse return at;
        if (self.filled(at) and self.filled(first)) {
            // Inside a run: stop at its last cell.
            while (Step.next(at, d_row, d_col)) |next| {
                if (!self.filled(next)) break;
                at = next;
            }
            return at;
        }
        // Past the furthest cell this view has seen filled there is nothing to find.
        at = first;
        while (!self.filled(at)) {
            const beyond = (d_row > 0 and at.row > self.extent.row) or (d_col > 0 and at.col > self.extent.col);
            const next = Step.next(at, d_row, d_col);
            if (beyond or next == null) {
                return .{
                    .row = if (d_row > 0) vp.row_count - 1 else if (d_row < 0) 0 else at.row,
                    .col = if (d_col > 0) @intCast(vp.col_count - 1) else if (d_col < 0) 0 else at.col,
                };
            }
            at = next.?;
        }
        return at;
    }

    fn move(self: *GridView, d_row: i64, d_col: i64, shift: bool, ctrl: bool) void {
        const v = &self.viewport;
        if (ctrl) {
            const from = if (shift) v.selection.cursor else v.selection.active;
            const to = self.edge(from, d_row, d_col);
            if (shift) v.extendTo(to) else v.goTo(to);
        } else if (shift) {
            v.extend(d_row, d_col);
        } else {
            v.moveActive(d_row, d_col);
        }
        self.moved();
    }

    fn moved(self: *GridView) void {
        self.touch(self.selected);
        self.touch(self.layout);
    }

    fn onGridKey(controller: ?*c.GtkEventControllerKey, keyval: c.guint, _: c.guint, state: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *GridView = @ptrCast(@alignCast(data));
        if (self.widgets == null) return 0;
        const shift = has(state, c.GDK_SHIFT_MASK);
        const ctrl = has(state, c.GDK_CONTROL_MASK);
        const alt = has(state, c.GDK_ALT_MASK);
        const v = &self.viewport;
        const page: i64 = v.pageRows();
        // A notice describes the last action, so the next key clears it.
        self.quiet();

        if (ctrl and !alt) {
            switch (c.gdk_keyval_to_lower(keyval)) {
                c.GDK_KEY_z => self.stepHistory(shift),
                c.GDK_KEY_y => self.stepHistory(true),
                c.GDK_KEY_c => self.copy(false),
                c.GDK_KEY_x => self.copy(true),
                c.GDK_KEY_v => self.paste(shift),
                c.GDK_KEY_b => self.toggleStyle(.bold),
                c.GDK_KEY_i => self.toggleStyle(.italic),
                c.GDK_KEY_u => self.toggleStyle(.underline),
                c.GDK_KEY_a => {
                    v.select(.all(v.selection.active));
                    self.touch(self.selected);
                },
                c.GDK_KEY_space => {
                    v.select(.columns(v.selection.range(v.sheet).first.col, v.selection.range(v.sheet).last.col));
                    self.touch(self.selected);
                },
                c.GDK_KEY_Home => {
                    if (shift) v.extendTo(.{ .row = 0, .col = 0 }) else v.goTo(.{ .row = 0, .col = 0 });
                    self.moved();
                },
                c.GDK_KEY_End => {
                    if (shift) v.extendTo(self.extent) else v.goTo(self.extent);
                    self.moved();
                },
                c.GDK_KEY_Left, c.GDK_KEY_KP_Left => self.move(0, -1, shift, true),
                c.GDK_KEY_Right, c.GDK_KEY_KP_Right => self.move(0, 1, shift, true),
                c.GDK_KEY_Up, c.GDK_KEY_KP_Up => self.move(-1, 0, shift, true),
                c.GDK_KEY_Down, c.GDK_KEY_KP_Down => self.move(1, 0, shift, true),
                else => return 0,
            }
            return 1;
        }
        if (alt) return 0;

        switch (keyval) {
            c.GDK_KEY_Left, c.GDK_KEY_KP_Left => self.move(0, -1, shift, false),
            c.GDK_KEY_Right, c.GDK_KEY_KP_Right => self.move(0, 1, shift, false),
            c.GDK_KEY_Up, c.GDK_KEY_KP_Up => self.move(-1, 0, shift, false),
            c.GDK_KEY_Down, c.GDK_KEY_KP_Down => self.move(1, 0, shift, false),
            c.GDK_KEY_Page_Up, c.GDK_KEY_KP_Page_Up => self.move(-page, 0, shift, false),
            c.GDK_KEY_Page_Down, c.GDK_KEY_KP_Page_Down => self.move(page, 0, shift, false),
            c.GDK_KEY_Home, c.GDK_KEY_KP_Home => {
                const to: t.CellCoord = .{ .row = if (shift) v.selection.cursor.row else v.selection.active.row, .col = 0 };
                if (shift) v.extendTo(to) else v.goTo(to);
                self.moved();
            },
            c.GDK_KEY_End, c.GDK_KEY_KP_End => {
                // The last filled cell of the row, or its first when the row is empty.
                const row = if (shift) v.selection.cursor.row else v.selection.active.row;
                var col: u16 = self.extent.col;
                while (col > 0 and !self.filled(.{ .row = row, .col = col })) col -= 1;
                const to: t.CellCoord = .{ .row = row, .col = col };
                if (shift) v.extendTo(to) else v.goTo(to);
                self.moved();
            },
            c.GDK_KEY_Tab, c.GDK_KEY_KP_Tab => {
                v.tab(.right);
                self.moved();
            },
            c.GDK_KEY_ISO_Left_Tab => {
                v.tab(.left);
                self.moved();
            },
            c.GDK_KEY_Return, c.GDK_KEY_KP_Enter => {
                v.enter(if (shift) .up else .down);
                self.moved();
            },
            c.GDK_KEY_Menu => self.openMenuAtActive(),
            c.GDK_KEY_F10 => {
                if (!shift) return 0;
                self.openMenuAtActive();
            },
            c.GDK_KEY_Delete, c.GDK_KEY_KP_Delete, c.GDK_KEY_BackSpace => self.clearContents(),
            c.GDK_KEY_F2 => self.editInPlace(),
            c.GDK_KEY_Escape => {
                // Withdraws a paste still on its way and ends a copy or cut.
                self.cancelPaste();
                const was_cut = self.hasPendingCut();
                self.forgetClip();
                if (was_cut) self.say(false, "Cut cancelled. Nothing was moved.", .{}) else self.quiet();
            },
            c.GDK_KEY_space => {
                if (!shift) return self.typeOver(controller, keyval);
                v.select(.rows(v.selection.range(v.sheet).first.row, v.selection.range(v.sheet).last.row));
                self.touch(self.selected);
            },
            else => return self.typeOver(controller, keyval),
        }
        return 1;
    }

    /// A printable key replaces the cell: the edit opens empty and the key is typed into it.
    fn typeOver(self: *GridView, controller: ?*c.GtkEventControllerKey, keyval: c.guint) c.gboolean {
        const w = self.widgets orelse return 0;
        const char = c.gdk_keyval_to_unicode(keyval);
        if (char < 0x20 or char == 0x7f) return 0;
        self.beginEdit(.replace, false);
        if (self.editor.editing == null) return 0;
        // Through the field's own input method, so composed characters work.
        if (c.gtk_event_controller_key_forward(controller, w.cell_text) == 0) {
            var utf8: [5]u8 = @splat(0);
            _ = std.unicode.utf8Encode(@intCast(char), utf8[0..4]) catch return 1;
            var position: c_int = -1;
            c.gtk_editable_insert_text(@ptrCast(w.cell_text), &utf8, -1, &position);
        }
        c.gtk_editable_set_position(@ptrCast(w.cell_text), -1);
        return 1;
    }

    fn onEditKey(controller: ?*c.GtkEventController, keyval: c.guint, _: c.guint, state: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return 0;
        if (self.editor.editing == null) return 0;
        const shift = has(state, c.GDK_SHIFT_MASK);
        const in_cell = c.gtk_event_controller_get_widget(controller) == w.cell_text;
        const v = &self.viewport;
        const direction: vp.Direction = switch (keyval) {
            c.GDK_KEY_Return, c.GDK_KEY_KP_Enter => if (shift) .up else .down,
            c.GDK_KEY_Tab, c.GDK_KEY_KP_Tab => .right,
            c.GDK_KEY_ISO_Left_Tab => .left,
            c.GDK_KEY_Escape => {
                self.cancelEdit();
                return 1;
            },
            c.GDK_KEY_F2 => {
                // Switch from typing over to editing in place, so arrows move the caret.
                self.editor.entry = .in_place;
                return 1;
            },
            c.GDK_KEY_Up, c.GDK_KEY_Down, c.GDK_KEY_Left, c.GDK_KEY_Right => arrow: {
                if (!in_cell or self.editor.entry != .replace or has(state, c.GDK_CONTROL_MASK) or shift) return 0;
                break :arrow switch (keyval) {
                    c.GDK_KEY_Up => .up,
                    c.GDK_KEY_Down => .down,
                    c.GDK_KEY_Left => .left,
                    else => .right,
                };
            },
            else => return 0,
        };
        if (!self.commitEdit()) return 1;
        const arrow = keyval == c.GDK_KEY_Up or keyval == c.GDK_KEY_Down or keyval == c.GDK_KEY_Left or keyval == c.GDK_KEY_Right;
        if (arrow) switch (direction) {
            .up => v.moveActive(-1, 0),
            .down => v.moveActive(1, 0),
            .left => v.moveActive(0, -1),
            .right => v.moveActive(0, 1),
        } else switch (direction) {
            .left, .right => v.tab(direction),
            .up, .down => v.enter(direction),
        }
        self.moved();
        return 1;
    }

    // Files

    /// Anything the file would keep that it does not have yet.
    pub fn isDirty(self: *const GridView) bool {
        return self.history.isDirty() or self.sizes != self.sizes_saved;
    }

    fn mark(self: *const GridView) Mark {
        return .{ .edits = self.history.state(), .sizes = self.sizes };
    }

    fn fileName(self: *const GridView) []const u8 {
        return if (self.path) |path| files.shownName(path) else "Untitled";
    }

    /// One place for every failure with a file: its name, why, and what is still safe.
    fn fileFailed(self: *GridView, what: []const u8, path: []const u8, err: anyerror, safe: []const u8) void {
        self.say(true, "{s} was not {s}: {s} ({t}). {s}", .{ files.shownName(path), what, files.problem(err), err, safe });
        if (self.widgets) |w| c.gtk_widget_error_bell(w.area);
    }

    /// False, with a notice, while another file task is under way.
    fn idle(self: *GridView) bool {
        const doing = switch (self.task) {
            .none => return true,
            .saving => "saved",
            .exporting => "exported",
            .opening => "opened",
            .importing => "imported",
        };
        self.say(false, "A file is still being {s}. Try again in a moment.", .{doing});
        return false;
    }

    fn endTask(self: *GridView) void {
        self.task = .none;
        if (self.task_path) |path| self.gpa.free(path);
        self.task_path = null;
    }

    /// Whether the window may close now. When it may not, this has asked the
    /// user about unsaved changes, or a file is still being written, and the
    /// window closes itself once that is settled.
    pub fn requestClose(self: *GridView) bool {
        if (self.may_close) return true;
        // Text still being typed is a change too.
        if (!self.commitEdit()) return false;
        if (self.task == .saving or self.task == .exporting) {
            self.next = .close;
            self.say(false, "Closing as soon as the file is written.", .{});
            return false;
        }
        if (!self.isDirty()) return true;
        // The question is about this workbook, so no other may take its place
        // while it is open, and saving must not have to wait for one.
        self.dropImport();
        self.dropOpen();
        self.askToSave(.close);
        return false;
    }

    /// Asks once. Asking again while the question is open changes nothing.
    fn askToSave(self: *GridView, next: Next) void {
        if (self.asking != null) return;
        self.next = next;
        const w = self.widgets orelse return;
        // Over a window that is not on screen there is nothing to show it on.
        if (c.gtk_widget_get_mapped(widget(w.window)) == 0) return;
        var buf: [200]u8 = undefined;
        const message = std.fmt.bufPrintSentinel(&buf, "Save changes to {s}?", .{self.fileName()}, 0) catch "Save changes?";
        const buttons = [_:null]?[*:0]const u8{ "Cancel", "Discard", "Save" };
        const detail = if (next == .close)
            "If you discard them, everything since the last save is lost."
        else
            "If you discard them, everything since the last save is lost once another workbook opens.";
        self.question(w, message, detail, &buttons, @backingInt(Answer.save), onAnswer);
    }

    fn question(self: *GridView, w: Widgets, message: [:0]const u8, detail: [*:0]const u8, buttons: [*:null]const ?[*:0]const u8, default: c_int, callback: c.GAsyncReadyCallback) void {
        const dialog = c.gtk_alert_dialog_new("%s", message.ptr);
        defer c.g_object_unref(dialog);
        c.gtk_alert_dialog_set_modal(dialog, 1);
        c.gtk_alert_dialog_set_detail(dialog, detail);
        c.gtk_alert_dialog_set_buttons(dialog, @ptrCast(buttons));
        c.gtk_alert_dialog_set_cancel_button(dialog, 0);
        c.gtk_alert_dialog_set_default_button(dialog, default);
        self.asking = c.g_cancellable_new();
        c.gtk_alert_dialog_choose(dialog, w.window, self.asking, callback, self);
    }

    /// Closes whatever question or chooser is open. Its callback then finds itself withdrawn.
    fn withdrawQuestion(self: *GridView) void {
        const cancel = self.asking orelse return;
        self.asking = null;
        c.g_cancellable_cancel(cancel);
        c.g_object_unref(cancel);
    }

    /// The view a question was asked for, or null when it was withdrawn. The
    /// view may be gone by then, so `data` is not touched.
    fn answered(result: ?*c.GAsyncResult, data: ?*anyopaque) ?*GridView {
        const cancel = c.g_task_get_cancellable(@ptrCast(@alignCast(result)));
        if (cancel == null or c.g_cancellable_is_cancelled(cancel) != 0) return null;
        const self: *GridView = @ptrCast(@alignCast(data));
        if (self.asking) |mine| c.g_object_unref(mine);
        self.asking = null;
        return self;
    }

    fn onAnswer(source: ?*c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        const self = answered(result, data) orelse return;
        const button = c.gtk_alert_dialog_choose_finish(@ptrCast(source), result, null);
        self.resolve(switch (button) {
            1 => .discard,
            2 => .save,
            else => .cancel,
        });
    }

    /// Acts on the answer to "save your changes?".
    pub fn resolve(self: *GridView, answer: Answer) void {
        switch (answer) {
            .cancel => self.next = .none,
            .discard => self.proceed(),
            .save => self.save(),
        }
    }

    fn proceed(self: *GridView) void {
        const next = self.next;
        self.next = .none;
        switch (next) {
            .none => {},
            .open => self.chooseOpen(),
            .close => {
                self.may_close = true;
                if (self.widgets) |w| c.gtk_window_close(w.window);
            },
        }
    }

    /// After a file is written: goes on with what waited for it, unless the
    /// write failed. Edits made meanwhile are asked about afresh, and so is
    /// one still being typed: it is finished first, and if it is refused the
    /// window stays open with it.
    fn afterWrite(self: *GridView, ok: bool) void {
        if (!ok) self.next = .none;
        if (self.next == .none) return;
        if (!self.commitEdit()) {
            self.next = .none;
            return;
        }
        if (self.isDirty()) self.askToSave(self.next) else self.proceed();
    }

    // Choosing a file

    const FileFilter = struct { [*:0]const u8, [*:0]const u8 };
    const workbook_kinds = [_]FileFilter{ .{ "Workbooks (.zksheet)", "*.zksheet" }, .{ "All files", "*" } };
    const import_kinds = [_]FileFilter{ .{ "CSV and TSV", "*.csv *.tsv *.tab *.txt" }, .{ "All files", "*" } };
    const export_kinds = [_]FileFilter{ .{ "CSV, comma separated", "*.csv" }, .{ "TSV, tab separated", "*.tsv" } };

    /// The caller drops the dialog once it is shown.
    fn chooser(self: *GridView, title: [*:0]const u8, kinds: []const FileFilter) ?*c.GtkFileDialog {
        if (self.asking != null) return null;
        const dialog = c.gtk_file_dialog_new();
        c.gtk_file_dialog_set_title(dialog, title);
        c.gtk_file_dialog_set_modal(dialog, 1);
        const filters = c.g_list_store_new(c.gtk_file_filter_get_type());
        defer c.g_object_unref(filters);
        for (kinds) |kind| {
            const filter = c.gtk_file_filter_new();
            defer c.g_object_unref(filter);
            c.gtk_file_filter_set_name(filter, kind[0]);
            var patterns = std.mem.tokenizeScalar(u8, std.mem.span(kind[1]), ' ');
            while (patterns.next()) |pattern| {
                var buf: [32]u8 = undefined;
                const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{pattern}, 0) catch continue;
                c.gtk_file_filter_add_pattern(filter, z.ptr);
            }
            c.g_list_store_append(filters, filter);
        }
        c.gtk_file_dialog_set_filters(dialog, @ptrCast(filters));
        // Beside the workbook, where its other files most likely are.
        if (self.path) |path| if (self.gpa.dupeSentinel(u8, path, 0)) |z| {
            defer self.gpa.free(z);
            const file = c.g_file_new_for_path(z.ptr);
            defer c.g_object_unref(file);
            if (c.g_file_get_parent(file)) |folder| {
                defer c.g_object_unref(folder);
                c.gtk_file_dialog_set_initial_folder(dialog, folder);
            }
        } else |_| {};
        self.asking = c.g_cancellable_new();
        return dialog;
    }

    /// The workbook's own name with another extension.
    fn suggestName(self: *GridView, dialog: *c.GtkFileDialog, extension: []const u8) void {
        var buf: [160]u8 = undefined;
        const name = std.fs.path.stem(self.fileName());
        const z = std.fmt.bufPrintSentinel(&buf, "{s}{s}", .{ if (self.path == null) "Untitled" else name, extension }, 0) catch return;
        c.gtk_file_dialog_set_initial_name(dialog, z.ptr);
    }

    /// The local path of a chosen file, to be freed with `g_free`. Null, with
    /// a notice where one is due, when there is none.
    fn chosenPath(self: *GridView, file: ?*c.GFile, failure: ?*c.GError) ?[:0]u8 {
        if (failure) |err| {
            defer c.g_error_free(err);
            const dismissed = c.g_error_matches(err, c.gtk_dialog_error_quark(), c.GTK_DIALOG_ERROR_DISMISSED) != 0;
            if (!dismissed) self.say(true, "The file chooser could not be used. Nothing was changed.", .{});
        }
        const chosen = file orelse return null;
        defer c.g_object_unref(chosen);
        const path = c.g_file_get_path(chosen) orelse {
            self.say(true, "Only files on this computer can be used. Nothing was changed.", .{});
            return null;
        };
        return std.mem.span(@as([*:0]u8, path));
    }

    /// The path with `extension` when it has none of its own kind. The chooser
    /// asked about replacing the name as typed, not the longer one, so a file
    /// already there is refused. The caller owns the result.
    fn namedPath(self: *GridView, path: []const u8, extension: []const u8, fits: bool) !?[]u8 {
        if (fits) return try self.gpa.dupe(u8, path);
        const full = try std.fmt.allocPrint(self.gpa, "{s}{s}", .{ path, extension });
        errdefer self.gpa.free(full);
        if (std.Io.Dir.cwd().statFile(self.jobs.worker.io, full, .{ .follow_symlinks = false })) |_| {
            self.say(true, "{s} already exists. To replace it, choose it by its full name. Nothing was written.", .{files.shownName(full)});
            self.gpa.free(full);
            return null;
        } else |err| if (err != error.FileNotFound) return err;
        return full;
    }

    fn fileHandler(comptime item: FileItem) fn (?*c.GSimpleAction, ?*c.GVariant, ?*anyopaque) callconv(.c) void {
        return struct {
            fn activate(_: ?*c.GSimpleAction, _: ?*c.GVariant, data: ?*anyopaque) callconv(.c) void {
                const self: *GridView = @ptrCast(@alignCast(data));
                self.chooseFile(item);
            }
        }.activate;
    }

    fn onRootKey(_: ?*c.GtkEventControllerKey, keyval: c.guint, _: c.guint, state: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return 0;
        const ctrl = has(state, c.GDK_CONTROL_MASK);
        const shift = has(state, c.GDK_SHIFT_MASK);
        if (has(state, c.GDK_ALT_MASK)) {
            if (ctrl or shift or c.gdk_keyval_to_lower(keyval) != c.GDK_KEY_f) return 0;
            c.gtk_menu_button_popup(@ptrCast(w.file));
            return 1;
        }
        if (!ctrl) return 0;
        switch (c.gdk_keyval_to_lower(keyval)) {
            c.GDK_KEY_s => self.chooseFile(if (shift) .save_as else .save),
            c.GDK_KEY_o => if (shift) return 0 else self.chooseFile(.open),
            else => return 0,
        }
        return 1;
    }

    /// GTK gives the keys to the menu's button once this returns, so taking
    /// them back waits for the next turn of the loop.
    fn onFileMenuClosed(_: ?*c.GtkPopover, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        if (self.refocus == 0) self.refocus = c.g_idle_add(onRefocus, self);
    }

    /// The keys go back to the sheet, or to the edit that is open.
    fn onRefocus(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *GridView = @ptrCast(@alignCast(data));
        self.refocus = 0;
        const w = self.widgets orelse return 0;
        if (self.editor.editing == null) {
            _ = c.gtk_widget_grab_focus(w.area);
        } else if (self.typing_in_bar) {
            _ = c.gtk_entry_grab_focus_without_selecting(@ptrCast(w.formula));
        } else _ = c.gtk_text_grab_focus_without_selecting(@ptrCast(w.cell_text));
        return 0;
    }

    /// Everything the File menu does. An open edit is finished first, and one
    /// that is refused stops the action.
    pub fn chooseFile(self: *GridView, item: FileItem) void {
        const w = self.widgets orelse return;
        if (self.asking != null or self.import != null) return;
        if (self.editor.editing == null) _ = c.gtk_widget_grab_focus(w.area);
        if (!self.commitEdit() or !self.idle()) return;
        self.settle();
        switch (item) {
            .open => if (self.isDirty()) self.askToSave(.open) else self.chooseOpen(),
            .save => self.save(),
            .save_as => self.chooseSaveAs(),
            .import_csv => {
                const dialog = self.chooser("Import CSV or TSV", &import_kinds) orelse return;
                defer c.g_object_unref(dialog);
                c.gtk_file_dialog_open(dialog, w.window, self.asking, onImportChosen, self);
            },
            .export_csv => {
                const buttons = [_:null]?[*:0]const u8{ "Cancel", "Export…" };
                self.question(w, "Export values only?", "A CSV file holds the values of this sheet and nothing else. Formulas, formats, column widths and other sheets are left out. " ++
                    "Text that looks like a formula may be run by other apps that open the file. Your workbook still needs saving separately.", &buttons, 1, onExportAgreed);
            },
        }
    }

    // Saving

    /// Saves to the workbook's own file, or asks for one when it has none.
    pub fn save(self: *GridView) void {
        if (self.path) |path| self.saveTo(path) else self.chooseSaveAs();
    }

    fn chooseSaveAs(self: *GridView) void {
        const w = self.widgets orelse return;
        const dialog = self.chooser("Save Workbook", &workbook_kinds) orelse return;
        defer c.g_object_unref(dialog);
        self.suggestName(dialog, files.workbook_extension);
        c.gtk_file_dialog_save(dialog, w.window, self.asking, onSaveChosen, self);
    }

    fn onSaveChosen(source: ?*c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        const self = answered(result, data) orelse return;
        var failure: ?*c.GError = null;
        const file = c.gtk_file_dialog_save_finish(@ptrCast(source), result, &failure);
        // Without a file there is no save, and so nothing that waited for one goes ahead.
        const path = self.chosenPath(file, failure) orelse return self.afterWrite(false);
        defer c.g_free(path.ptr);
        const named = self.namedPath(path, files.workbook_extension, files.hasExtension(path, files.workbook_extension)) catch |err| {
            self.fileFailed("saved", path, err, "Your changes are still here.");
            return self.afterWrite(false);
        } orelse return self.afterWrite(false);
        defer self.gpa.free(named);
        self.saveTo(named);
    }

    /// Writes the workbook as it stands now. The file is replaced in one step
    /// or not at all. The view stays live meanwhile, and what is edited before
    /// the file is written stays unsaved. `path` may be the workbook's own.
    pub fn saveTo(self: *GridView, path: []const u8) void {
        if (!self.idle()) return self.afterWrite(false);
        self.startSave(path) catch |err| {
            self.endTask();
            self.saveFailed(path, err);
        };
    }

    fn startSave(self: *GridView, path: []const u8) !void {
        self.task_path = try self.gpa.dupe(u8, path);
        self.task_mark = self.mark();
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const bytes = try workbook.encode(self.gpa, self.grid, try self.fileView(arena.allocator()));
        var input = try files.Write.init(self.gpa, path, bytes);
        errdefer input.deinit();
        try self.jobs.start(files.Write, void, input, self, files.Write.run, onSaved);
        self.task = .saving;
        self.say(false, "Saving {s}…", .{files.shownName(path)});
    }

    fn saveFailed(self: *GridView, path: []const u8, err: anyerror) void {
        self.fileFailed("saved", path, err, "Any earlier file and your changes are both as they were.");
        self.afterWrite(false);
    }

    fn onSaved(self: *GridView, result: anyerror!void) anyerror!void {
        const path = self.task_path.?;
        self.task_path = null;
        self.endTask();
        result catch |err| {
            defer self.gpa.free(path);
            return self.saveFailed(path, err);
        };
        if (self.path) |old| self.gpa.free(old);
        self.path = path;
        self.history.markSavedAt(self.task_mark.edits);
        self.sizes_saved = self.task_mark.sizes;
        self.touch(self.file);
        if (self.isDirty())
            self.say(false, "Saved {s}. What you changed while it was being written is not in it yet.", .{self.fileName()})
        else
            self.say(false, "Saved {s}.", .{self.fileName()});
        self.afterWrite(true);
    }

    fn fileSelection(sel: vp.Selection) workbook.Selection {
        const FileKind = @FieldType(workbook.Selection, "kind");
        return .{
            .kind = switch (sel.kind) {
                inline else => |kind| @field(FileKind, @tagName(kind)),
            },
            .anchor = sel.anchor,
            .cursor = sel.cursor,
            .active = sel.active,
        };
    }

    fn fileSizes(arena: std.mem.Allocator, axis: *const vp.Axis) ![]const workbook.Size {
        const sizes = try arena.alloc(workbook.Size, axis.overrides.items.len);
        for (sizes, axis.overrides.items) |*size, item| size.* = .{ .index = item.index, .size = @intCast(item.size) };
        return sizes;
    }

    /// How the sheets look: the one on screen as it is now, the others as they were opened.
    fn fileView(self: *GridView, arena: std.mem.Allocator) !workbook.View {
        const v = &self.viewport;
        var sheets: std.ArrayList(workbook.SheetView) = .empty;
        for (self.sheet_views) |view| if (view.sheet != v.sheet) try sheets.append(arena, view);
        try sheets.append(arena, .{
            .sheet = v.sheet,
            .column_widths = try fileSizes(arena, &v.cols),
            .row_heights = try fileSizes(arena, &v.rows),
            .frozen_rows = v.frozen_rows,
            .frozen_cols = v.frozen_cols,
            .selection = fileSelection(v.selection),
            .scroll_x = v.scroll_x,
            .scroll_y = v.scroll_y,
        });
        std.mem.sortUnstable(workbook.SheetView, sheets.items, {}, struct {
            fn before(_: void, a: workbook.SheetView, b: workbook.SheetView) bool {
                return @backingInt(a.sheet) < @backingInt(b.sheet);
            }
        }.before);
        return .{ .active_sheet = v.sheet, .sheets = sheets.items };
    }

    // Opening

    fn chooseOpen(self: *GridView) void {
        const w = self.widgets orelse return;
        const dialog = self.chooser("Open Workbook", &workbook_kinds) orelse return;
        defer c.g_object_unref(dialog);
        c.gtk_file_dialog_open(dialog, w.window, self.asking, onOpenChosen, self);
    }

    fn onOpenChosen(source: ?*c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        const self = answered(result, data) orelse return;
        var failure: ?*c.GError = null;
        const file = c.gtk_file_dialog_open_finish(@ptrCast(source), result, &failure);
        const path = self.chosenPath(file, failure) orelse return;
        defer c.g_free(path.ptr);
        self.openPath(path);
    }

    /// Opens a workbook in place of this one, or starts importing a CSV into
    /// it. Unsaved changes made before this call are the caller's to ask about.
    /// Any made while the file is read stop it.
    pub fn openPath(self: *GridView, path: []const u8) void {
        if (files.isDelimitedText(path)) return self.importPath(path);
        if (!self.idle()) return;
        self.startOpen(path) catch |err| {
            self.endTask();
            self.openFailed(path, err);
        };
    }

    fn startOpen(self: *GridView, path: []const u8) !void {
        // Absolute, so the workbook is saved back to the same file whatever happens to the working folder.
        self.task_path = if (std.fs.path.isAbsolute(path)) try self.gpa.dupe(u8, path) else absolute: {
            const cwd = try std.Io.Dir.cwd().realPathFileAlloc(self.jobs.worker.io, ".", self.gpa);
            defer self.gpa.free(cwd);
            break :absolute try std.fs.path.join(self.gpa, &.{ cwd, path });
        };
        self.task_mark = self.mark();
        var input = try files.Read.init(self.gpa, self.task_path.?, self.grid.limits.max_import_bytes);
        errdefer input.deinit();
        try self.jobs.start(files.Read, files.Bytes, input, self, files.Read.run, onRead);
        self.task = .opening;
        self.say(false, "Opening {s}…", .{files.shownName(path)});
    }

    /// Gives up a workbook still being read. The one here stays.
    fn dropOpen(self: *GridView) void {
        if (self.task != .opening) return;
        self.jobs.cancel();
        self.say(false, "{s} was not opened.", .{files.shownName(self.task_path.?)});
        self.endTask();
    }

    fn openFailed(self: *GridView, path: []const u8, err: anyerror) void {
        self.fileFailed("opened", path, err, "The workbook here is unchanged.");
    }

    fn onRead(self: *GridView, result: anyerror!files.Bytes) anyerror!void {
        const path = self.task_path.?;
        self.task_path = null;
        self.endTask();
        var kept = false;
        defer if (!kept) self.gpa.free(path);
        var bytes = result catch |err| return self.openFailed(path, err);
        defer bytes.deinit();
        if (self.editor.editing != null or !std.meta.eql(self.task_mark, self.mark())) {
            return self.say(true, "{s} was not opened, because this workbook was changed meanwhile. Open it again when you are ready.", .{files.shownName(path)});
        }
        self.adopt(bytes.items) catch |err| return self.openFailed(path, err);
        kept = true;
        if (self.path) |old| self.gpa.free(old);
        self.path = path;
        self.touch(self.file);
        self.say(false, "Opened {s}.", .{self.fileName()});
    }

    /// Replaces the workbook with the one in `bytes`. Everything that can
    /// fail comes first and works on new parts only. The three parts keep
    /// their addresses, so whoever points at them sees the new workbook.
    fn adopt(self: *GridView, bytes: []const u8) !void {
        var views = std.heap.ArenaAllocator.init(self.gpa);
        errdefer views.deinit();
        var opened = try workbook.decode(views.allocator(), bytes, self.root, self.grid.limits);
        errdefer opened.grid.deinit();
        var viewport: Viewport = .{ .sheet = opened.view.active_sheet };
        errdefer viewport.deinit(self.gpa);
        for (opened.view.sheets) |sheet| if (sheet.sheet == viewport.sheet) try self.showAs(&viewport, sheet);
        viewport.setSize(self.viewport.width, self.viewport.height);
        const history = try History.init(self.gpa, self.history.max_bytes);
        const engine = try Engine.init(self.root, self.jobs.worker, self.grid);

        // Nothing fails from here on.
        self.cancelPaste();
        self.forgetClip();
        self.endPointing();
        self.stopTick();
        self.drag = .none;
        self.fill_to = null;
        self.engine.deinit();
        self.history.deinit();
        self.grid.deinit();
        self.grid.* = opened.grid;
        self.history.* = history;
        self.engine.* = engine;
        self.viewport.deinit(self.gpa);
        self.viewport = viewport;
        self.views.deinit();
        self.views = views;
        self.sheet_views = opened.view.sheets;
        self.sizes = 0;
        self.sizes_saved = 0;
        self.dropped_seen = 0;
        self.logged = null;
        self.extent = .{ .row = 0, .col = 0 };
        for (self.grid.populatedAddresses()) |at| if (at.sheet == self.viewport.sheet) self.grow(at.cell);
        self.touch(self.document);
        self.moved();
    }

    fn showAs(self: *GridView, viewport: *Viewport, view: workbook.SheetView) !void {
        for (view.column_widths) |size| try viewport.cols.resize(self.gpa, size.index, viewport.clampSize(@floatFromInt(size.size)));
        for (view.row_heights) |size| try viewport.rows.resize(self.gpa, size.index, viewport.clampSize(@floatFromInt(size.size)));
        viewport.frozen_rows = view.frozen_rows;
        viewport.frozen_cols = view.frozen_cols;
        viewport.selection = .{
            .kind = switch (view.selection.kind) {
                inline else => |kind| @field(vp.Selection.Kind, @tagName(kind)),
            },
            .anchor = view.selection.anchor,
            .cursor = view.selection.cursor,
            .active = view.selection.active,
        };
        // Held to what the window can show by the `setSize` that follows.
        viewport.scroll_x = view.scroll_x;
        viewport.scroll_y = view.scroll_y;
    }

    // Importing

    fn onImportChosen(source: ?*c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        const self = answered(result, data) orelse return;
        var failure: ?*c.GError = null;
        const file = c.gtk_file_dialog_open_finish(@ptrCast(source), result, &failure);
        const path = self.chosenPath(file, failure) orelse return;
        defer c.g_free(path.ptr);
        self.importPath(path);
    }

    /// Reads a CSV and shows how it would come in. Nothing is imported until
    /// `acceptImport`. It lands with its first field in the selection's first cell.
    pub fn importPath(self: *GridView, path: []const u8) void {
        if (!self.idle()) return;
        self.startImport(path) catch |err| {
            self.importFailed(path, err);
            self.dropImport();
        };
    }

    fn startImport(self: *GridView, path: []const u8) !void {
        self.import = .{
            .path = try self.gpa.dupe(u8, path),
            .at = self.address(self.viewport.selection.range(self.viewport.sheet).first),
        };
        self.task = .importing;
        var input = try files.Parse.first(self.gpa, path, self.grid.limits);
        errdefer input.deinit();
        try self.jobs.start(files.Parse, files.Parsed, input, self, files.Parse.run, onParsed);
        self.say(false, "Reading {s}…", .{files.shownName(path)});
    }

    fn importFailed(self: *GridView, path: []const u8, err: anyerror) void {
        self.fileFailed("imported", path, err, "The workbook here is unchanged.");
    }

    /// Ends an import that has not landed. The workbook has not been touched.
    pub fn dropImport(self: *GridView) void {
        const import = if (self.import) |*held| held else return;
        self.jobs.cancel();
        if (import.dialog) |dialog| dialog.close();
        if (import.parsed) |*parsed| parsed.deinit();
        self.gpa.free(import.path);
        self.import = null;
        self.task = .none;
    }

    /// Reads the same bytes again under other options. A reading still in
    /// progress is given up, so the last choice wins.
    pub fn reparse(self: *GridView, options: @FieldType(files.Parsed, "options")) void {
        const import = if (self.import) |*held| held else return;
        const parsed = if (import.parsed) |*held| held else return;
        self.startReparse(parsed.source, options) catch |err| {
            self.importFailed(import.path, err);
            return self.dropImport();
        };
        // The reading on screen is no longer what was asked for.
        import.stale = true;
        if (import.dialog) |dialog| dialog.wait();
    }

    fn startReparse(self: *GridView, source: files.Source, options: @FieldType(files.Parsed, "options")) !void {
        var input = try files.Parse.again(self.gpa, source, options, self.grid.limits);
        errdefer input.deinit();
        try self.jobs.start(files.Parse, files.Parsed, input, self, files.Parse.run, onParsed);
    }

    fn onParsed(self: *GridView, result: anyerror!files.Parsed) anyerror!void {
        const import = &self.import.?;
        const parsed = result catch |err| {
            self.importFailed(import.path, err);
            return self.dropImport();
        };
        if (import.parsed) |*old| old.deinit();
        import.parsed = parsed;
        import.stale = false;
        self.showImport() catch |err| {
            self.importFailed(import.path, err);
            self.dropImport();
        };
    }

    fn showImport(self: *GridView) !void {
        const import = &self.import.?;
        const parsed = &import.parsed.?;
        var buf: [400]u8 = undefined;
        const outlook = try self.importOutlook(&buf);
        if (!outlook.ready) self.say(true, "{s}", .{outlook.text}) else self.quiet();
        const w = self.widgets orelse return;
        const fresh = import.dialog == null;
        if (fresh) import.dialog = try files.ImportDialog.open(self.gpa, .{
            .data = self,
            .changed = onImportOptions,
            .accept = onImportAccept,
            .cancel = onImportCancel,
        }, w.window, files.shownName(import.path), self.dark.getUntracked() catch false);
        import.dialog.?.show(parsed, outlook.text, outlook.ready);
        // Over a window that is not on screen there is nothing to show it on.
        if (fresh and c.gtk_widget_get_mapped(widget(w.window)) != 0) import.dialog.?.present();
    }

    /// Where the import lands and what it replaces, or why it cannot be done as it is being read.
    fn importOutlook(self: *GridView, buf: *[400]u8) !struct { text: [:0]const u8, ready: bool } {
        const import = &self.import.?;
        const parsed = &import.parsed.?;
        if (parsed.failure) |err| {
            if (parsed.where) |where| {
                return .{ .ready = false, .text = try std.fmt.bufPrintSentinel(buf, "This cannot be imported as it is: {s}, at line {d}, column {d} ({t}). The workbook is unchanged.", .{ files.problem(err), where.line, where.column, err }, 0) };
            }
            return .{ .ready = false, .text = try std.fmt.bufPrintSentinel(buf, "This cannot be imported as it is: {s} ({t}). The workbook is unchanged.", .{ files.problem(err), err }, 0) };
        }
        if (parsed.table.len == 0) return .{ .ready = false, .text = "There are no rows to import." };
        const range = files.landing(parsed.table, parsed.width, import.at) catch |err| {
            return .{ .ready = false, .text = try std.fmt.bufPrintSentinel(buf, "It would run off the edge of the sheet from the selected cell ({t}). Select a cell nearer A1 and import again.", .{err}, 0) };
        };
        var label: [2 * vp.max_cell_label + 1]u8 = undefined;
        var rows: [display_max]u8 = undefined;
        var cols: [display_max]u8 = undefined;
        var filled_text: [display_max]u8 = undefined;
        const replaced = try files.filledIn(self.grid, range);
        const lands = .{
            grouped(&rows, @floatFromInt(parsed.table.len)), if (parsed.table.len == 1) "" else "s",
            grouped(&cols, @floatFromInt(parsed.width)),     if (parsed.width == 1) "" else "s",
            vp.rangeLabel(&label, range),
        };
        return .{ .ready = true, .text = if (replaced == 0)
            try std.fmt.bufPrintSentinel(buf, "{s} row{s} and {s} column{s} will fill {s}, which is empty now.", lands, 0)
        else
            try std.fmt.bufPrintSentinel(buf, "{s} row{s} and {s} column{s} will fill {s} and replace {s} filled cell{s} there. Undo brings them back.", lands ++ .{ grouped(&filled_text, @floatFromInt(replaced)), if (replaced == 1) "" else "s" }, 0) };
    }

    /// Puts what the preview shows into the workbook as one undo step. False
    /// when there is nothing sound to import or the workbook refused it.
    pub fn acceptImport(self: *GridView) bool {
        const import = if (self.import) |*held| held else return false;
        const parsed = if (import.parsed) |*held| held else return false;
        if (import.stale or parsed.failure != null or parsed.table.len == 0) return false;
        const arena = self.borrow();
        defer self.giveBack();
        defer self.dropImport();
        const changes = files.importChanges(arena, self.grid, parsed.table, parsed.width, import.at) catch |err| {
            self.importFailed(import.path, err);
            return false;
        };
        const after: vp.Selection = .single(import.at.cell);
        if (!self.apply("Import", changes, after)) return false;
        self.reveal(after);
        if (self.notice.len == 0) {
            var rows: [display_max]u8 = undefined;
            var cols: [display_max]u8 = undefined;
            self.say(false, "Imported {s} rows and {s} columns from {s}{s}.", .{
                grouped(&rows, @floatFromInt(parsed.table.len)),
                grouped(&cols, @floatFromInt(parsed.width)),
                files.shownName(import.path),
                if (parsed.options.mode == .text) " as text" else "",
            });
        }
        return true;
    }

    fn onImportOptions(data: *anyopaque, options: @FieldType(files.Parsed, "options")) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        self.reparse(options);
    }

    fn onImportAccept(data: *anyopaque) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        _ = self.acceptImport();
    }

    fn onImportCancel(data: *anyopaque) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        self.dropImport();
        self.quiet();
    }

    // Exporting

    fn onExportAgreed(source: ?*c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        const self = answered(result, data) orelse return;
        if (c.gtk_alert_dialog_choose_finish(@ptrCast(source), result, null) != 1) return;
        const w = self.widgets orelse return;
        const dialog = self.chooser("Export CSV or TSV", &export_kinds) orelse return;
        defer c.g_object_unref(dialog);
        self.suggestName(dialog, ".csv");
        c.gtk_file_dialog_save(dialog, w.window, self.asking, onExportChosen, self);
    }

    fn onExportChosen(source: ?*c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        const self = answered(result, data) orelse return;
        var failure: ?*c.GError = null;
        const file = c.gtk_file_dialog_save_finish(@ptrCast(source), result, &failure);
        const path = self.chosenPath(file, failure) orelse return;
        defer c.g_free(path.ptr);
        const named = self.namedPath(path, ".csv", files.isDelimitedText(path)) catch |err| {
            return self.exportFailed(path, err);
        } orelse return;
        defer self.gpa.free(named);
        self.exportTo(named);
    }

    /// Writes this sheet's values as CSV, or as TSV when the name asks for it.
    /// The workbook is as saved or unsaved afterwards as it was before.
    pub fn exportTo(self: *GridView, path: []const u8) void {
        if (!self.idle()) return;
        self.startExport(path) catch |err| {
            self.endTask();
            self.exportFailed(path, err);
        };
    }

    fn startExport(self: *GridView, path: []const u8) !void {
        self.task_path = try self.gpa.dupe(u8, path);
        const tabs = files.hasExtension(path, ".tsv") or files.hasExtension(path, ".tab");
        const bytes = try files.exportText(self.gpa, self.grid, self.engine, self.viewport.sheet, .{ .delimiter = if (tabs) '\t' else ',' });
        var input = try files.Write.init(self.gpa, path, bytes);
        errdefer input.deinit();
        try self.jobs.start(files.Write, void, input, self, files.Write.run, onExported);
        self.task = .exporting;
        self.say(false, "Exporting {s}…", .{files.shownName(path)});
    }

    fn exportFailed(self: *GridView, path: []const u8, err: anyerror) void {
        self.fileFailed("exported", path, err, "Any earlier file is as it was.");
    }

    fn onExported(self: *GridView, result: anyerror!void) anyerror!void {
        const path = self.task_path.?;
        self.task_path = null;
        self.endTask();
        defer self.gpa.free(path);
        result catch |err| {
            self.exportFailed(path, err);
            return self.afterWrite(false);
        };
        self.say(false, "Exported the values to {s}.{s}", .{ files.shownName(path), if (self.isDirty()) " The workbook itself still has unsaved changes." else "" });
        self.afterWrite(true);
    }

    // Widget callbacks

    fn onDestroy(_: ?*c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        self.unmount();
    }

    fn onUndo(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        self.stepHistory(false);
    }

    fn onRedo(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        self.stepHistory(true);
    }

    fn onStyle(self: *GridView, button: ?*c.GtkToggleButton, flag: StyleFlag) void {
        if (self.syncing) return;
        if (!self.commitEdit()) return self.touch(self.selected);
        self.setStyle(flag, c.gtk_toggle_button_get_active(button) != 0);
    }

    fn onBold(button: ?*c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        onStyle(@ptrCast(@alignCast(data)), button, .bold);
    }

    fn onItalic(button: ?*c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        onStyle(@ptrCast(@alignCast(data)), button, .italic);
    }

    fn onUnderline(button: ?*c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        onStyle(@ptrCast(@alignCast(data)), button, .underline);
    }

    fn onNumberFormat(drop: ?*c.GtkDropDown, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        if (self.syncing) return;
        const w = self.widgets orelse return;
        const chosen = c.gtk_drop_down_get_selected(drop);
        if (chosen >= number_formats.len) return;
        if (self.commitEdit()) self.setNumberFormat(number_formats[chosen].format) else self.touch(self.selected);
        _ = c.gtk_widget_grab_focus(w.area);
    }

    fn onTheme(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const now = self.dark.getUntracked() catch false;
        self.dark.set(!now) catch |err| log.err("reactive write failed: {t}", .{err});
    }

    fn onGoTo(entry: ?*c.GtkEntry, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return;
        if (!self.commitEdit()) return;
        const text = std.mem.span(@as([*:0]const u8, c.gtk_editable_get_text(@ptrCast(entry))));
        const target = vp.parseTarget(text) catch |err| {
            c.gtk_widget_add_css_class(w.name, "error");
            return self.say(true, "{s}", .{switch (err) {
                error.OutOfBounds => "That cell is off the sheet. The last cell is XFD1000000.",
                error.InvalidReference => "Type a cell such as B7, or a range such as A1:C10.",
            }});
        };
        self.viewport.select(.span(target.from, target.to));
        self.viewport.ensureVisible(target.to);
        self.viewport.ensureVisible(target.from);
        self.settle();
        self.moved();
        // The hint has done its work. It comes back when the pointer next arrives.
        c.gtk_widget_set_tooltip_text(w.name, null);
        _ = c.gtk_widget_grab_focus(w.area);
    }

    fn onNameChanged(_: ?*c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return;
        if (self.syncing) return;
        c.gtk_widget_remove_css_class(w.name, "error");
        // Typing has begun, so the hint steps out of the way.
        c.gtk_widget_set_tooltip_text(w.name, null);
    }

    fn onNameHover(_: ?*c.GtkEventControllerMotion, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        if (self.widgets) |w| c.gtk_widget_set_tooltip_text(w.name, name_tip);
    }

    fn onFormulaFocus(_: ?*c.GtkEventController, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        self.typing_in_bar = true;
        if (self.editor.editing == null) self.beginEdit(.in_place, true);
    }

    fn onCellFocus(_: ?*c.GtkEventController, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        self.typing_in_bar = false;
    }

    fn onFormulaChanged(editable: ?*c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return;
        if (self.syncing or self.editor.editing == null) return;
        // Typed text is the user's own: the next click starts a new reference.
        self.endPointing();
        self.syncing = true;
        defer self.syncing = false;
        c.gtk_editable_set_text(@ptrCast(w.cell_text), c.gtk_editable_get_text(editable));
        c.gtk_widget_queue_allocate(w.overlay);
    }

    fn onCellTextChanged(editable: ?*c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return;
        if (self.syncing or self.editor.editing == null) return;
        // Typed text is the user's own: the next click starts a new reference.
        self.endPointing();
        self.syncing = true;
        defer self.syncing = false;
        c.gtk_editable_set_text(@ptrCast(w.formula), c.gtk_editable_get_text(editable));
        c.gtk_widget_queue_allocate(w.overlay);
    }

    /// Typing or pasting that would pass the limit adds nothing, and says so.
    fn onInsertText(editable_field: ?*c.GtkEditable, text: [*c]const u8, length: c_int, _: ?*c_int, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return;
        if (self.syncing) return;
        // The fields count bytes, not characters: 40,000 accented letters are 80,000 bytes.
        const have = std.mem.len(@as([*:0]const u8, c.gtk_editable_get_text(editable_field)));
        const adding = if (length < 0) std.mem.len(@as([*:0]const u8, text)) else @as(usize, @intCast(length));
        if (have + adding <= edit_bytes) return;
        c.g_signal_stop_emission_by_name(@ptrCast(editable_field), "insert-text");
        self.say(true, "A cell holds at most {d} bytes here, so nothing was added.", .{edit_bytes});
        c.gtk_widget_error_bell(w.area);
    }

    /// Lays the in-cell editor exactly over the cell being edited, widening it as the text grows.
    fn onPlaceEditor(_: ?*c.GtkOverlay, child: ?*c.GtkWidget, allocation: ?*c.GdkRectangle, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return 0;
        const at = self.editor.editing orelse return 0;
        if (child != w.cell_text) return 0;
        const v = &self.viewport;
        const rect = v.cellRect(at.cell);
        const page = v.pageRect();
        const on_screen = (at.cell.col < v.frozen_cols or rect.x >= page.x) and (at.cell.row < v.frozen_rows or rect.y >= page.y) and
            rect.x < v.width and rect.y < v.height;
        // Scrolled away, the editor keeps focus and its text but is not shown over other cells.
        c.gtk_widget_set_opacity(w.cell_text, if (on_screen) 1 else 0);
        c.gtk_widget_set_can_target(w.cell_text, @intFromBool(on_screen));

        var min_w: c_int = 0;
        var min_h: c_int = 0;
        c.gtk_widget_measure(w.cell_text, c.GTK_ORIENTATION_HORIZONTAL, -1, &min_w, null, null, null);
        c.gtk_widget_measure(w.cell_text, c.GTK_ORIENTATION_VERTICAL, -1, &min_h, null, null, null);
        const layout = c.gtk_widget_create_pango_layout(w.cell_text, c.gtk_editable_get_text(@ptrCast(w.cell_text)));
        defer c.g_object_unref(layout);
        var text_w: c_int = 0;
        c.pango_layout_get_pixel_size(layout, &text_w, null);

        const x = if (on_screen) rect.x - 1 else page.x;
        const y = if (on_screen) rect.y - 1 else page.y;
        const room = @max(rect.w + 1, v.width - x);
        const wanted = @min(@max(rect.w + 1, @as(f64, @floatFromInt(text_w)) + 2 * pad + 6), room);
        allocation.?.* = .{
            .x = @intFromFloat(x),
            .y = @intFromFloat(y),
            .width = @max(min_w, @as(c_int, @intFromFloat(wanted))),
            .height = @max(min_h, @as(c_int, @intFromFloat(rect.h + 1))),
        };
        return 1;
    }

    fn onResize(_: ?*c.GtkDrawingArea, width: c_int, height: c_int, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        self.viewport.setSize(@floatFromInt(width), @floatFromInt(height));
        self.touch(self.layout);
    }

    fn onFocusChanged(_: ?*c.GObject, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        if (self.widgets) |w| c.gtk_widget_queue_draw(w.area);
    }

    fn onScrollbar(_: ?*c.GtkAdjustment, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return;
        if (self.syncing) return;
        self.viewport.scrollToPx(c.gtk_adjustment_get_value(w.hbar), c.gtk_adjustment_get_value(w.vbar));
        self.touch(self.layout);
    }

    fn onScroll(controller: ?*c.GtkEventControllerScroll, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *GridView = @ptrCast(@alignCast(data));
        const v = &self.viewport;
        var x = dx;
        var y = dy;
        if (c.gtk_event_controller_scroll_get_unit(controller) == c.GDK_SCROLL_UNIT_WHEEL) {
            // One wheel notch is three rows, or one column sideways.
            x *= @floatFromInt(v.metrics.col_width);
            y *= @floatFromInt(3 * v.metrics.row_height);
        }
        const state = c.gtk_event_controller_get_current_event_state(@ptrCast(controller));
        if (has(state, c.GDK_SHIFT_MASK) and x == 0) {
            x = y / 3 * @as(f64, @floatFromInt(v.metrics.col_width)) / @as(f64, @floatFromInt(v.metrics.row_height));
            y = 0;
        }
        v.scrollBy(x, y);
        self.touch(self.layout);
        return 1;
    }

    fn onTooltip(_: ?*c.GtkWidget, x: c_int, y: c_int, keyboard: c.gboolean, tooltip: ?*c.GtkTooltip, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *GridView = @ptrCast(@alignCast(data));
        const v = &self.viewport;
        const at = if (keyboard != 0) v.selection.active else switch (v.hit(@floatFromInt(x), @floatFromInt(y))) {
            .cell => |cell| cell,
            else => return 0,
        };
        var buf: [320]u8 = undefined;
        const text = self.errorNote(&buf, at) orelse return 0;
        c.gtk_tooltip_set_text(tooltip, text.ptr);
        const rect = v.cellRect(at);
        const tip: c.GdkRectangle = .{ .x = @intFromFloat(rect.x), .y = @intFromFloat(rect.y), .width = @intFromFloat(rect.w), .height = @intFromFloat(rect.h) };
        c.gtk_tooltip_set_tip_area(tooltip, &tip);
        return 1;
    }

    // Context menu

    fn menuHandler(comptime item: MenuItem) fn (?*c.GSimpleAction, ?*c.GVariant, ?*anyopaque) callconv(.c) void {
        return struct {
            fn activate(_: ?*c.GSimpleAction, _: ?*c.GVariant, data: ?*anyopaque) callconv(.c) void {
                const self: *GridView = @ptrCast(@alignCast(data));
                self.choose(item);
            }
        }.activate;
    }

    pub fn choose(self: *GridView, item: MenuItem) void {
        if (self.widgets == null) return;
        self.quiet();
        switch (item) {
            .cut => self.copy(true),
            .copy => self.copy(false),
            .paste => self.paste(false),
            .paste_values => self.paste(true),
            .clear => self.clearContents(),
            .fit => self.fitSelectedColumns(),
        }
    }

    fn onMenuPress(_: ?*c.GtkGestureClick, _: c_int, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        self.openMenu(x, y);
    }

    /// Right-click: a click outside the selection selects what was clicked,
    /// so the menu always acts on what the pointer is over. A click inside
    /// keeps the selection. False when there is nothing there to act on, or
    /// an open edit could not be finished first.
    pub fn aim(self: *GridView, x: f64, y: f64) bool {
        if (!self.commitEdit()) return false;
        const v = &self.viewport;
        const sel = v.selection;
        switch (v.hit(x, y)) {
            .outside => return false,
            .corner => v.select(.all(sel.active)),
            .cell => |at| if (!sel.contains(at)) v.select(.single(at)),
            .col_header, .col_resize => |col| {
                if (!((sel.kind == .columns or sel.kind == .all) and sel.hasCol(col))) v.select(.columns(col, col));
            },
            .row_header, .row_resize => |row| {
                if (!((sel.kind == .rows or sel.kind == .all) and sel.hasRow(row))) v.select(.rows(row, row));
            },
            .fill_handle => {},
        }
        self.settle();
        self.touch(self.selected);
        return true;
    }

    fn openMenu(self: *GridView, x: f64, y: f64) void {
        const w = self.widgets orelse return;
        if (!self.aim(x, y)) return;
        _ = c.gtk_widget_grab_focus(w.area);
        const at: c.GdkRectangle = .{ .x = @intFromFloat(x), .y = @intFromFloat(y), .width = 1, .height = 1 };
        c.gtk_popover_set_pointing_to(@ptrCast(w.menu), &at);
        c.gtk_popover_popup(@ptrCast(w.menu));
    }

    /// The Menu key and Shift+F10 open the menu on the active cell.
    fn openMenuAtActive(self: *GridView) void {
        const rect = self.viewport.cellRect(self.viewport.selection.active);
        self.openMenu(rect.x + rect.w / 2, rect.y + rect.h / 2);
    }

    /// Fits each selected column that is on screen to its widest cell on screen.
    fn fitSelectedColumns(self: *GridView) void {
        const sel = self.viewport.selection;
        // Fitting one column moves the ones after it, so the list is taken first.
        var cols: [max_spans]u16 = undefined;
        var count: usize = 0;
        for (self.frame.cols) |col| {
            if (!sel.hasCol(col.index)) continue;
            cols[count] = @intCast(col.index);
            count += 1;
        }
        for (cols[0..count]) |col| self.fitColumn(col);
    }

    // Pointer

    fn onMotion(_: ?*c.GtkEventControllerMotion, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return;
        if (self.drag != .none) return;
        c.gtk_widget_set_cursor_from_name(w.area, switch (self.viewport.hit(x, y)) {
            .col_resize => "col-resize",
            .row_resize => "row-resize",
            .fill_handle => "crosshair",
            .cell => "cell",
            else => "default",
        });
    }

    fn onPressed(gesture: ?*c.GtkGestureClick, presses: c_int, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        _ = gesture;
        if (presses != 2) return;
        switch (self.viewport.hit(x, y)) {
            .cell => if (self.editor.editing == null) self.beginEdit(.in_place, false),
            .col_resize => |col| {
                self.fitColumn(col);
                self.answerPress();
            },
            .row_resize => |row| {
                self.resizeRow(row, @floatFromInt(self.viewport.metrics.row_height));
                self.touch(self.layout);
                self.answerPress();
            },
            else => {},
        }
    }

    /// A double-click on a divider moves the divider out from under the
    /// pointer. The same press also starts a drag, before or after this, and
    /// that drag must neither resize again nor select the header now there.
    fn answerPress(self: *GridView) void {
        self.drag = .none;
        self.press_answered = true;
    }

    fn onReleased(_: ?*c.GtkGestureClick, _: c_int, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        self.press_answered = false;
    }

    /// Double-click on a divider: as wide as the widest cell now on screen in that column.
    fn fitColumn(self: *GridView, col: u16) void {
        const w = self.widgets orelse return;
        const layout = c.gtk_widget_create_pango_layout(w.area, null);
        defer c.g_object_unref(layout);
        var widest: c_int = 0;
        for (self.frame.cells) |shown| {
            if (shown.at.col != col) continue;
            c.pango_layout_set_text(layout, shown.text.ptr, @intCast(shown.text.len));
            var text_w: c_int = 0;
            c.pango_layout_get_pixel_size(layout, &text_w, null);
            // Bold text runs a little wider than the plain measure.
            if (shown.format.style.bold) text_w += @divTrunc(text_w, 12) + 2;
            widest = @max(widest, text_w);
        }
        const size: f64 = if (widest == 0) @floatFromInt(self.viewport.metrics.col_width) else @as(f64, @floatFromInt(widest)) + 2 * pad + 2;
        self.resizeCol(col, size);
        self.touch(self.layout);
    }

    /// The one way the view changes a column's width, so the file knows of it.
    fn resizeCol(self: *GridView, col: u16, size: f64) void {
        const before = self.viewport.cols.size(col);
        self.viewport.resizeCol(self.gpa, col, size) catch return;
        if (self.viewport.cols.size(col) != before) self.resized();
    }

    fn resizeRow(self: *GridView, row: u32, size: f64) void {
        const before = self.viewport.rows.size(row);
        self.viewport.resizeRow(self.gpa, row, size) catch return;
        if (self.viewport.rows.size(row) != before) self.resized();
    }

    fn resized(self: *GridView) void {
        self.sizes += 1;
        self.touch(self.file);
    }

    fn onDragBegin(gesture: ?*c.GtkGestureDrag, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return;
        const v = &self.viewport;
        self.drag = .none;
        self.drag_x = x;
        self.drag_y = y;
        self.drag_start_x = x;
        self.drag_start_y = y;
        if (self.press_answered) {
            self.press_answered = false;
            return;
        }
        const target = v.hit(x, y);
        const finishes_edit = self.editor.editing != null;
        if (finishes_edit) {
            // A formula waiting for a reference takes the clicked cell's name and stays open.
            if (target == .cell and self.pointAt(target.cell, target.cell)) {
                self.drag = .{ .point = target.cell };
                return;
            }
            // Otherwise a click on another cell finishes the edit first. A refused edit stays open.
            if (target == .cell and std.meta.eql(target.cell, self.editor.editing.?.cell)) return;
            if (!self.commitEdit()) return;
        }
        _ = c.gtk_widget_grab_focus(w.area);
        const state = c.gtk_event_controller_get_current_event_state(@ptrCast(gesture));
        const shift = has(state, c.GDK_SHIFT_MASK);
        switch (target) {
            .outside => return,
            .corner => v.select(.all(v.selection.active)),
            .cell => |at| {
                if (shift) v.extendTo(at) else v.select(.single(at));
                self.drag = .cells;
            },
            .col_header => |col| {
                if (shift and v.selection.kind == .columns) v.extendTo(.{ .row = 0, .col = col }) else v.select(.columns(col, col));
                self.drag = .columns;
            },
            .row_header => |row| {
                if (shift and v.selection.kind == .rows) v.extendTo(.{ .row = row, .col = 0 }) else v.select(.rows(row, row));
                self.drag = .rows;
            },
            .col_resize => |col| self.drag = .{ .resize_col = .{ .col = col, .size = @floatFromInt(v.cols.size(col)) } },
            .row_resize => |row| self.drag = .{ .resize_row = .{ .row = row, .size = @floatFromInt(v.rows.size(row)) } },
            .fill_handle => self.drag = .{ .fill = v.selection.range(v.sheet) },
        }
        // What the finished edit had to say stays up: it is about the cell just left.
        if (!finishes_edit) self.quiet();
        self.moved();
    }

    fn onDragUpdate(gesture: ?*c.GtkGestureDrag, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        var x: f64 = 0;
        var y: f64 = 0;
        if (c.gtk_gesture_drag_get_start_point(gesture, &x, &y) == 0) return;
        self.drag_x = x + dx;
        self.drag_y = y + dy;
        self.dragTo(self.drag_x, self.drag_y);
        // Past an edge the sheet keeps scrolling while the pointer rests there.
        const v = &self.viewport;
        const page = v.pageRect();
        const outside = self.drag_x < page.x or self.drag_y < page.y or self.drag_x > v.width or self.drag_y > v.height;
        const scrolls = self.drag == .cells or self.drag == .rows or self.drag == .columns or self.drag == .fill or self.drag == .point;
        if (outside and scrolls) self.startTick() else self.stopTick();
    }

    fn dragTo(self: *GridView, x: f64, y: f64) void {
        const v = &self.viewport;
        switch (self.drag) {
            .none => return,
            .cells, .rows, .columns => v.extendTo(v.nearestCell(x, y)),
            .resize_col => |from| self.resizeCol(from.col, from.size + (x - self.drag_start_x)),
            .resize_row => |from| self.resizeRow(from.row, from.size + (y - self.drag_start_y)),
            .fill => |source| {
                self.fill_to = fillTarget(source, v.nearestCell(x, y));
                v.ensureVisible(v.nearestCell(x, y));
            },
            // The reference grows with the drag, live in the formula and on the grid.
            .point => |from| _ = self.pointAt(from, v.nearestCell(x, y)),
        }
        self.moved();
    }

    fn onDragEnd(_: ?*c.GtkGestureDrag, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        self.stopTick();
        const drag = self.drag;
        self.drag = .none;
        if (drag == .fill) {
            const target = self.fill_to;
            self.fill_to = null;
            if (target) |to| self.fill(drag.fill, to);
        }
        self.moved();
    }

    fn startTick(self: *GridView) void {
        const w = self.widgets orelse return;
        if (self.tick == 0) self.tick = c.gtk_widget_add_tick_callback(w.area, onTick, self, null);
    }

    fn stopTick(self: *GridView) void {
        const w = self.widgets orelse return;
        if (self.tick != 0) c.gtk_widget_remove_tick_callback(w.area, self.tick);
        self.tick = 0;
    }

    /// One frame of edge scrolling during a drag. Runs only while the pointer is past an edge.
    fn onTick(_: ?*c.GtkWidget, _: ?*c.GdkFrameClock, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *GridView = @ptrCast(@alignCast(data));
        const v = &self.viewport;
        const page = v.pageRect();
        const past_x = if (self.drag_x < page.x) self.drag_x - page.x else @max(0, self.drag_x - v.width);
        const past_y = if (self.drag_y < page.y) self.drag_y - page.y else @max(0, self.drag_y - v.height);
        // Faster the further out, held to a pace the eye can follow.
        const dx = std.math.clamp(past_x * 0.5, -60, 60);
        const dy = std.math.clamp(past_y * 0.5, -60, 60);
        v.scrollBy(if (self.drag == .rows) 0 else dx, if (self.drag == .columns) 0 else dy);
        const before_x = v.scroll_x;
        const before_y = v.scroll_y;
        self.dragTo(self.drag_x, self.drag_y);
        // Extending the selection must not snap the view back from where the drag has taken it.
        if (self.drag != .fill) v.scrollToPx(before_x, before_y);
        return 1;
    }
};

fn inside(range: t.Range, at: t.CellCoord) bool {
    return at.row >= range.first.row and at.row <= range.last.row and at.col >= range.first.col and at.col <= range.last.col;
}

/// Every cell of a range, row by row.
const Cells = struct {
    range: t.Range,
    next_row: u32,
    next_col: u32,

    fn over(range: t.Range) Cells {
        return .{ .range = range, .next_row = range.first.row, .next_col = range.first.col };
    }

    fn next(self: *Cells) ?t.CellCoord {
        if (self.next_row > self.range.last.row) return null;
        const at: t.CellCoord = .{ .row = self.next_row, .col = @intCast(self.next_col) };
        if (self.next_col == self.range.last.col) {
            self.next_col = self.range.first.col;
            self.next_row += 1;
        } else self.next_col += 1;
        return at;
    }
};

/// Draws one frame. Lives for a single draw call.
const Painter = struct {
    view: *GridView,
    cr: *c.cairo_t,
    width: f64,
    height: f64,
    palette: Palette,
    /// Device pixels per logical pixel.
    scale: f64,
    layout: *c.PangoLayout,
    focused: bool,
    fonts: [4]?*c.PangoFontDescription = @splat(null),
    underline: ?*c.PangoAttrList = null,
    font: u2 = 0,
    underlined: bool = false,

    fn deinit(self: *Painter) void {
        for (self.fonts) |font| {
            if (font) |desc| c.pango_font_description_free(desc);
        }
        if (self.underline) |list| c.pango_attr_list_unref(list);
        c.g_object_unref(self.layout);
    }

    fn color(self: *Painter, rgb: u24, alpha: f64) void {
        const r: f64 = @floatFromInt(rgb >> 16);
        const gr: f64 = @floatFromInt((rgb >> 8) & 0xff);
        const b: f64 = @floatFromInt(rgb & 0xff);
        c.cairo_set_source_rgba(self.cr, r / 255, gr / 255, b / 255, alpha);
    }

    fn rect(self: *Painter, rgb: u24, alpha: f64, x: f64, y: f64, w: f64, h: f64) void {
        if (w <= 0 or h <= 0) return;
        self.color(rgb, alpha);
        c.cairo_rectangle(self.cr, x, y, w, h);
        c.cairo_fill(self.cr);
    }

    /// The width of a hairline: a whole number of device pixels, never a blur.
    fn hair(self: *Painter) f64 {
        return @max(1, @floor(self.scale)) / self.scale;
    }

    /// The centre of a hairline that ends exactly on the logical boundary `at`.
    fn snap(self: *Painter, at: f64) f64 {
        return (@round(at * self.scale) - @max(1, @floor(self.scale)) / 2) / self.scale;
    }

    fn vline(self: *Painter, x: f64, y0: f64, y1: f64) void {
        const at = self.snap(x);
        c.cairo_move_to(self.cr, at, y0);
        c.cairo_line_to(self.cr, at, y1);
    }

    fn hline(self: *Painter, y: f64, x0: f64, x1: f64) void {
        const at = self.snap(y);
        c.cairo_move_to(self.cr, x0, at);
        c.cairo_line_to(self.cr, x1, at);
    }

    fn stroke(self: *Painter, rgb: u24, alpha: f64) void {
        self.color(rgb, alpha);
        c.cairo_set_line_width(self.cr, self.hair());
        c.cairo_stroke(self.cr);
    }

    /// Bit 0 is bold, bit 1 italic. Descriptions are made on first use.
    fn setFont(self: *Painter, bold: bool, italic: bool, underlined: bool) void {
        const index: u2 = @as(u2, @intFromBool(bold)) | (@as(u2, @intFromBool(italic)) << 1);
        if (index != self.font) {
            if (self.fonts[index] == null) {
                const context = c.pango_layout_get_context(self.layout);
                const desc = c.pango_font_description_copy(c.pango_context_get_font_description(context));
                if (bold) c.pango_font_description_set_weight(desc, c.PANGO_WEIGHT_BOLD);
                if (italic) c.pango_font_description_set_style(desc, c.PANGO_STYLE_ITALIC);
                self.fonts[index] = desc;
            }
            c.pango_layout_set_font_description(self.layout, if (index == 0) null else self.fonts[index]);
            self.font = index;
        }
        if (underlined != self.underlined) {
            if (self.underline == null) {
                self.underline = c.pango_attr_list_new();
                c.pango_attr_list_insert(self.underline, c.pango_attr_underline_new(c.PANGO_UNDERLINE_SINGLE));
            }
            c.pango_layout_set_attributes(self.layout, if (underlined) self.underline else null);
            self.underlined = underlined;
        }
    }

    const Size = struct { w: f64, h: f64 };

    fn measure(self: *Painter, text: []const u8) Size {
        c.pango_layout_set_text(self.layout, text.ptr, @intCast(text.len));
        var w: c_int = 0;
        var h: c_int = 0;
        c.pango_layout_get_pixel_size(self.layout, &w, &h);
        return .{ .w = @floatFromInt(w), .h = @floatFromInt(h) };
    }

    /// Shows the text last measured, with its top-left corner on a whole pixel.
    fn show(self: *Painter, x: f64, y: f64) void {
        c.cairo_move_to(self.cr, @round(x), @round(y));
        c.pango_cairo_show_layout(self.cr, self.layout);
    }

    fn paint(self: *Painter) void {
        const v = &self.view.viewport;
        const p = self.palette;
        const hw: f64 = @floatFromInt(v.metrics.header_width);
        const hh: f64 = @floatFromInt(v.metrics.header_height);
        self.rect(p.base, 1, 0, 0, self.width, self.height);

        const frozen_w: f64 = @floatFromInt(v.cols.offset(v.frozen_cols));
        const frozen_h: f64 = @floatFromInt(v.rows.offset(v.frozen_rows));
        for ([_]bool{ false, true }) |frozen_rows| {
            for ([_]bool{ false, true }) |frozen_cols| {
                const pane: vp.Rect = .{
                    .x = if (frozen_cols) hw else hw + frozen_w,
                    .y = if (frozen_rows) hh else hh + frozen_h,
                    .w = if (frozen_cols) frozen_w else self.width - hw - frozen_w,
                    .h = if (frozen_rows) frozen_h else self.height - hh - frozen_h,
                };
                if (pane.w <= 0 or pane.h <= 0) continue;
                c.cairo_save(self.cr);
                c.cairo_rectangle(self.cr, pane.x, pane.y, pane.w, pane.h);
                c.cairo_clip(self.cr);
                self.paintPane(pane, frozen_cols, frozen_rows);
                c.cairo_restore(self.cr);
            }
        }
        // The edge of a frozen pane.
        if (frozen_w > 0) self.vline(hw + frozen_w, hh, self.height);
        if (frozen_h > 0) self.hline(hh + frozen_h, hw, self.width);
        if (frozen_w > 0 or frozen_h > 0) self.stroke(p.header_text, 0.6);

        self.paintHeaders(hw, hh, frozen_w, frozen_h);

        // The line a divider will land on while it is dragged.
        switch (self.view.drag) {
            .resize_col => |from| {
                const edge = v.cellRect(.{ .row = 0, .col = from.col });
                self.vline(edge.x + edge.w, 0, self.height);
                self.stroke(p.accent, 1);
            },
            .resize_row => |from| {
                const edge = v.cellRect(.{ .row = from.row, .col = 0 });
                self.hline(edge.y + edge.h, 0, self.width);
                self.stroke(p.accent, 1);
            },
            else => {},
        }
    }

    fn paintPane(self: *Painter, pane: vp.Rect, frozen_cols: bool, frozen_rows: bool) void {
        const view = self.view;
        const v = &view.viewport;
        const p = self.palette;
        const frame = &view.frame;
        const sel = v.selection;
        const range = sel.range(v.sheet);

        // Fills the user chose.
        for (frame.cells) |shown| {
            const fill = shown.format.style.fill_rgb orelse continue;
            const col = frame.cols[shown.col];
            const row = frame.rows[shown.row];
            if (col.frozen != frozen_cols or row.frozen != frozen_rows) continue;
            self.rect(fill, 1, col.start, row.start, col.size, row.size);
        }

        // The selection's tint, with the active cell left clear.
        const tint = self.clipped(v.rangeRect(range), pane);
        if (!sel.isSingle()) {
            self.rect(p.accent, 0.11, tint.x, tint.y, tint.w, tint.h);
            const active = v.cellRect(sel.active);
            self.rect(p.base, 1, active.x, active.y, active.w - 1, active.h - 1);
        }

        // Gridlines: one hairline on each cell's last row and column of pixels.
        for (frame.cols) |col| {
            if (col.frozen == frozen_cols) self.vline(col.start + col.size, pane.y, pane.y + pane.h);
        }
        for (frame.rows) |row| {
            if (row.frozen == frozen_rows) self.hline(row.start + row.size, pane.x, pane.x + pane.w);
        }
        self.stroke(p.line, 1);
        if (!sel.isSingle() and view.editor.editing == null) {
            // A thin ring marks the active cell inside a larger selection.
            const active = v.cellRect(sel.active);
            c.cairo_rectangle(self.cr, active.x - 0.5, active.y - 0.5, active.w, active.h);
            self.color(p.accent, 0.9);
            c.cairo_set_line_width(self.cr, 1);
            c.cairo_stroke(self.cr);
        }

        // Contents.
        for (frame.cells, 0..) |shown, i| {
            const col = frame.cols[shown.col];
            const row = frame.rows[shown.row];
            if (col.frozen != frozen_cols or row.frozen != frozen_rows) continue;
            if (shown.text.len == 0) continue;
            // Text may run on over empty neighbours, up to the next cell in its row that shows something.
            var limit = pane.x + pane.w;
            for (frame.cells[i + 1 ..]) |later| {
                if (later.row != shown.row) break;
                if (later.text.len == 0 and later.format.style.fill_rgb == null) continue;
                const next = frame.cols[later.col];
                if (next.frozen == col.frozen) limit = next.start;
                break;
            }
            self.paintCell(shown, col, row, limit);
        }
        self.setFont(false, false, false);

        // Borders the user chose.
        for (frame.cells) |shown| {
            const borders = shown.format.style.borders;
            if (!(borders.top or borders.right or borders.bottom or borders.left)) continue;
            const col = frame.cols[shown.col];
            const row = frame.rows[shown.row];
            if (col.frozen != frozen_cols or row.frozen != frozen_rows) continue;
            if (borders.top) self.hline(row.start, col.start - 1, col.start + col.size);
            if (borders.bottom) self.hline(row.start + row.size, col.start - 1, col.start + col.size);
            if (borders.left) self.vline(col.start, row.start - 1, row.start + row.size);
            if (borders.right) self.vline(col.start + col.size, row.start - 1, row.start + row.size);
            self.stroke(p.text, 1);
        }

        // The copied or cut cells.
        if (view.clip) |clip| {
            const r = v.rangeRect(clip.range);
            const dashes = [_]f64{ 4, 3 };
            c.cairo_set_dash(self.cr, &dashes, dashes.len, 0);
            c.cairo_rectangle(self.cr, r.x - 0.5, r.y - 0.5, r.w, r.h);
            self.color(p.accent, if (clip.cut) 1 else 0.7);
            c.cairo_set_line_width(self.cr, 1);
            c.cairo_stroke(self.cr);
            c.cairo_set_dash(self.cr, null, 0, 0);
        }

        // The selection's border, two pixels over the gridlines around it.
        const r = v.rangeRect(range);
        const editing = view.editor.editing != null;
        if (!editing) {
            c.cairo_rectangle(self.cr, r.x, r.y, r.w - 1, r.h - 1);
            self.color(p.accent, if (self.focused) 1 else 0.55);
            c.cairo_set_line_width(self.cr, 2);
            c.cairo_stroke(self.cr);
        }

        // The cells the formula being typed is pointed at.
        if (view.point_range) |pointed| {
            const at = v.rangeRect(pointed);
            const shade = self.clipped(at, pane);
            self.rect(p.point, 0.12, shade.x, shade.y, shade.w, shade.h);
            const dashes = [_]f64{ 5, 3 };
            c.cairo_set_dash(self.cr, &dashes, dashes.len, 0);
            c.cairo_rectangle(self.cr, at.x, at.y, at.w - 1, at.h - 1);
            self.color(p.point, 1);
            c.cairo_set_line_width(self.cr, 2);
            c.cairo_stroke(self.cr);
            c.cairo_set_dash(self.cr, null, 0, 0);
        }

        // Where a fill would land.
        if (view.fill_to) |to| {
            const target = v.rangeRect(to);
            const dashes = [_]f64{ 3, 3 };
            c.cairo_set_dash(self.cr, &dashes, dashes.len, 0);
            c.cairo_rectangle(self.cr, target.x, target.y, target.w - 1, target.h - 1);
            self.color(p.accent, 1);
            c.cairo_set_line_width(self.cr, 2);
            c.cairo_stroke(self.cr);
            c.cairo_set_dash(self.cr, null, 0, 0);
        }

        // The fill handle: a dot on the bottom-right corner, ringed so it reads on any fill.
        if (!editing) {
            if (v.fillHandle()) |handle| {
                c.cairo_arc(self.cr, handle.x - 1, handle.y - 1, 5, 0, 2 * std.math.pi);
                self.color(p.base, 1);
                c.cairo_fill(self.cr);
                c.cairo_arc(self.cr, handle.x - 1, handle.y - 1, 3.5, 0, 2 * std.math.pi);
                self.color(p.accent, 1);
                c.cairo_fill(self.cr);
            }
        }
    }

    fn clipped(_: *Painter, r: vp.Rect, to: vp.Rect) vp.Rect {
        const x0 = @max(r.x, to.x);
        const y0 = @max(r.y, to.y);
        const x1 = @min(r.x + r.w, to.x + to.w);
        const y1 = @min(r.y + r.h, to.y + to.h);
        return .{ .x = x0, .y = y0, .w = @max(0, x1 - x0), .h = @max(0, y1 - y0) };
    }

    fn paintCell(self: *Painter, shown: Shown, col: vp.Span, row: vp.Span, limit: f64) void {
        const p = self.palette;
        const style = shown.format.style;
        self.setFont(style.bold, style.italic, style.underline);
        var text = shown.text;
        var size = self.measure(text);
        const inner = col.size - 2 * pad - 1;
        const text_y = row.start + (row.size - 1 - size.h) / 2;

        const Side = enum { left, center, right };
        const side: Side = switch (style.alignment) {
            .left => .left,
            .center => .center,
            .right => .right,
            .automatic => switch (shown.kind) {
                .number, .date => .right,
                .boolean, .err => .center,
                .text => .left,
            },
        };

        // A number that does not fit is never shown cut short: it would read as another number.
        var hashes: [64]u8 = @splat('#');
        if ((shown.kind == .number or shown.kind == .date) and size.w > inner) {
            const one = self.measure("#").w;
            const fits: usize = if (inner <= 0 or one <= 0) 0 else @intFromFloat(@floor(inner / one));
            text = hashes[0..@min(@max(fits, 1), hashes.len)];
            size = self.measure(text);
        }

        const clip_x = col.start;
        var clip_w = col.size - 1;
        if (shown.kind == .text and side == .left and size.w > inner and limit > col.start + col.size) {
            clip_w = @min(limit - col.start - 1, size.w + 2 * pad);
            // Take out each gridline the text runs across, keeping the selection's tint.
            const sel = self.view.viewport.selection;
            for (self.view.frame.cols[shown.col..]) |crossed| {
                const line = crossed.start + crossed.size - 1;
                if (line >= col.start + clip_w) break;
                self.rect(style.fill_rgb orelse p.base, 1, line, row.start, 1, row.size - 1);
                const at: t.CellCoord = .{ .row = row.index, .col = @intCast(crossed.index) };
                if (!sel.isSingle() and sel.contains(at) and !std.meta.eql(at, sel.active)) self.rect(p.accent, 0.11, line, row.start, 1, row.size - 1);
            }
        }

        c.cairo_save(self.cr);
        c.cairo_rectangle(self.cr, clip_x, row.start, clip_w, row.size - 1);
        c.cairo_clip(self.cr);
        const x = switch (side) {
            .left => col.start + pad,
            .right => col.start + col.size - 1 - pad - size.w,
            .center => col.start + (col.size - 1 - size.w) / 2,
        };
        if (shown.kind == .err) {
            // An error wears a pill so it is never mistaken for data.
            const pill_w = @min(size.w + 14, col.size - 5);
            const pill_h = @min(size.h + 4, row.size - 5);
            const pill_x = col.start + (col.size - 1 - pill_w) / 2;
            const pill_y = row.start + (row.size - 1 - pill_h) / 2;
            self.rounded(pill_x, pill_y, pill_w, pill_h, @min(pill_h / 2, 9));
            self.color(p.bad_fill, 1);
            c.cairo_fill(self.cr);
            self.color(p.bad, 1);
            _ = self.measure(text);
            self.show(@max(x, pill_x + 3), text_y);
        } else {
            self.color(style.text_rgb orelse if (shown.kind == .boolean) p.muted else p.text, 1);
            self.show(x, text_y);
        }
        c.cairo_restore(self.cr);
    }

    fn rounded(self: *Painter, x: f64, y: f64, w: f64, h: f64, radius: f64) void {
        const pi = std.math.pi;
        c.cairo_new_sub_path(self.cr);
        c.cairo_arc(self.cr, x + w - radius, y + radius, radius, -pi / 2.0, 0);
        c.cairo_arc(self.cr, x + w - radius, y + h - radius, radius, 0, pi / 2.0);
        c.cairo_arc(self.cr, x + radius, y + h - radius, radius, pi / 2.0, pi);
        c.cairo_arc(self.cr, x + radius, y + radius, radius, pi, 3.0 * pi / 2.0);
        c.cairo_close_path(self.cr);
    }

    fn paintHeaders(self: *Painter, hw: f64, hh: f64, frozen_w: f64, frozen_h: f64) void {
        const view = self.view;
        const v = &view.viewport;
        const p = self.palette;
        const frame = &view.frame;
        const sel = v.selection;
        const whole_cols = sel.kind == .columns or sel.kind == .all;
        const whole_rows = sel.kind == .rows or sel.kind == .all;

        // Column letters.
        self.rect(p.header, 1, hw, 0, self.width - hw, hh);
        for ([_]bool{ true, false }) |frozen| {
            c.cairo_save(self.cr);
            const from = if (frozen) hw else hw + frozen_w;
            c.cairo_rectangle(self.cr, from, 0, if (frozen) frozen_w else self.width - from, hh);
            c.cairo_clip(self.cr);
            for (frame.cols) |col| {
                if (col.frozen != frozen) continue;
                const chosen = sel.hasCol(col.index);
                if (chosen and whole_cols) {
                    self.rect(p.accent, 1, col.start, 0, col.size, hh);
                } else if (chosen) {
                    self.rect(p.accent, 0.16, col.start, 0, col.size, hh);
                    self.rect(p.accent, 1, col.start - 1, hh - 2, col.size + 1, 2);
                }
                var letters: [vp.max_col_label]u8 = undefined;
                self.setFont(chosen, false, false);
                const size = self.measure(vp.colLabel(&letters, col.index));
                self.color(if (chosen and whole_cols) p.on_accent else if (chosen) p.accent else p.header_text, 1);
                self.show(col.start + (col.size - 1 - size.w) / 2, (hh - 1 - size.h) / 2);
                self.vline(col.start + col.size, 0, hh);
                self.stroke(if (chosen and whole_cols) p.on_accent else p.header_line, if (chosen and whole_cols) 0.35 else 1);
            }
            c.cairo_restore(self.cr);
        }

        // Row numbers.
        self.rect(p.header, 1, 0, hh, hw, self.height - hh);
        for ([_]bool{ true, false }) |frozen| {
            c.cairo_save(self.cr);
            const from = if (frozen) hh else hh + frozen_h;
            c.cairo_rectangle(self.cr, 0, from, hw, if (frozen) frozen_h else self.height - from);
            c.cairo_clip(self.cr);
            for (frame.rows) |row| {
                if (row.frozen != frozen) continue;
                const chosen = sel.hasRow(row.index);
                if (chosen and whole_rows) {
                    self.rect(p.accent, 1, 0, row.start, hw, row.size);
                } else if (chosen) {
                    self.rect(p.accent, 0.16, 0, row.start, hw, row.size);
                    self.rect(p.accent, 1, hw - 2, row.start - 1, 2, row.size + 1);
                }
                var digits: [8]u8 = undefined;
                const text = std.fmt.bufPrint(&digits, "{d}", .{row.index + 1}) catch "";
                self.setFont(chosen, false, false);
                const size = self.measure(text);
                self.color(if (chosen and whole_rows) p.on_accent else if (chosen) p.accent else p.header_text, 1);
                self.show((hw - 1 - size.w) / 2, row.start + (row.size - 1 - size.h) / 2);
                self.hline(row.start + row.size, 0, hw);
                self.stroke(if (chosen and whole_rows) p.on_accent else p.header_line, if (chosen and whole_rows) 0.35 else 1);
            }
            c.cairo_restore(self.cr);
        }
        self.setFont(false, false, false);

        // A soft shadow under each header once cells have scrolled beneath it.
        if (v.scroll_y > 0) self.shadow(hw, hh + frozen_h, self.width - hw, 5, false);
        if (v.scroll_x > 0) self.shadow(hw + frozen_w, hh, 5, self.height - hh, true);

        // The corner selects everything.
        self.rect(p.header, 1, 0, 0, hw, hh);
        c.cairo_move_to(self.cr, hw - 5, hh - 5);
        c.cairo_line_to(self.cr, hw - 5, hh - 14);
        c.cairo_line_to(self.cr, hw - 14, hh - 5);
        c.cairo_close_path(self.cr);
        self.color(if (sel.kind == .all) p.accent else p.header_line, 1);
        c.cairo_fill(self.cr);

        // The headers' own edges.
        self.hline(hh, 0, self.width);
        self.vline(hw, 0, self.height);
        self.stroke(p.header_line, 1);
    }

    fn shadow(self: *Painter, x: f64, y: f64, w: f64, h: f64, sideways: bool) void {
        const strength: f64 = if (self.palette.base == Palette.dark.base) 0.35 else 0.10;
        const gradient = if (sideways) c.cairo_pattern_create_linear(x, 0, x + w, 0) else c.cairo_pattern_create_linear(0, y, 0, y + h);
        defer c.cairo_pattern_destroy(gradient);
        c.cairo_pattern_add_color_stop_rgba(gradient, 0, 0, 0, 0, strength);
        c.cairo_pattern_add_color_stop_rgba(gradient, 1, 0, 0, 0, 0);
        c.cairo_set_source(self.cr, gradient);
        c.cairo_rectangle(self.cr, x, y, w, h);
        c.cairo_fill(self.cr);
    }
};
