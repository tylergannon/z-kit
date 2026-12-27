const batch = @import("batch.zig");

pub const Kind = batch.InputKind;
pub const KeyEvent = struct {
    key: batch.Key,
    /// What a `character` key writes: `f` with Ctrl held, `F` with Shift.
    character: u21 = 0,
    modifiers: batch.Modifiers = .{},
};
/// What the user picked. The element says which: `select` and `split` give a
/// number, a `number` field an amount, a list item whether it is now chosen.
pub const Change = union(enum) { index: u32, amount: f64, selected: bool };
/// Text let go over an element. Anything can be dragged in, from other programs
/// too, so it is no more to be trusted than what is typed.
pub const Drop = struct { payload: []const u8 };
pub const Data = union(Kind) {
    click,
    edit: []const u8,
    toggle: bool,
    keydown: KeyEvent,
    focus,
    blur,
    change: Change,
    activate,
    reject,
    pointerenter,
    pointerleave,
    drop: Drop,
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
