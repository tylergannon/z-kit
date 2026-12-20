// Hand-built control for the task toggle benchmark only. Each row has
// one cached Boolean and a dirty bit. A toggle always affects a read.
const std = @import("std");
const p = @import("plain");
const State = packed struct(u8) { match: bool, queued: bool = false, unused: u6 = 0 };
pub const Plan = struct {
    a: std.mem.Allocator,
    rows: []p.Task,
    total: usize = 0,
    states: []State,
    queue: []u32,
    len: usize = 0,

    pub fn init(a: std.mem.Allocator, rows: []p.Task) !Plan {
        const states = try a.alloc(State, rows.len);
        errdefer a.free(states);
        const queue = try a.alloc(u32, rows.len);
        var total: usize = 0;
        for (rows, states) |r, *s| {
            s.* = .{ .match = r.done and r.flags.urgent };
            total += @intFromBool(s.match);
        }
        return .{ .a = a, .rows = rows, .total = total, .states = states, .queue = queue };
    }

    pub fn deinit(self: *Plan) void {
        self.a.free(self.queue);
        self.a.free(self.states);
    }

    pub fn flush(self: *Plan) struct { rows: usize, published: usize } {
        const before = self.total;
        const n = self.len;
        for (self.queue[0..n]) |i| {
            const row = self.rows[i];
            const next = row.done and row.flags.urgent;
            const state = &self.states[i];
            self.total = self.total - @as(usize, @intFromBool(state.match)) + @as(usize, @intFromBool(next));
            state.* = .{ .match = next };
        }
        self.len = 0;
        return .{ .rows = n, .published = @intFromBool(before != self.total) };
    }
};

pub fn toggle(plan: *Plan, row: *p.Task) void {
    p.toggle(row);
    const offset = @intFromPtr(row) -% @intFromPtr(plan.rows.ptr);
    if (offset >= plan.rows.len * @sizeOf(p.Task)) return;
    const i = offset / @sizeOf(p.Task);
    if (plan.states[i].queued) return;
    plan.states[i].queued = true;
    plan.queue[plan.len] = @intCast(i);
    plan.len += 1;
}
