//! Specialized to predicates which read only their own row.
const std = @import("std");
const d = @import("domain");
const view = @import("view");
const plain = @import("plain");
const inc = @import("incremental.zig");
const State = packed struct(u8) { fields: u6 = 0, value: bool = false, queued: bool = false };

fn bit(field: d.Field) u6 {
    return @as(u6, 1) << @intCast(@backingInt(field));
}

pub const Compact = struct {
    a: std.mem.Allocator,
    rows: []d.Task,
    copied: bool,
    state: []State,
    queue: []u32,
    blocks: []inc.Block,
    dirty: []usize,
    len: usize = 0,
    active: ?usize = null,
    total: usize = 0,

    pub fn init(self: *Compact, a: std.mem.Allocator, rows: []d.Task, copied: bool) !void {
        const state = try a.alloc(State, rows.len);
        errdefer a.free(state);
        const queue = try a.alloc(u32, rows.len);
        errdefer a.free(queue);
        const blocks = try a.alloc(inc.Block, (rows.len + 255) / 256);
        errdefer a.free(blocks);
        @memset(blocks, .{});
        const dirty = try a.alloc(usize, blocks.len);
        self.* = .{ .a = a, .rows = rows, .copied = copied, .state = state, .queue = queue, .blocks = blocks, .dirty = dirty };
        @memset(state, .{});
        for (state, 0..) |*s, i| {
            self.eval(i);
            self.blocks[i / 256].count += @intFromBool(s.value);
            self.total += @intFromBool(s.value);
        }
        for (blocks) |*b| b.next = b.count;
    }

    pub fn deinit(self: *Compact) void {
        self.a.free(self.state);
        self.a.free(self.queue);
        self.a.free(self.blocks);
        self.a.free(self.dirty);
    }

    fn read(ptr: *anyopaque, key: d.Key) void {
        const self: *Compact = @ptrCast(@alignCast(ptr));
        const i = self.active orelse return;
        if (i != key.slot) @panic("predicate crossed row boundary");
        self.state[i].fields |= bit(key.field);
    }

    fn change(ptr: *anyopaque, key: d.Key) void {
        const self: *Compact = @ptrCast(@alignCast(ptr));
        const s = &self.state[key.slot];
        if (s.queued or (s.fields & bit(key.field)) == 0) return;
        self.queue[self.len] = @intCast(key.slot);
        self.len += 1;
        s.queued = true;
    }

    pub fn context(self: *Compact) d.Context {
        return .{ .rows = self.rows, .allocator = self.a, .observer = .{ .user = self, .onRead = read, .onChange = change } };
    }

    fn eval(self: *Compact, i: usize) void {
        self.state[i] = .{};
        self.active = i;
        defer self.active = null;
        var ctx = self.context();
        self.state[i].value = if (self.copied) view.copied(&ctx, self.rows, i) else view.direct(&ctx, self.rows, i);
    }

    pub fn flush(self: *Compact) !inc.Work {
        var len: usize = 0;
        for (self.queue[0..self.len]) |i| {
            const old = self.state[i].value;
            self.eval(i);
            if (old == self.state[i].value) continue;
            const b = &self.blocks[i / 256];
            if (!b.queued) {
                b.queued = true;
                self.dirty[len] = i / 256;
                len += 1;
            }
            b.next = b.next - @as(usize, @intFromBool(old)) + @as(usize, @intFromBool(!old));
        }
        var next = self.total;
        for (self.dirty[0..len]) |i| {
            const b = &self.blocks[i];
            next = next - b.count + b.next;
            b.count = b.next;
            b.queued = false;
        }
        const work = inc.Work{ .rows = self.len, .blocks = len, .published = @intFromBool(next != self.total) };
        self.len = 0;
        self.total = next;
        return work;
    }
    pub fn check(self: *Compact) !void {
        var expected: usize = 0;
        for (self.rows, 0..) |_, i| expected += @intFromBool(plain.direct(self.rows, i));
        if (self.total != expected) return error.WrongCount;
    }
};
test "compact subscriptions match both batch and branch semantics" {
    for ([_]bool{ false, true }) |copied| {
        var rows: [513]d.Task = @splat(.{});
        var sheet: Compact = undefined;
        try sheet.init(std.testing.allocator, &rows, copied);
        defer sheet.deinit();
        try inc.batchCheck(&sheet);
        try inc.branchCheck(&sheet);
    }
}
