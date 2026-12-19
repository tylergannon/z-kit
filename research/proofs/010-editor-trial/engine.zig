//! A retained, keyed, single-threaded text surface. Domain commands run
//! separately. The only mutation boundary the view sees is publication.
const std = @import("std");
const shape = @import("shape.zig");
const ui = @import("surface.zig");
const Allocator = std.mem.Allocator;
const Mask = shape.Mask;

pub const Mode = enum { plain, whole, dynamic };
pub const Ticket = struct { store: u64, id: u64, serial: u64, column: usize };
var next_store: u64 = 0;

fn countViews(comptime V: type) usize {
    var count: usize = 0;
    for (std.meta.declarations(V)) |name| {
        if (!std.mem.startsWith(u8, name, "observe.") and @typeInfo(@TypeOf(@field(V, name))) == .@"fn") count += 1;
    }
    return count;
}
pub fn names(comptime V: type) [countViews(V)][]const u8 {
    var result: [countViews(V)][]const u8 = undefined;
    var n: usize = 0;
    for (std.meta.declarations(V)) |name| {
        if (!std.mem.startsWith(u8, name, "observe.") and @typeInfo(@TypeOf(@field(V, name))) == .@"fn") {
            result[n] = name;
            n += 1;
        }
    }
    return result;
}

pub fn Engine(comptime D: type, comptime V: type, comptime mode: Mode) type {
    return WithReads(D, V, mode, shape.Observer(D.Issue, D.Context));
}

