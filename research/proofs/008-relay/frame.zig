//! Value contract shared by renderers. All text points to static program data.
const std = @import("std");
pub const capacity = 8;
pub const cursor_cell = capacity * 2;
pub const pin_cell = cursor_cell + 1;
pub const cells = pin_cell + 1;

pub const Row = struct {
    ticket: u32 = 0,
    done: bool = false,
    points: []const u8 = "0",

    pub fn name(self: Row) []const u8 {
        const names = [_][]const u8{
            "Map the user flow",        "Sketch the dashboard", "Choose a typeface", "Build the first prototype",
            "Test keyboard navigation", "Check contrast",       "Review motion",     "Share a preview",
            "Write release notes",      "Triage feedback",      "Tune scrolling",    "Ship the update",
        };
        return names[(self.ticket - 1) % names.len];
    }
};

pub const Order = struct {
    len: usize,
    tickets: [capacity]u32 = @splat(0),
};

// Absent entries mean "keep the current value". A move can replace order
// without publishing a single text cell. Diagnostics accompany every batch.
pub const Batch = struct {
    number: usize,
    order: ?Order = null,
    pos: ?usize = null,
    pin_ticket: ?u32 = null,
    pin_visible: ?bool = null,
    text: [cells]?[]const u8 = @splat(null),
    held: ?u32,
    message: []const u8,
    evaluated: u32 = 0,
    attached: usize,
    pin_reads: usize = 0,
};

pub const Frame = struct {
    number: usize = 0,
    rows: [capacity]Row = @splat(.{}),
    len: usize = 0,
    pos: usize = 0,
    pin_ticket: u32 = 0,
    pin_visible: bool = false,
    pin_label: []const u8 = "hidden",
    cursor_label: []const u8 = "missing",
    held: ?u32 = null,
    message: []const u8 = "",
    evaluated: u32 = 0,
    patched: u32 = 0,
    attached: usize = 0,
    pin_reads: usize = 0,

    pub fn apply(self: *Frame, batch: Batch) !void {
        if (batch.number != self.number + 1) return error.OutOfSequence;
        if (batch.order) |order| {
            self.len = order.len;
            // Text belongs to a position. A changed occupant with equal
            // values needs only a new ticket, never a text swap.
            for (self.rows[0..order.len], 0..) |*row, i| row.ticket = order.tickets[i];
            for (self.rows[order.len..]) |*row| row.* = .{};
        }
        if (batch.pos) |pos| self.pos = pos;
        if (batch.pin_ticket) |ticket| self.pin_ticket = ticket;
        if (batch.pin_visible) |visible| self.pin_visible = visible;
        if (!self.pin_visible) self.pin_label = "hidden";
        self.patched = 0;
        for (batch.text, 0..) |patch, i| {
            const text = patch orelse continue;
            self.patched |= @as(u32, 1) << @intCast(i);
            if (i == cursor_cell) {
                self.cursor_label = text;
            } else if (i == pin_cell) {
                self.pin_label = text;
            } else if (i / 2 < self.len) {
                const row = &self.rows[i / 2];
                if (i % 2 == 0) row.done = std.mem.eql(u8, text, "1") else row.points = text;
            }
        }
        self.number = batch.number;
        self.message = batch.message;
        self.held = batch.held;
        self.attached = batch.attached;
        self.evaluated = batch.evaluated;
        self.pin_reads = batch.pin_reads;
    }

    pub fn cursor(self: *const Frame) ?Row {
        return if (self.pos < self.len) self.rows[self.pos] else null;
    }

    pub fn pin(self: *const Frame) ?Row {
        for (self.rows[0..self.len]) |row| if (row.ticket == self.pin_ticket) return row;
        return null;
    }

    pub fn evaluatedCell(self: *const Frame, index: usize) bool {
        return (self.evaluated & (@as(u32, 1) << @intCast(index))) != 0;
    }

    // Machine-readable second renderer. No model or controller import.
    pub fn record(self: *const Frame, io: std.Io) !void {
        var buffer: [1024]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        try writer.print("{d} {d} {d}", .{ self.pos, self.pin_ticket, @intFromBool(self.pin_visible) });
        for (self.rows[0..self.len]) |row| {
            try writer.print(" {d}:{d}:{s}", .{ row.ticket, @intFromBool(row.done), row.points });
        }
        try writer.print(" | {s} {s}\n", .{ self.cursor_label, self.pin_label });
        try std.Io.File.stdout().writeStreamingAll(io, writer.buffered());
    }
};
