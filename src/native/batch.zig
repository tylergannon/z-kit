const std = @import("std");

pub const version: u32 = 1;
pub const Ref = extern struct {
    slot: u32 = 0,
    generation: u32 = 0,

    pub fn eql(a: Ref, b: Ref) bool {
        return a.slot == b.slot and a.generation == b.generation;
    }
};
pub const Code = enum(u32) { create = 1, place, mount, text, value, disabled, checked, remove, destroy, attachment };
pub const Widget = enum(u32) { column = 1, row, button, field, checkbox, scroll, heading, label };
pub const InputKind = enum(u32) { click = 1, edit, toggle, keydown, focus, blur };
pub const Key = enum(u32) {
    none = 0,
    enter,
    escape,
    tab,
    backspace,
    up,
    down,
    left,
    right,
    other,
};
pub const Modifiers = packed struct(u32) {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    super: bool = false,
    _pad: u28 = 0,

    pub const valid_mask: u32 = 0xF;

    pub fn toBits(self: Modifiers) u32 {
        return @bitCast(self);
    }

    pub fn fromBits(bits: u32) Modifiers {
        return @bitCast(bits & valid_mask);
    }

    pub fn isEmpty(self: Modifiers) bool {
        return self.toBits() == 0;
    }
};
pub const InputSource = enum(u32) { test_input = 0, native = 1 };

pub const Op = extern struct {
    code: Code,
    detail: u32 = 0,
    target: Ref,
    parent: Ref = .{},
    after: Ref = .{},
    attachment: u64 = 0,
    bytes: ?[*]const u8 = null,
    len: usize = 0,

    pub fn payload(self: Op) []const u8 {
        return if (self.bytes) |ptr| ptr[0..self.len] else "";
    }
};

pub const Input = extern struct {
    kind: u32,
    checked: u32 = 0,
    target: Ref,
    attachment: u64,
    bytes: ?[*]const u8 = null,
    len: usize = 0,
    key: u32 = 0,
    modifiers: u32 = 0,
    source: u32 = 0,

    pub fn payload(self: Input) []const u8 {
        return if (self.bytes) |ptr| ptr[0..self.len] else "";
    }
};

pub const Consumer = struct {
    context: ?*anyopaque,
    apply: *const fn (?*anyopaque, u32, [*]const Op, usize) callconv(.c) c_int,
};

pub const Batch = struct {
    arena: std.heap.ArenaAllocator,
    ops: std.ArrayList(Op) = .empty,

    pub fn init(allocator: std.mem.Allocator) Batch {
        return .{ .arena = .init(allocator) };
    }

    pub fn reset(self: *Batch) void {
        _ = self.arena.reset(.free_all);
        self.ops = .empty;
    }

    pub fn reserve(self: *Batch, count: usize) !void {
        try self.ops.ensureUnusedCapacity(self.arena.allocator(), count);
    }

    pub fn append(self: *Batch, op: Op) void {
        self.ops.appendAssumeCapacity(op);
    }

    pub fn copy(self: *Batch, bytes: []const u8) ![]const u8 {
        return self.arena.allocator().dupe(u8, bytes);
    }
};

comptime {
    const alignment = @max(@alignOf(u64), @alignOf(usize));
    std.debug.assert(version == 1);
    std.debug.assert(@sizeOf(Ref) == 8 and @alignOf(Ref) == 4);
    std.debug.assert(@offsetOf(Ref, "slot") == 0 and @offsetOf(Ref, "generation") == 4);
    std.debug.assert(@sizeOf(Op) == std.mem.alignForward(usize, 40 + 2 * @sizeOf(usize), alignment));
    std.debug.assert(@alignOf(Op) == alignment);
    for (.{ "code", "detail", "target", "parent", "after", "attachment", "bytes", "len" }, .{ 0, 4, 8, 16, 24, 32, 40, 40 + @sizeOf(usize) }) |field, offset|
        std.debug.assert(@offsetOf(Op, field) == offset);
    std.debug.assert(@sizeOf(Input) == std.mem.alignForward(usize, 24 + 2 * @sizeOf(usize) + 12, alignment));
    std.debug.assert(@alignOf(Input) == alignment);
    for (
        .{ "kind", "checked", "target", "attachment", "bytes", "len", "key", "modifiers", "source" },
        .{ 0, 4, 8, 16, 24, 24 + @sizeOf(usize), 24 + 2 * @sizeOf(usize), 24 + 2 * @sizeOf(usize) + 4, 24 + 2 * @sizeOf(usize) + 8 },
    ) |field, offset|
        std.debug.assert(@offsetOf(Input, field) == offset);
}