pub fn WithReads(comptime D: type, comptime V: type, comptime mode: Mode, comptime Reads: type) type {
    const Issue = D.Issue;
    const Context = D.Context;

    const columns = comptime names(V);
    const N = columns.len;
    const selective = mode != .plain;
    const Snapshot = if (selective) ?shape.Snapshot(Issue) else void;
    const Deps = if (selective) [N]Mask else void;
    const Row = struct {
        id: u64,
        nodes: [N]?*ui.Widget = @splat(null),
        reads: Deps = if (selective) @splat(0) else {},
        snapshot: Snapshot = if (selective) null else {},

        fn destroy(r: *@This(), a: Allocator) usize {
            var removed: usize = 0;
            for (r.nodes) |slot| if (slot) |w| {
                w.discard(a);
                removed += 1;
            };
            if (selective) if (r.snapshot) |s| s.deinit();
            a.destroy(r);
            return removed;
        }
    };
    const Table = std.AutoHashMapUnmanaged(u64, *Row);
    return struct {
        const Self = @This();
        pub const Stats = struct {
            visited: usize = 0,
            bindings: [N]usize = @splat(0),
            wide: usize = 0,
            mounted: usize = 0,
            removed: usize = 0,
            replaced: usize = 0,
            reordered: bool = false,
            input: shape.Stats = .{},
            pub fn calls(s: @This()) usize {
                var total: usize = 0;
                for (s.bindings) |n| total += n;
                return total;
            }
        };

        a: Allocator,
        store: u64,
        serial_counter: u64 = 0,
        table: Table = .empty,
        order: std.ArrayList(u64) = .empty,
        context: ?shape.Snapshot(Context) = null,
        stats: Stats = .{},
        pending: bool = true,

        pub fn init(a: Allocator) Self {
            next_store += 1;
            return .{ .a = a, .store = next_store };
        }
        pub fn deinit(self: *Self) void {
            var it = self.table.valueIterator();
            while (it.next()) |r| _ = r.*.destroy(self.a);
            self.table.deinit(self.a);
            self.order.deinit(self.a);
            if (self.context) |s| s.deinit();
            self.* = undefined;
        }

        pub fn column(name: []const u8) usize {
            for (columns, 0..) |key, i| if (std.mem.eql(u8, key, name)) return i;
            @panic("unknown view");
        }
        pub fn count(self: *const Self) usize {
            return self.order.items.len;
        }
        pub fn idAt(self: *const Self, i: usize) u64 {
            return self.order.items[i];
        }
        pub fn node(self: *const Self, id: u64, name: []const u8) ?*ui.Widget {
            const r = self.table.get(id) orelse return null;
            return r.nodes[column(name)];
        }
        pub fn text(self: *const Self, id: u64, name: []const u8) ?[]const u8 {
            return (self.node(id, name) orelse return null).text;
        }
        pub fn serial(self: *const Self, id: u64, name: []const u8) ?u64 {
            return (self.node(id, name) orelse return null).serial;
        }
        pub fn capture(self: *const Self, id: u64, name: []const u8) ?Ticket {
            if (self.pending) return null;
            return .{ .store = self.store, .id = id, .column = column(name), .serial = self.serial(id, name) orelse return null };
        }
        pub fn live(self: *const Self, t: Ticket) bool {
            if (self.pending or t.store != self.store or t.column >= N) return false;
            const r = self.table.get(t.id) orelse return false;
            const w = r.nodes[t.column] orelse return false;
            return w.serial == t.serial;
        }

        const Update = struct {
            target: *Row,
            fresh: bool,
            snapshot: Snapshot = if (selective) null else {},
            reads: Deps = if (selective) @splat(0) else {},
            ops: [N]ui.Delta = @splat(.keep),

            fn cancel(u: Update, a: Allocator) void {
                for (u.ops) |op| op.cancel(a);
                if (selective) if (u.snapshot) |s| s.deinit();
                if (u.fresh) a.destroy(u.target);
            }

            fn changed(u: Update) bool {
                if (u.fresh) return true;
                if (selective and (u.snapshot != null or !std.mem.eql(Mask, &u.reads, &u.target.reads))) return true;
                for (u.ops) |op| if (op != .keep) return true;
                return false;
            }

            fn publish(u: Update, host: *Self, stats: *Stats) void {
                const row = u.target;
                if (selective) {
                    if (u.snapshot) |next| {
                        if (row.snapshot) |old| old.deinit();
                        row.snapshot = next;
                    }
                    // Rewire even if the output compared equal.
                    row.reads = u.reads;
                }
                for (u.ops, &row.nodes) |op, *slot| {
                    switch (op) {
                        .mount => stats.mounted += 1,
                        .unmount => stats.removed += 1,
                        .replace => stats.replaced += 1,
                        .keep => {},
                    }
                    op.commit(host.a, slot, &host.serial_counter);
                }
            }
        };

        fn prepare(self: *Self, row: *const Issue, ctx: *const Context, ctx_diff: Mask, stats: *Stats) !Update {
            const old = self.table.get(row.id);
            const r = old orelse try self.a.create(Row);
            if (old == null) r.* = .{ .id = row.id };
            var u: Update = .{ .target = r, .fresh = old == null, .reads = r.reads };
            errdefer u.cancel(self.a);
            var diff = ctx_diff;
            if (selective) {
                const changed = if (r.snapshot) |s| Reads.rowDiff(s.value, row.*, &stats.input) else std.math.maxInt(Mask);
                if (changed != 0) u.snapshot = try shape.Snapshot(Issue).init(self.a, row.*, &stats.input);
                diff |= changed;
            }
            inline for (columns, 0..) |name, i| {
                if (!selective or u.fresh or r.reads[i] & diff != 0) {
                    var reads: Reads = .{};
                    const label: ?[]const u8 = if (mode == .dynamic)
                        @field(V, "observe." ++ name)(&reads, row, ctx)
                    else
                        @field(V, name)(row, ctx);
                    stats.bindings[i] += 1;
                    if (reads.wide) stats.wide += 1;
                    if (selective) u.reads[i] = if (mode == .whole) std.math.maxInt(Mask) else reads.bits;
                    u.ops[i] = try ui.Delta.prepare(self.a, r.nodes[i], label);
                }
            }
            return u;
        }

        // Optional writer analysis. The caller promises this is the only
        // issue that may differ, and that context and structure are stable.
        // The application still pays for its own lookup by id.
        pub fn updateOne(self: *Self, item: *const Issue, ctx: *const Context) !bool {
            if (self.pending) return false;
            const on_screen = self.table.contains(item.id);
            if (D.visible(item, ctx) != on_screen) return false;
            self.pending = true;
            var stats = Stats{ .visited = 1 };
            if (on_screen) {
                const update = try self.prepare(item, ctx, 0, &stats);
                update.publish(self, &stats);
            }
            self.stats = stats;
            self.pending = false;
            return true;
        }

        // A failed allocation leaves the previous host intact. Retry with
        // sync() over the already changed model, never replay the command.
        pub fn sync(self: *Self, items: []const Issue, ctx: *const Context) !void {
            self.pending = true;
            var stats: Stats = .{};
            var next_ctx: ?shape.Snapshot(Context) = null;
            errdefer if (next_ctx) |s| s.deinit();
            const diff: Mask = if (!selective) 0 else if (self.context) |c| Reads.contextDiff(c.value, ctx.*, &stats.input) else std.math.maxInt(Mask);
            if (selective and diff != 0) next_ctx = try shape.Snapshot(Context).init(self.a, ctx.*, &stats.input);
            var order: std.ArrayList(u64) = .empty;
            errdefer order.deinit(self.a);
            var next: Table = .empty;
            errdefer next.deinit(self.a);
            var todo: std.ArrayList(Update) = .empty;
            defer todo.deinit(self.a);
            errdefer for (todo.items) |u| u.cancel(self.a);
            var visible: usize = 0;
            for (items) |*item| {
                stats.visited += 1;
                if (!D.visible(item, ctx)) continue;
                // A stable order does not require rebuilding either index.
                if (!stats.reordered and (visible >= self.count() or self.idAt(visible) != item.id)) {
                    stats.reordered = true;
                    try order.appendSlice(self.a, self.order.items[0..visible]);
                    for (order.items) |key| try next.put(self.a, key, self.table.get(key).?);
                }
                const u = try self.prepare(item, ctx, diff, &stats);
                errdefer u.cancel(self.a);
                if (stats.reordered) {
                    const e = try next.getOrPut(self.a, item.id);
                    if (e.found_existing) return error.DuplicateKey;
                    e.value_ptr.* = u.target;
                    try order.append(self.a, item.id);
                }
                if (u.changed()) try todo.append(self.a, u);
                visible += 1;
            }
            // From here on there are no fallible operations.
            if (stats.reordered) {
                for (self.order.items) |id| {
                    if (!next.contains(id)) stats.removed += self.table.get(id).?.destroy(self.a);
                }
                self.order.deinit(self.a);
                self.order = order;
                self.table.deinit(self.a);
                self.table = next;
            } else if (visible < self.count()) {
                stats.reordered = true;
                for (self.order.items[visible..]) |id| {
                    stats.removed += self.table.get(id).?.destroy(self.a);
                    _ = self.table.remove(id);
                }
                self.order.shrinkRetainingCapacity(visible);
            }
            for (todo.items) |u| u.publish(self, &stats);
            if (next_ctx) |c| {
                if (self.context) |old| old.deinit();
                self.context = c;
            }
            self.stats = stats;
            self.pending = false;
        }
    };
}
