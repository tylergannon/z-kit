const std = @import("std");
const Allocator = std.mem.Allocator;
pub const Work = struct { rows: usize, published: usize };

pub fn Fallback(comptime Row: type, comptime reduce: fn ([]const Row) usize) type {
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

// Assign each primitive leaf a bit in declaration order. A projected struct
// occupies a contiguous range even if Zig reorders the fields in memory.
fn leaves(comptime T: type) usize {
    if (@typeInfo(T) != .@"struct") return 1;
    var n: usize = 0;
    for (std.meta.fieldNames(T)) |name| n += leaves(@FieldType(T, name));
    return n;
}

fn offset(comptime T: type, comptime name: []const u8) usize {
    var n: usize = 0;
    for (std.meta.fieldNames(T)) |field| {
        if (std.mem.eql(u8, field, name)) return n;
        n += leaves(@FieldType(T, field));
    }
    unreachable;
}

pub fn Handles(comptime Row: type, comptime unit: bool) type {
    return struct {
        const field_count = leaves(Row);
        const Mask = @Int(.unsigned, field_count + 2);
        const dirty = @as(Mask, 1) << field_count;
        const one = dirty << 1;
        const Entry = struct {
            bits: Mask = 0,
            amount: if (unit) void else usize = if (unit) {} else 0,

            inline fn contribution(self: Entry) usize {
                return if (unit) @intFromBool(self.bits & one != 0) else self.amount;
            }
        };
        const Store = struct {
            entries: std.ArrayList(Entry) = .empty,
            queue: std.ArrayList(usize) = .empty,
            // Keep the first pending row inline. A one-row batch never writes
            // a dirty bit or touches the backing queue.
            first: ?usize = null,

            inline fn schedule(self: *Store, slot: usize, mask: Mask) void {
                const entry = &self.entries.items[slot];
                if (entry.bits & mask == 0) return;
                const first = self.first orelse {
                    self.first = slot;
                    return;
                };
                if (first == slot or entry.bits & dirty != 0) return;
                entry.bits |= dirty;
                self.queue.appendAssumeCapacity(slot);
            }
        };

        // The slot is classified once, at the public mutation boundary.
        // A private helper takes the same Ref(P) for every path of type P.
        pub fn Ref(comptime P: type) type {
            const info = @typeInfo(P).pointer;
            const T = info.child;
            const read_only = info.attrs.@"const";
            return struct {
                const Self = @This();
                ptr: P,
                start: usize = 0,
                observer: if (read_only) ?*Mask else ?*Store = null,
                slot: usize = 0,

                fn FieldPtr(comptime name: []const u8) type {
                    const F = @FieldType(T, name);
                    return if (read_only) *const F else *F;
                }

                pub inline fn child(self: Self, comptime name: []const u8) Ref(FieldPtr(name)) {
                    return .{
                        .ptr = &@field(self.ptr, name),
                        .start = self.start + comptime offset(T, name),
                        .observer = self.observer,
                        .slot = self.slot,
                    };
                }

                pub fn asConst(self: Self) Ref(*const T) {
                    if (read_only) return self;
                    // Reads in an edit don't subscribe the reduction.
                    return .{ .ptr = self.ptr };
                }

                inline fn mask(self: Self) Mask {
                    const all: Mask = comptime (1 << leaves(T)) - 1;
                    return all << @intCast(self.start);
                }

                pub inline fn get(self: Self) T {
                    if (read_only) {
                        if (self.observer) |bits| bits.* |= self.mask();
                    }
                    return self.ptr.*;
                }

                pub inline fn set(self: Self, value: T) void {
                    if (@typeInfo(T) == .@"struct") {
                        inline for (comptime std.meta.fieldNames(T)) |field| {
                            self.child(field).set(@field(value, field));
                        }
                        return;
                    }
                    if (std.meta.eql(self.ptr.*, value)) return;
                    self.ptr.* = value;
                    if (self.observer) |store| store.schedule(self.slot, self.mask());
                }
            };
        }

        pub fn Plan(comptime evaluate: fn (Ref(*const Row)) usize) type {
            return struct {
                const Self = @This();
                allocator: Allocator,
                rows: []Row,
                store: Store = .{},
                total: usize = 0,
                removed: usize = 0,

                fn measure(row: *const Row) Entry {
                    var entry = Entry{};
                    const amount = evaluate(.{ .ptr = row, .observer = &entry.bits });
                    if (unit) {
                        std.debug.assert(amount <= 1);
                        if (amount == 1) entry.bits |= one;
                    } else entry.amount = amount;
                    return entry;
                }

                pub fn init(a: Allocator, rows: []Row) !Self {
                    var self = Self{ .allocator = a, .rows = rows };
                    errdefer self.deinit();
                    try self.store.entries.ensureTotalCapacityPrecise(a, rows.len);
                    try self.store.queue.ensureTotalCapacityPrecise(a, rows.len);
                    for (rows) |*row| {
                        const entry = measure(row);
                        self.store.entries.appendAssumeCapacity(entry);
                        self.total += entry.contribution();
                    }
                    return self;
                }

                pub fn deinit(self: *Self) void {
                    self.store.entries.deinit(self.allocator);
                    self.store.queue.deinit(self.allocator);
                }

                pub inline fn borrow(self: *Self, row: *Row) Ref(*Row) {
                    const stride = @sizeOf(Row);
                    const bytes = @intFromPtr(row) -% @intFromPtr(self.rows.ptr);
                    if (stride == 0 or bytes >= self.rows.len * stride or bytes % stride != 0)
                        return .{ .ptr = row };
                    return .{ .ptr = row, .observer = &self.store, .slot = bytes / stride };
                }

                pub fn append(self: *Self, rows: []Row) !void {
                    std.debug.assert(self.store.first == null and rows.len == self.store.entries.items.len + 1);
                    self.rows = rows;
                    try self.store.queue.ensureTotalCapacity(self.allocator, rows.len);
                    try self.store.entries.append(self.allocator, .{ .bits = dirty });
                    self.store.first = rows.len - 1;
                }

                pub fn swapRemove(self: *Self, rows: []Row, i: usize) void {
                    std.debug.assert(self.store.first == null and rows.len + 1 == self.store.entries.items.len);
                    self.rows = rows;
                    self.removed = self.store.entries.swapRemove(i).contribution();
                }

                pub fn swap(self: *Self, i: usize, j: usize) void {
                    std.debug.assert(self.store.first == null);
                    const entries = self.store.entries.items;
                    std.mem.swap(Entry, &entries[i], &entries[j]);
                }

                pub inline fn flush(self: *Self) Work {
                    const before = self.total;
                    const first = self.store.first orelse {
                        self.total -= self.removed;
                        self.removed = 0;
                        return .{ .rows = 0, .published = @intFromBool(before != self.total) };
                    };
                    self.store.first = null;
                    const head = &self.store.entries.items[first];
                    var retained = before - head.contribution();
                    head.* = measure(&self.rows[first]);
                    // Each partial sum is bounded by the old or final total.
                    var fresh = head.contribution();
                    const work = self.store.queue.items;
                    for (work) |i| {
                        const entry = &self.store.entries.items[i];
                        retained -= entry.contribution();
                        entry.* = measure(&self.rows[i]);
                        fresh += entry.contribution();
                    }
                    self.store.queue.clearRetainingCapacity();
                    self.total = retained + fresh;
                    return .{ .rows = work.len + 1, .published = @intFromBool(before != self.total) };
                }
            };
        }
    };
}
