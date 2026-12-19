//! One text node per live (row key, binding) pair. The host owns its text.
//! Prepare allocates, commit cannot fail. A caret is local to the node.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Widget = struct {
    serial: u64,
    text: []u8,
    caret: usize = 0,

    pub fn discard(w: *Widget, a: Allocator) void {
        a.free(w.text);
        a.destroy(w);
    }
};

pub const Delta = union(enum) {
    keep,
    mount: *Widget,
    replace: []u8,
    unmount,

    pub fn prepare(a: Allocator, current: ?*Widget, label: ?[]const u8) !Delta {
        const text = label orelse return if (current == null) .keep else .unmount;
        if (current) |w| {
            if (std.mem.eql(u8, w.text, text)) return .keep;
            return .{ .replace = try a.dupe(u8, text) };
        }
        const w = try a.create(Widget);
        errdefer a.destroy(w);
        w.* = .{ .serial = 0, .text = try a.dupe(u8, text) };
        return .{ .mount = w };
    }

    pub fn cancel(delta: Delta, a: Allocator) void {
        switch (delta) {
            .keep, .unmount => {},
            .mount => |w| w.discard(a),
            .replace => |text| a.free(text),
        }
    }

    pub fn commit(delta: Delta, a: Allocator, slot: *?*Widget, serial: *u64) void {
        switch (delta) {
            .keep => {},
            .unmount => {
                slot.*.?.discard(a);
                slot.* = null;
            },
            .mount => |w| {
                serial.* += 1;
                w.serial = serial.*;
                slot.* = w;
            },
            .replace => |text| {
                const w = slot.*.?;
                a.free(w.text);
                w.text = text;
                w.caret = @min(w.caret, text.len);
            },
        }
    }
};
