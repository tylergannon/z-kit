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
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const t = @import("../types.zig");
const Grid = @import("../model/grid.zig").Grid;
const History = @import("../model/history.zig").History;
const Engine = @import("../recalc/engine.zig").Engine;
const vp = @import("viewport.zig");
const ed = @import("editor.zig");
const Viewport = vp.Viewport;
const Editor = ed.Editor;

const log = std.log.scoped(.sheets);

/// The most cells one action may touch or one selection may total. Larger
/// requests are refused whole, with a notice, before anything is read.
const bulk_cells = 1_000_000;
const totals_cells = 100_000;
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

/// What the status bar says about the selection.
pub const Totals = struct {
    total: f64 = 0,
    /// The low-order part a plain running sum would have dropped.
    carry: f64 = 0,
    numbers: u64 = 0,
    filled: u64 = 0,
    cells: u64 = 0,
    /// The selection was too large to read, so only its size is known.
    unread: bool = false,

    pub fn add(self: *Totals, value: t.Value) void {
        if (value != .blank) self.filled += 1;
        if (value != .number) return;
        const x = value.number;
        const next = self.total + x;
        self.carry += if (@abs(self.total) >= @abs(x)) (self.total - next) + x else (x - next) + self.total;
        self.total = next;
        self.numbers += 1;
    }

    pub fn sum(self: Totals) f64 {
        return self.total + self.carry;
    }

    pub fn average(self: Totals) ?f64 {
        return if (self.numbers == 0) null else self.sum() / @as(f64, @floatFromInt(self.numbers));
    }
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
    err: ?t.ErrorCode = null,
    origin: ?t.Address = null,
};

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
};

