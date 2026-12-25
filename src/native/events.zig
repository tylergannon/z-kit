const batch = @import("batch.zig");

pub const Kind = batch.InputKind;
pub const KeyEvent = struct {
    key: batch.Key,
    modifiers: batch.Modifiers = .{},
};
pub const Data = union(Kind) {
    click,
    edit: []const u8,
    toggle: bool,
    keydown: KeyEvent,
    focus,
    blur,
};

const std = @import("std");

pub const Queue = struct {
    items: std.ArrayList(batch.Input) = .empty,
    next: usize = 0,

    pub fn push(self: *Queue, allocator: std.mem.Allocator, input: batch.Input) !void {
        try self.items.ensureUnusedCapacity(allocator, 1);
        var owned = input;
        owned.bytes = if (input.len == 0) null else (try allocator.dupe(u8, input.payload())).ptr;
        self.items.appendAssumeCapacity(owned);
    }

    pub fn pop(self: *Queue) ?batch.Input {
        if (self.next == self.items.items.len) {
            self.items.clearRetainingCapacity();
            self.next = 0;
            return null;
        }
        const input = self.items.items[self.next];
        self.next += 1;
        return input;
    }

    pub fn release(allocator: std.mem.Allocator, input: batch.Input) void {
        if (input.len != 0) allocator.free(input.payload());
    }

    pub fn clear(self: *Queue, allocator: std.mem.Allocator) void {
        while (self.pop()) |input| release(allocator, input);
    }

    pub fn deinit(self: *Queue, allocator: std.mem.Allocator) void {
        self.clear(allocator);
        self.items.deinit(allocator);
    }
};
