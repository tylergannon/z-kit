//! Counts renders for tests of synchronous signal delivery.
const g = @import("../root.zig");

pub const Counter = struct {
    signal: g.ReadSignal(i32),
    runs: usize = 0,
    value: i32 = 0,
    wakes: usize = 0,

    pub fn wake(self: *Counter) void {
        self.wakes += 1;
    }

    pub fn render(self: *Counter) anyerror!void {
        self.value = try self.signal.get();
        self.runs += 1;
    }
};