const Notice = struct {
    buf: [240]u8 = undefined,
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
    items: [64]Item = undefined,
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
    totals: ?g.Memo(Totals) = null,

    /// Lives for one user action.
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
    /// The text the open edit began with, when it began with the cell's content.
    edit_offered: std.ArrayList(u8) = .empty,
    edit_has_offer: bool = false,
    /// A clipboard read in flight, with where and how it will land.
    paste_cancel: ?*c.GCancellable = null,
    paste_target: t.Range = undefined,
    paste_values: bool = false,
    widgets: ?Widgets = null,
    connections: Connections = .{},

    pub fn init(owner: g.Owner, grid: *Grid, history: *History, engine: *Engine) !GridView {
        const scope = try owner.child();
        errdefer scope.deinit();
        const gpa = owner.rt.allocator;
        return .{
            .owner = scope,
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
        self.owner.deinit();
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
        c.gtk_drawing_area_set_draw_func(@ptrCast(w.area), null, null, null);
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
        if (self.notice.len == 0) return;
        self.notice.len = 0;
        self.touch(self.status);
    }

    // Building the widgets

    fn build(self: *GridView, window: *c.GtkWindow) void {
        const root = widget(c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0));
        c.gtk_widget_add_css_class(root, "sheet-root");

        // Toolbar
        const bar = widget(c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 2));
        c.gtk_widget_add_css_class(bar, "sheet-toolbar");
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
        const spacer = widget(c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0));
        c.gtk_widget_set_hexpand(spacer, 1);
        const theme = widget(c.gtk_button_new_with_label("Dark"));
        c.gtk_widget_add_css_class(theme, "sheet-theme");
        c.gtk_widget_set_focus_on_click(theme, 0);
        c.gtk_widget_set_tooltip_text(theme, "Switch between the light and dark look");
        for ([_]*c.GtkWidget{ undo, redo, separator(), bold, italic, underline, separator(), number_format, spacer, theme }) |child| {
            c.gtk_box_append(@ptrCast(bar), child);
        }

        // Name box and formula bar
        const row = widget(c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0));
        c.gtk_widget_add_css_class(row, "sheet-formula-row");
        const name = widget(c.gtk_entry_new());
        c.gtk_widget_add_css_class(name, "sheet-name");
        c.gtk_editable_set_width_chars(@ptrCast(name), 11);
        c.gtk_editable_set_max_width_chars(@ptrCast(name), 11);
        c.gtk_widget_set_tooltip_text(name, "Go to a cell or range, such as B7 or A1:C10");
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
        c.gtk_widget_add_controller(area, @ptrCast(click));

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
        return label;
    }

    // Reactive effects

    fn react(self: *GridView) !void {
        self.totals = try g.Memo(Totals).new(self.owner, self, computeTotals);
        _ = try g.RenderEffect.new(self.owner, self, frameEffect);
        _ = try g.RenderEffect.new(self.owner, self, selectionEffect);
        _ = try g.RenderEffect.new(self.owner, self, statusEffect);
        _ = try g.RenderEffect.new(self.owner, self, themeEffect);
    }

    /// The value the engine publishes, or the cell's own content when the
    /// engine cannot give one yet.
    fn valueOf(self: *GridView, at: t.Address, cell: t.Cell) t.Value {
        return self.engine.value(at) catch switch (cell.content) {
            .literal => |literal| literal,
            .formula => |source| .{ .text = source },
        };
    }

    fn computeTotals(self: *GridView) anyerror!Totals {
        try self.selected.track();
        try self.document.track();
        const range = self.viewport.selection.range(self.viewport.sheet);
        var totals: Totals = .{ .cells = range.count() };
        if (totals.cells > totals_cells) {
            totals.unread = true;
            return totals;
        }
        var row = range.first.row;
        while (row <= range.last.row) : (row += 1) {
            var col: u32 = range.first.col;
            while (col <= range.last.col) : (col += 1) {
                const at = self.address(.{ .row = row, .col = @intCast(col) });
                const cell = self.grid.read(at) catch continue;
                totals.add(self.valueOf(at, cell));
            }
        }
        return totals;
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
                const value = self.valueOf(at, cell);
                if (value == .blank and std.meta.eql(cell.format, t.Format{})) continue;
                var text = ed.prefix(displayText(&buf, value, cell.format), shown_bytes);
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
                    .err = if (value == .err) value.err.code else null,
                    .origin = if (value == .err) value.err.origin else null,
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
        c.gtk_adjustment_configure(w.hbar, v.scroll_x, 0, @max(v.contentWidth(), page_w), @floatFromInt(v.metrics.col_width), @max(page_w - 104, 104), page_w);
        c.gtk_adjustment_configure(w.vbar, v.scroll_y, 0, @max(v.contentHeight(), page_h), @floatFromInt(v.metrics.row_height), @max(page_h - 26, 26), page_h);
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
        c.gtk_widget_remove_css_class(w.name, "error");

        const at = self.address(sel.active);
        const cell = self.grid.read(at) catch t.Cell{};
        _ = self.scratch.reset(.retain_capacity);
        const arena = self.scratch.allocator();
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
        const text = displayText(&buf, self.valueOf(at, cell), cell.format);
        const spoken = std.fmt.allocPrintSentinel(arena, "{s}, {s}{s}{s}", .{
            vp.cellLabel(&name, sel.active),
            if (text.len == 0) "blank" else ed.prefix(text, 200),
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

        var buf: [320]u8 = undefined;
        const notice = std.fmt.bufPrintSentinel(&buf, "{s}", .{self.notice.buf[0..self.notice.len]}, 0) catch "";
        c.gtk_label_set_text(@ptrCast(w.notice), notice.ptr);
        c.gtk_widget_set_tooltip_text(w.notice, if (notice.len == 0) null else notice.ptr);
        if (self.notice.bad and notice.len > 0) c.gtk_widget_add_css_class(w.notice, "bad") else c.gtk_widget_remove_css_class(w.notice, "bad");

        // Totals appear once there is something to total: more than one cell, with a number among them.
        const several = totals.cells > 1;
        const numeric = several and !totals.unread and totals.numbers > 0;
        var digits: [display_max]u8 = undefined;
        if (numeric) {
            setStat(w.sum, "Sum", grouped(&digits, totals.sum()));
            setStat(w.average, "Average", grouped(&digits, totals.average().?));
            setStat(w.count, "Count", grouped(&digits, @floatFromInt(totals.numbers)));
        }
        c.gtk_widget_set_visible(w.sum, @intFromBool(numeric));
        c.gtk_widget_set_visible(w.average, @intFromBool(numeric));
        c.gtk_widget_set_visible(w.count, @intFromBool(numeric));
        c.gtk_widget_set_tooltip_text(w.count, "How many of the selected cells hold a number");
        if (several) setStat(w.size, "Cells", grouped(&digits, @floatFromInt(totals.cells)));
        c.gtk_widget_set_visible(w.size, @intFromBool(several));
        c.gtk_widget_set_tooltip_text(w.size, if (totals.unread) "Sum, Average and Count are shown for selections of up to 100,000 cells." else null);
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
        c.gtk_button_set_label(@ptrCast(w.theme), if (dark) "Light" else "Dark");
        c.gtk_widget_queue_draw(w.area);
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
        _ = self.scratch.reset(.retain_capacity);
        const arena = self.scratch.allocator();
        const cell = self.grid.read(at) catch |err| return self.declineEdit(from_bar, err);
        const offered: []const u8 = if (entry == .replace) "" else ed.sourceText(arena, cell) catch |err| return self.declineEdit(from_bar, err);
        if (!fitsField(offered)) return self.declineEdit(from_bar, error.TooLongToEdit);
        const text = arena.dupeSentinel(u8, offered, 0) catch |err| return self.declineEdit(from_bar, err);
        self.edit_offered.clearRetainingCapacity();
        self.edit_offered.appendSlice(self.gpa, offered) catch |err| return self.declineEdit(from_bar, err);
        self.edit_has_offer = entry == .in_place;
        self.editor.beginAs(at, entry) catch return;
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
        c.gtk_widget_set_visible(w.cell_text, 0);
        _ = c.gtk_widget_grab_focus(w.area);
        self.touch(self.status);
        self.touch(self.selected);
    }

    fn cancelEdit(self: *GridView) void {
        if (self.editor.editing == null) return;
        self.editor.cancel();
        self.closeEditor();
    }

    /// Enter without moving: true when no edit is left open. A refused commit
    /// keeps the edit and its text.
    pub fn commitEdit(self: *GridView) bool {
        if (self.editor.editing == null) return true;
        const at = self.editor.editing.?;
        const range = t.Range.init(at.sheet, at.cell, at.cell);
        const offered: ?[]const u8 = if (self.edit_has_offer) self.edit_offered.items else null;
        const done = self.editor.commit(self.doc(), self.editorText(), offered, range, range) catch |err| {
            self.refuse("Edit", err);
            return false;
        };
        self.grow(at.cell);
        if (done.kept) |kept| self.say(false, "{s}", .{kept.message()}) else self.quiet();
        self.closeEditor();
        if (done.changed) {
            self.staleCut();
            self.touch(self.document);
        }
        return true;
    }

    fn grow(self: *GridView, at: t.CellCoord) void {
        self.extent.row = @max(self.extent.row, at.row);
        self.extent.col = @max(self.extent.col, at.col);
    }

    // Whole-step changes

    /// Submits one undo step and selects `after`. False when it was refused.
    fn apply(self: *GridView, action: []const u8, changes: []const t.EditDelta.Change, after: vp.Selection) bool {
        const before = self.viewport.selection.range(self.viewport.sheet);
        if (changes.len > 0) {
            self.doc().submit(.{
                .changes = changes,
                .selection_before = before,
                .selection_after = after.range(self.viewport.sheet),
            }) catch |err| {
                self.refuse(action, err);
                return false;
            };
            for (changes) |change| {
                if (!ed.cellEql(change.after, .{})) self.grow(change.address.cell);
            }
            self.staleCut();
            self.touch(self.document);
        }
        self.viewport.select(after);
        self.touch(self.selected);
        return true;
    }

    /// The selection as a range, or null with a notice when it is too large to act on.
    fn actionRange(self: *GridView, action: []const u8) ?t.Range {
        const range = self.viewport.selection.range(self.viewport.sheet);
        if (range.count() > bulk_cells) {
            self.refuse(action, error.TooLarge);
            return null;
        }
        return range;
    }

    /// Delete: empties the selected cells and keeps their formats.
    pub fn clearContents(self: *GridView) void {
        const range = self.actionRange("Delete") orelse return;
        _ = self.scratch.reset(.retain_capacity);
        const arena = self.scratch.allocator();
        var changes: std.ArrayList(t.EditDelta.Change) = .empty;
        var cells = Cells.over(range);
        while (cells.next()) |at| {
            const before = self.grid.read(self.address(at)) catch continue;
            if (before.content == .literal and before.content.literal == .blank) continue;
            changes.append(arena, .{ .address = self.address(at), .before = before, .after = .{ .format = before.format } }) catch return self.refuse("Delete", error.OutOfMemory);
        }
        if (self.apply("Delete", changes.items, self.viewport.selection)) self.quiet();
    }

    const StyleFlag = enum { bold, italic, underline };

    fn setStyle(self: *GridView, flag: StyleFlag, on: bool) void {
        const range = self.actionRange("Format") orelse return;
        _ = self.scratch.reset(.retain_capacity);
        const arena = self.scratch.allocator();
        var changes: std.ArrayList(t.EditDelta.Change) = .empty;
        var cells = Cells.over(range);
        while (cells.next()) |at| {
            const before = self.grid.read(self.address(at)) catch continue;
            var after = before;
            switch (flag) {
                .bold => after.format.style.bold = on,
                .italic => after.format.style.italic = on,
                .underline => after.format.style.underline = on,
            }
            if (ed.cellEql(before, after)) continue;
            changes.append(arena, .{ .address = self.address(at), .before = before, .after = after }) catch return self.refuse("Format", error.OutOfMemory);
        }
        if (self.apply("Format", changes.items, self.viewport.selection)) self.quiet();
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
        const range = self.actionRange("Format") orelse return;
        _ = self.scratch.reset(.retain_capacity);
        const arena = self.scratch.allocator();
        var changes: std.ArrayList(t.EditDelta.Change) = .empty;
        var cells = Cells.over(range);
        while (cells.next()) |at| {
            const before = self.grid.read(self.address(at)) catch continue;
            if (before.format.number == number) continue;
            var after = before;
            after.format.number = number;
            after.format.decimals = null;
            changes.append(arena, .{ .address = self.address(at), .before = before, .after = after }) catch return self.refuse("Format", error.OutOfMemory);
        }
        if (self.apply("Format", changes.items, self.viewport.selection)) self.quiet();
        self.touch(self.selected);
    }

    fn stepHistory(self: *GridView, forward: bool) void {
        if (!self.commitEdit()) return;
        const action: []const u8 = if (forward) "Redo" else "Undo";
        const delta = (if (forward) self.doc().redo() else self.doc().undo()) catch |err| return self.refuse(action, err);
        const step = delta orelse return self.say(false, "Nothing to {s}.", .{if (forward) "redo" else "undo"});
        const range = if (forward) step.selection_after else step.selection_before;
        self.viewport.select(.span(range.first, range.last));
        self.viewport.ensureVisible(range.first);
        self.staleCut();
        self.quiet();
        self.touch(self.document);
        self.touch(self.selected);
        self.touch(self.layout);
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
                const value = self.valueOf(at, cell);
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
        self.quiet();
        self.touch(self.layout);
    }

    /// Pastes this view's own copy at the selection: contents, formulas and
    /// formats, or values alone. A cut moves the cells in the same undo step.
    pub fn pasteOwn(self: *GridView, values_only: bool) !void {
        const clip = if (self.clip) |*held| held else return error.NothingCopied;
        _ = self.scratch.reset(.retain_capacity);
        const arena = self.scratch.allocator();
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
                if (!ed.cellEql(try self.grid.read(self.address(at)), expected)) {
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

        var changes: std.ArrayList(t.EditDelta.Change) = .empty;
        var walker: ClipWalker = .{ .offsets = clip.offsets, .cols = cols };
        var r: u64 = 0;
        while (r < out_rows) : (r += 1) {
            var col: u64 = 0;
            while (col < out_cols) : (col += 1) {
                const entry = walker.find(r % rows, col % cols);
                const at = self.address(.{ .row = @intCast(target.first.row + r), .col = @intCast(target.first.col + col) });
                const before = try self.grid.read(at);
                var cell: t.Cell = if (entry) |i| clip.cells[i] else .{};
                if (values_only) {
                    cell = .{ .content = .{ .literal = if (entry) |i| clip.values[i] else .blank }, .format = before.format };
                } else if (cell.content == .formula) {
                    const d_row = @as(i64, at.cell.row) - @as(i64, @intCast(clip.range.first.row + r % rows));
                    const d_col = @as(i64, at.cell.col) - @as(i64, @intCast(clip.range.first.col + col % cols));
                    cell.content = .{ .formula = try ed.shiftFormula(arena, cell.content.formula, d_row, d_col) };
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
            if (at.row >= dest.first.row and at.row <= dest.last.row and at.col >= dest.first.col and at.col <= dest.last.col) continue;
            const before = try self.grid.read(self.address(at));
            if (!ed.cellEql(before, .{})) try changes.append(arena, .{ .address = self.address(at), .before = before, .after = .{} });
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

    /// Pastes text from elsewhere with its top-left cell at `target`. Every
    /// field is a literal: nothing from outside becomes a formula.
    pub fn pasteForeign(self: *GridView, text: []const u8, target: t.Range) !void {
        _ = self.scratch.reset(.retain_capacity);
        const arena = self.scratch.allocator();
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

    fn fill(self: *GridView, source: t.Range, target: t.Range) void {
        if (target.count() == source.count()) return;
        if (target.count() > bulk_cells) return self.refuse("Fill", error.TooLarge);
        _ = self.scratch.reset(.retain_capacity);
        const arena = self.scratch.allocator();
        const rows: i64 = source.last.row - source.first.row + 1;
        const cols: i64 = source.last.col - source.first.col + 1;
        var changes: std.ArrayList(t.EditDelta.Change) = .empty;
        var cells = Cells.over(target);
        while (cells.next()) |at| {
            if (at.row >= source.first.row and at.row <= source.last.row and at.col >= source.first.col and at.col <= source.last.col) continue;
            const from: t.CellCoord = .{
                .row = @intCast(source.first.row + @mod(@as(i64, at.row) - source.first.row, rows)),
                .col = @intCast(source.first.col + @mod(@as(i64, at.col) - source.first.col, cols)),
            };
            // The source cell is read into the arena first: a later read may move the grid's own copy.
            var cell = dupeCell(arena, self.grid.read(self.address(from)) catch continue) catch return self.refuse("Fill", error.OutOfMemory);
            if (cell.content == .formula) {
                cell.content = .{ .formula = ed.shiftFormula(arena, cell.content.formula, @as(i64, at.row) - from.row, @as(i64, at.col) - from.col) catch return self.refuse("Fill", error.OutOfMemory) };
            }
            const before = self.grid.read(self.address(at)) catch continue;
            if (ed.cellEql(before, cell)) continue;
            changes.append(arena, .{ .address = self.address(at), .before = before, .after = cell }) catch return self.refuse("Fill", error.OutOfMemory);
        }
        var after: vp.Selection = .span(target.first, target.last);
        after.active = self.viewport.selection.active;
        if (self.apply("Fill", changes.items, after)) self.quiet();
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
                v.advance(.right);
                self.moved();
            },
            c.GDK_KEY_ISO_Left_Tab => {
                v.advance(.left);
                self.moved();
            },
            c.GDK_KEY_Return, c.GDK_KEY_KP_Enter => {
                v.advance(if (shift) .up else .down);
                self.moved();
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
        } else v.advance(direction);
        self.moved();
        return 1;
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
        self.quiet();
        self.moved();
        _ = c.gtk_widget_grab_focus(w.area);
    }

    fn onNameChanged(_: ?*c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return;
        if (!self.syncing) c.gtk_widget_remove_css_class(w.name, "error");
    }

    fn onFormulaFocus(_: ?*c.GtkEventController, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        if (self.editor.editing == null) self.beginEdit(.in_place, true);
    }

    fn onFormulaChanged(editable: ?*c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return;
        if (self.syncing or self.editor.editing == null) return;
        self.syncing = true;
        defer self.syncing = false;
        c.gtk_editable_set_text(@ptrCast(w.cell_text), c.gtk_editable_get_text(editable));
        c.gtk_widget_queue_allocate(w.overlay);
    }

    fn onCellTextChanged(editable: ?*c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self: *GridView = @ptrCast(@alignCast(data));
        const w = self.widgets orelse return;
        if (self.syncing or self.editor.editing == null) return;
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
        for (self.frame.cells) |shown| {
            if (shown.at.row != at.row or shown.at.col != at.col) continue;
            const code = shown.err orelse return 0;
            var buf: [320]u8 = undefined;
            var name: [vp.max_cell_label]u8 = undefined;
            const text = if (shown.origin) |origin|
                std.fmt.bufPrintSentinel(&buf, "{s}  {s}\nIt starts in cell {s}.", .{ code.label(), code.explanation(), vp.cellLabel(&name, origin.cell) }, 0) catch return 0
            else
                std.fmt.bufPrintSentinel(&buf, "{s}  {s}", .{ code.label(), code.explanation() }, 0) catch return 0;
            c.gtk_tooltip_set_text(tooltip, text.ptr);
            const rect = v.cellRect(at);
            const tip: c.GdkRectangle = .{ .x = @intFromFloat(rect.x), .y = @intFromFloat(rect.y), .width = @intFromFloat(rect.w), .height = @intFromFloat(rect.h) };
            c.gtk_tooltip_set_tip_area(tooltip, &tip);
            return 1;
        }
        return 0;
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
            .col_resize => |col| self.fitColumn(col),
            .row_resize => |row| {
                self.viewport.resizeRow(self.gpa, row, @floatFromInt(self.viewport.metrics.row_height)) catch {};
                self.touch(self.layout);
            },
            else => {},
        }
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
        self.viewport.resizeCol(self.gpa, col, size) catch {};
        self.touch(self.layout);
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
        const target = v.hit(x, y);
        // A click on another cell finishes the edit first. A refused edit stays open.
        if (self.editor.editing != null) {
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
        self.quiet();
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
        const scrolls = self.drag == .cells or self.drag == .rows or self.drag == .columns or self.drag == .fill;
        if (outside and scrolls) self.startTick() else self.stopTick();
    }

    fn dragTo(self: *GridView, x: f64, y: f64) void {
        const v = &self.viewport;
        switch (self.drag) {
            .none => return,
            .cells, .rows, .columns => v.extendTo(v.nearestCell(x, y)),
            .resize_col => |from| v.resizeCol(self.gpa, from.col, from.size + (x - self.drag_start_x)) catch {},
            .resize_row => |from| v.resizeRow(self.gpa, from.row, from.size + (y - self.drag_start_y)) catch {},
            .fill => |source| {
                self.fill_to = fillTarget(source, v.nearestCell(x, y));
                v.ensureVisible(v.nearestCell(x, y));
            },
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
