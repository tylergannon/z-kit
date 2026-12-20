//! A reduction owns its cache and observes one row at a time. No subscriptions
//! or pointers into the user's slice survive in the cache.
const std = @import("std");
const Allocator = std.mem.Allocator;
pub const Work = struct { rows: usize, published: usize };

// Assign one bit per scalar, including one for a borrowed string. Zig may
// reorder fields, so map actual byte offsets rather than declaration order.
fn leaves(comptime T: type) usize {
    if (@typeInfo(T) != .@"struct") return 1;
    var n: usize = 0;
    for (@typeInfo(T).@"struct".field_types) |F| n += leaves(F);
    return n;
}

fn layout(comptime T: type, table: anytype, start: usize, bit: *usize) void {
    if (@typeInfo(T) == .@"struct") {
        for (@typeInfo(T).@"struct".field_names) |f|
            layout(@FieldType(T, f), table, start + @offsetOf(T, f), bit);
    } else {
        @memset(table[start..][0..@sizeOf(T)], @as(@TypeOf(table[0]), 1) << @intCast(bit.*));
        bit.* += 1;
    }
}

pub fn Reads(comptime Row: type) type {
    return struct {
        const Mask = @Int(.unsigned, @max(1, leaves(Row)));
        const offsets = blk: {
            @setEvalBranchQuota(100000);
            var bits: [@sizeOf(Row)]Mask = @splat(0);
            var bit: usize = 0;
            layout(Row, &bits, 0, &bit);
            break :blk bits;
        };
        base: usize,
        mask: Mask = 0,

        pub inline fn get(self: *@This(), ptr: anytype) @TypeOf(ptr.*) {
            const T = @TypeOf(ptr.*);
            const off = @intFromPtr(ptr) -% self.base;
            if (off < @sizeOf(Row)) {
                if (@typeInfo(T) == .@"struct") {
                    for (offsets[off..][0..@sizeOf(T)]) |b| self.mask |= b;
                } else self.mask |= offsets[off];
            }
            return ptr.*;
        }
    };
}

