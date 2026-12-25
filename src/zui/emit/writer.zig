//! Owns paired output positions so only copied source bytes receive exact mappings.
const std = @import("std");
const src = @import("../source.zig");
const map = @import("../map.zig");
const plan = @import("../plan.zig");

pub const Output = struct { zig: []const u8, map: []const u8 };
pub const Pass = enum { declarations, mount };
pub const Body = *const fn (*Writer, Pass, plan.Body, []const u8, []const u8) src.Error!void;
pub const Writer = struct {
    source: *src.Source,
    code: std.ArrayList(u8) = .empty,
    mappings: std.ArrayList(u8) = .empty,
    pos: src.Position = .{},
    /// Generated type of zui_locals. Block emitters restore the enclosing
    /// frame after walking a row or snippet body in either pass.
    locals: ?[]const u8 = null,

    pub fn init(s: *src.Source) src.Error!Writer {
        var w: Writer = .{ .source = s };
        try w.mappings.print(s.arena, map.header ++ "\n{s}\n", .{s.path});
        return w;
    }

    pub fn print(w: *Writer, comptime fmt: []const u8, args: anytype) src.Error!void {
        const len = w.code.items.len;
        try w.code.print(w.source.arena, fmt, args);
        w.pos.advance(w.code.items[len..]);
    }

    pub fn write(w: *Writer, bytes: []const u8) src.Error!void {
        try w.code.appendSlice(w.source.arena, bytes);
        w.pos.advance(bytes);
    }

    pub fn mark(w: *Writer, first: src.Position, offset: usize, mode: map.Mode) src.Error!void {
        if (!first.before(w.pos)) return;
        const range: map.Range = .{ .first = first, .limit = w.pos, .origin = w.source.position(offset), .mode = mode };
        try w.mappings.print(w.source.arena, "{f}\n", .{range});
    }

    pub fn copy(w: *Writer, span: src.Span) src.Error!void {
        const first = w.pos;
        try w.write(span.text(w.source));
        try w.mark(first, span.start, .exact);
    }

    pub fn unsupported(w: *Writer, site: plan.Site, feature: []const u8) src.Error {
        return w.source.unsupported(site.span.start, feature);
    }
};
