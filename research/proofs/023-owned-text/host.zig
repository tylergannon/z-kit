//! The host owns task storage. No public command takes a raw task pointer.
//! Events are synchronous, with the host pinned until pending edits retire.
const std = @import("std");
const d = @import("domain");
const app = @import("app");
const Allocator = std.mem.Allocator;

pub const Command = union(enum) {
    edit: []const u8,
    reset,
    remember: []const u8,
    cycle: []const u8,
    swap: usize,
    copied: []const u8,
    replaceAll: []const u8,
    finishAll: []const u8,
};

pub const Pending = struct {
    owner: *Store,
    slot: usize,
    generation: u64,
    value: []const u8,
    allocator: Allocator,

    pub fn deinit(self: *Pending) void {
        self.allocator.free(self.value);
        self.* = undefined;
    }

    pub fn deliver(self: Pending, store: *Store) !void {
        if (self.owner != store or self.generation != store.generations[self.slot]) return error.Expired;
        try store.run(self.slot, .{ .edit = self.value });
    }
};

pub const Store = struct {
    allocator: Allocator,
    rows: []d.Task,
    generations: []u64,
    observer: ?d.Observer = null,
    busy: bool = false,

    pub fn init(a: Allocator, n: usize) !Store {
        const rows = try a.alloc(d.Task, n);
        errdefer a.free(rows);
        @memset(rows, .{});
        const generations = try a.alloc(u64, n);
        @memset(generations, 1);
        return .{ .allocator = a, .rows = rows, .generations = generations };
    }

    pub fn deinit(self: *Store) void {
        for (self.rows) |*row| row.deinit(self.allocator);
        self.allocator.free(self.rows);
        self.allocator.free(self.generations);
        self.* = undefined;
    }

    pub fn post(self: *Store, slot: usize, value: []const u8) !Pending {
        if (self.busy) return error.Busy;
        if (slot >= self.rows.len) return error.UnknownSlot;
        return .{
            .owner = self,
            .slot = slot,
            .generation = self.generations[slot],
            .value = try self.allocator.dupe(u8, value),
            .allocator = self.allocator,
        };
    }

    pub fn recycle(self: *Store, slot: usize, title: []const u8) !void {
        if (self.busy) return error.Busy;
        if (slot >= self.rows.len) return error.UnknownSlot;
        if (self.generations[slot] == std.math.maxInt(u64)) return error.Exhausted;
        const owned = try self.allocator.dupe(u8, title);
        self.generations[slot] += 1;
        self.rows[slot].deinit(self.allocator);
        self.rows[slot].title = owned;
    }

    pub fn relocate(self: *Store) !void {
        if (self.busy) return error.Busy;
        const moved = try self.allocator.dupe(d.Task, self.rows);
        self.allocator.free(self.rows);
        self.rows = moved;
    }

    fn context(self: *Store) d.Context {
        return .{ .rows = self.rows, .allocator = self.allocator, .observer = self.observer };
    }

    pub fn width(self: *Store, slot: usize, primary: bool) !usize {
        if (self.busy) return error.Busy;
        if (slot >= self.rows.len) return error.UnknownSlot;
        self.busy = true;
        defer self.busy = false;
        var ctx = self.context();
        return app.width(&ctx, &self.rows[slot], primary);
    }

    pub fn run(self: *Store, slot: usize, command: Command) !void {
        if (self.busy) return error.Busy;
        if (slot >= self.rows.len) return error.UnknownSlot;
        self.busy = true;
        defer self.busy = false;
        var ctx = self.context();
        const task = &self.rows[slot];
        switch (command) {
            .edit => |value| app.edit(&ctx, task, value),
            .reset => app.reset(&ctx, task),
            .remember => |value| app.remember(&ctx, task, value),
            .cycle => |value| app.cycle(&ctx, task, value),
            .swap => |other| {
                if (other >= self.rows.len) return error.UnknownSlot;
                app.swap(&ctx, task, &self.rows[other]);
            },
            .copied => |value| app.copied(&ctx, self.rows, slot, value),
            .replaceAll => |value| app.replaceAll(&ctx, self.rows, value),
            .finishAll => |value| app.finishAll(&ctx, self.rows, value),
        }
        try ctx.commit();
    }
};
