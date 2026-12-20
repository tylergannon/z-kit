const api = @import("abi.zig");
var counts: api.Counts = .{};

fn press(host: *const api.Host) callconv(.c) void {
    counts.presses += 1;
    host.write(host.ctx, api.right, host.read(host.ctx, api.right) + 3);
}

fn compute(host: *const api.Host) callconv(.c) u16 {
    counts.evaluations += 1;
    return host.read(host.ctx, api.right) * 3 + 1;
}

const table: api.Guest = .{ .press = &press, .compute = &compute, .counts = &counts };
export fn zv_guest() callconv(.c) *const api.Guest {
    return &table;
}
