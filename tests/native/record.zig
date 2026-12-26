const std = @import("std");
const sdk = @import("z_kit").native.sdk;

pub const Record = struct {
    trace: std.Io.Writer.Allocating,
    calls: usize = 0,
    applied: usize = 0,
    reject_after: ?usize = null,

    pub fn init(allocator: std.mem.Allocator) Record {
        return .{ .trace = .init(allocator) };
    }

    pub fn deinit(self: *Record) void {
        self.trace.deinit();
    }

    pub fn consumer(self: *Record) sdk.Consumer {
        return .{ .context = self, .apply = apply };
    }

    fn apply(context: ?*anyopaque, version: u32, ops: [*]const sdk.Op, count: usize) callconv(.c) c_int {
        if (version != sdk.version) return 1;
        const self: *Record = @ptrCast(@alignCast(context.?));
        self.calls += 1;
        self.trace.writer.writeAll("commit\n") catch return 1;
        for (ops[0..count], 0..) |op, i| {
            if (self.reject_after == i) return 1;
            write(&self.trace.writer, op) catch return 1;
            self.applied += 1;
        }
        return 0;
    }

    pub fn write(out: *std.Io.Writer, op: sdk.Op) !void {
        var reference: [32]u8 = undefined;
        const target = if (op.target.generation == 1)
            try std.fmt.bufPrint(&reference, "{d}", .{op.target.slot})
        else
            try std.fmt.bufPrint(&reference, "{d}:{d}", .{ op.target.slot, op.target.generation });
        try out.print("{s} {s}", .{ @tagName(op.code), target });
        switch (op.code) {
            .create => {
                const kind: sdk.Widget = @fromBackingInt(op.detail);
                try out.print(" {s}", .{@tagName(kind)});
                if (kind == .text) try out.print(" \"{s}\"", .{op.payload()});
            },
            .place => {
                try out.print(" in {d} after ", .{op.parent.slot});
                if (op.after.generation == 0) try out.writeAll("-") else try out.print("{d}", .{op.after.slot});
            },
            .text => try out.print(" \"{s}\"", .{op.payload()}),
            .attr => {
                const key: sdk.Attribute = @fromBackingInt(op.detail);
                try out.print(" {s}", .{@tagName(key)});
                if (op.present == 0) {
                    try out.writeAll(" unset");
                } else if (op.bytes != null) {
                    try out.print(" \"{s}\"", .{op.payload()});
                } else switch (key) {
                    .amount, .min, .max, .step, .fraction => try out.print(" {d}", .{op.real}),
                    else => try out.print(" {d}", .{op.value}),
                }
            },
            .perform => try out.print(" {s}", .{@tagName(@as(sdk.Command, @fromBackingInt(op.detail)))}),
            .listen => try out.print(" {s} {d}", .{ @tagName(@as(sdk.InputKind, @fromBackingInt(op.detail))), op.value }),
            .attachment => try out.print(" {d}", .{op.attachment}),
            .mount, .remove, .destroy => {},
        }
        try out.writeByte('\n');
    }
};