pub fn Incremental(comptime Row: type, comptime Value: type, comptime evaluate: fn (*Reads(Row), *const Row) usize) type {
    const Trace = Reads(Row);
    const Entry = packed struct {
        mask: Trace.Mask = 0,
        value: Value = 0,
        queued: bool = false,
    };

    return struct {
        const Self = @This();
        allocator: Allocator,
        rows: []Row,
        cache: std.ArrayList(Entry) = .empty,
        // Keep one index inline. Typical single edits avoid the queue allocation's
        // data entirely. Further distinct edits spill into reserved storage.
        first: ?usize = null,
        queue: std.ArrayList(usize) = .empty,
        total: usize = 0,
        removed: usize = 0,

        inline fn run(row: *const Row) Entry {
            var trace = Trace{ .base = @intFromPtr(row) };
            const value = evaluate(&trace, row);
            return .{ .mask = trace.mask, .value = @intCast(value) };
        }

        pub fn init(a: Allocator, rows: []Row) !Self {
            var self = Self{ .allocator = a, .rows = rows };
            errdefer self.deinit();
            self.cache = try .initCapacity(a, rows.len);
            self.queue = try .initCapacity(a, rows.len);
            for (rows) |*row| {
                const entry = run(row);
                self.cache.appendAssumeCapacity(entry);
                self.total += entry.value;
            }
            return self;
        }

        pub fn deinit(self: *Self) void {
            self.queue.deinit(self.allocator);
            self.cache.deinit(self.allocator);
        }

        // Pointers to drafts and local temporaries take the same write path.
        // Only an address in the registered interval can enqueue a row.
        pub inline fn member(self: *Self, base: anytype, dest: anytype, value: @TypeOf(dest.*)) void {
            // For a direct chain rooted at a Row pointer, the compiler can fold
            // the offset and divide the row address difference exactly.
            if (@TypeOf(base) != *Row or @typeInfo(@TypeOf(dest.*)) == .@"struct") {
                return self.set(dest, value);
            }
            if (std.meta.eql(dest.*, value)) return;
            dest.* = value;
            const delta = @intFromPtr(base) -% @intFromPtr(self.rows.ptr);
            if (delta >= self.rows.len * @sizeOf(Row)) return;
            self.mark(@divExact(delta, @sizeOf(Row)), @intFromPtr(dest) - @intFromPtr(base));
        }

        pub fn set(self: *Self, dest: anytype, value: @TypeOf(dest.*)) void {
            const T = @TypeOf(dest.*);
            if (@typeInfo(T) == .@"struct") {
                inline for (@typeInfo(T).@"struct".field_names) |f|
                    self.set(&@field(dest.*, f), @field(value, f));
                return;
            }
            if (std.meta.eql(dest.*, value)) return;
            dest.* = value;
            const delta = @intFromPtr(dest) -% @intFromPtr(self.rows.ptr);
            if (delta >= self.rows.len * @sizeOf(Row)) return;
            self.mark(delta / @sizeOf(Row), delta % @sizeOf(Row));
        }

        inline fn mark(self: *Self, idx: usize, offset: usize) void {
            const entry = &self.cache.items[idx];
            if (!entry.queued and entry.mask & Trace.offsets[offset] != 0) {
                if (self.first) |first| {
                    if (idx == first) return;
                    entry.queued = true;
                    self.queue.appendAssumeCapacity(idx);
                } else self.first = idx;
            }
        }

        pub fn append(self: *Self, rows: []Row) !void {
            const i = self.cache.items.len;
            std.debug.assert(rows.len == i + 1 and self.first == null);
            self.rows = rows;
            try self.queue.ensureTotalCapacity(self.allocator, rows.len);
            try self.cache.append(self.allocator, .{});
            self.first = i;
        }

        pub fn swapRemove(self: *Self, rows: []Row, i: usize) void {
            std.debug.assert(rows.len + 1 == self.cache.items.len and self.first == null);
            self.rows = rows;
            self.removed += self.cache.swapRemove(i).value;
        }

        pub fn swap(self: *Self, i: usize, j: usize) void {
            std.debug.assert(self.first == null);
            std.mem.swap(Entry, &self.cache.items[i], &self.cache.items[j]);
        }

        pub inline fn flush(self: *Self) Work {
            const old = self.total;
            // Both partial sums fit even if adding a new large contribution
            // before removing an old one would overflow.
            var kept = old - self.removed;
            var added: usize = 0;
            self.removed = 0;
            const n = self.queue.items.len + @as(usize, @intFromBool(self.first != null));
            if (self.first) |i| {
                const entry = &self.cache.items[i];
                kept -= entry.value;
                entry.* = run(&self.rows[i]);
                added = entry.value;
                self.first = null;
            }
            for (self.queue.items) |i| {
                const entry = &self.cache.items[i];
                kept -= entry.value;
                entry.* = run(&self.rows[i]);
                added += entry.value;
            }
            self.queue.clearRetainingCapacity();
            self.total = kept + added;
            return .{ .rows = n, .published = @intFromBool(old != self.total) };
        }
    };
}

pub fn Scan(comptime Row: type, comptime reduce: fn ([]const Row) usize) type {
    return struct {
        const Self = @This();
        rows: []Row,
        total: usize,

        pub fn init(_: Allocator, rows: []Row) !Self {
            return .{ .rows = rows, .total = reduce(rows) };
        }
        pub fn deinit(_: *Self) void {}
        pub fn append(self: *Self, rows: []Row) !void {
            self.rows = rows;
        }
        pub fn swapRemove(self: *Self, rows: []Row, _: usize) void {
            self.rows = rows;
        }
        pub fn swap(_: *Self, _: usize, _: usize) void {}
        pub fn flush(self: *Self) Work {
            const old = self.total;
            self.total = reduce(self.rows);
            return .{ .rows = self.rows.len, .published = @intFromBool(old != self.total) };
        }
    };
}

// A pure helper can also run on the edit path. There it receives null.
pub inline fn read(ctx: anytype, ptr: anytype) @TypeOf(ptr.*) {
    if (@typeInfo(@TypeOf(ctx)) == .optional) {
        if (ctx) |trace| return trace.get(ptr);
        return ptr.*;
    }
    return ctx.get(ptr);
}
