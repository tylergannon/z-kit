const std = @import("std");
const h = @import("store");
const api = @import("abi.zig");

pub const Store = h.Store(struct { left: u16, right: u16 }, u16);

pub const Engine = struct {
    store: Store = undefined,
    generation: u32 = 0,
    guest: *const api.Guest = undefined,
    cell: ?*h.Cell = null,

    pub fn init(self: *Engine, a: std.mem.Allocator) void {
        self.* = .{};
        self.store.init(a, .{ .left = 4, .right = 9 });
    }

    pub fn deinit(self: *Engine) void {
        if (self.cell) |cell| self.store.unmount(cell);
        std.debug.assert(self.store.core.living == 0 and self.store.core.first == null);
        for (self.store.root_heads) |head| std.debug.assert(head.first == null);
        self.store.deinit();
    }

    fn slot(ctx: *anyopaque, id: u32) h.Handle(u16) {
        const s: *Store = @ptrCast(@alignCast(ctx));
        return switch (id) {
            api.left => s.field("left"),
            api.right => s.field("right"),
            else => @panic("invalid scalar ID"),
        };
    }

    fn read(ctx: *anyopaque, id: u32) callconv(.c) u16 {
        return slot(ctx, id).get();
    }

    fn write(ctx: *anyopaque, id: u32, value: u16) callconv(.c) void {
        slot(ctx, id).set(value);
    }

    fn host(self: *Engine) api.Host {
        return .{ .ctx = &self.store, .read = &read, .write = &write };
    }

    // Q016 tracks get() inside this call, including reads from a loaded guest.
    fn run(ctx: *anyopaque, generation: u32) u16 {
        const self: *Engine = @ptrCast(@alignCast(ctx));
        if (generation != self.generation) @panic("retired reader ran");
        return self.guest.compute(&self.host());
    }

    // GTK calls only between events. A mount queues a cell without running it.
    pub fn install(self: *Engine, guest: *const api.Guest) !void {
        if (guest.abi != api.version) return error.WrongAbi;
        if (self.store.core.active != null) return error.Busy;
        const next = try std.math.add(u32, self.generation, 1);
        const fresh = try self.store.core.mount(&run, self, next);
        if (self.cell) |old| self.store.unmount(old);
        self.generation = next;
        self.cell = fresh;
        self.guest = guest;
    }

    pub fn deliver(self: *Engine, ticket: u32) bool {
        if (self.cell == null or ticket != self.generation) return false;
        self.guest.press(&self.host());
        return true;
    }

    pub fn flush(self: *Engine) !u16 {
        try self.store.flush();
        std.debug.assert(self.store.core.living == 1 and self.store.core.first == null);
        return self.cell.?.value.?;
    }
};

test "replacement cancels pending work, wrong ABI leaves it live, old tickets stay retired" {
    const fake = struct {
        fn press(host: *const api.Host) callconv(.c) void {
            host.write(host.ctx, api.left, host.read(host.ctx, api.left) + 1);
        }
        fn compute(host: *const api.Host) callconv(.c) u16 {
            return host.read(host.ctx, api.left);
        }
    };
    const counts = api.Counts{};
    const good = api.Guest{ .press = &fake.press, .compute = &fake.compute, .counts = &counts };
    var bad = good;
    bad.abi += 1;
    var engine: Engine = undefined;
    engine.init(std.testing.allocator);
    defer engine.deinit();
    try engine.install(&good);
    try std.testing.expectEqual(4, try engine.flush());
    const left = engine.store.field("left");
    for (0..1024) |i| {
        const ticket = engine.generation;
        try std.testing.expect(engine.deliver(ticket));
        try std.testing.expect(engine.cell.?.queued);
        try std.testing.expectError(error.WrongAbi, engine.install(&bad));
        try std.testing.expect(engine.cell.?.queued and ticket == engine.generation);
        try engine.install(&good);
        try std.testing.expect(!engine.deliver(ticket));
        try std.testing.expect(!engine.deliver(1));
        try std.testing.expectEqual(@as(u16, @intCast(i + 5)), try engine.flush());
        try std.testing.expectEqual(left.get(), engine.cell.?.value.?);
        try std.testing.expectEqual(i + 2, engine.store.core.ran);
        try std.testing.expectEqual(i + 1, engine.store.core.stats.edges);
    }
}
