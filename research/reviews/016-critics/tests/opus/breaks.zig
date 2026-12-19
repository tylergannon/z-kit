const std = @import("std");
const h = @import("store");
const t = std.testing;

const Item = struct { id: u32, n: u16 = 0, title: []const u8 = "" };
const Root = struct { x: u16 = 0 };
const S = h.Store(Root, Item);

fn nView(s: *S, id: u32) u16 {
    const it = s.item(id) orelse return h.missing;
    return it.child("n").get();
}

// B1: a handle kept by a handler across a removal and a later insert reads
// another item's data. The generation check counts it but still returns data.
test "stale handle reads a different item after slot reuse" {
    var s: S = undefined;
    s.init(t.allocator, .{});
    defer s.deinit();
    _ = try s.append(1, .{ .id = 1, .n = 111 });
    const old = s.at(0); // handler keeps a handle to item 1
    s.remove(0);
    try s.flush(); // sweep releases slot (nothing watches key 1)
    _ = try s.append(2, .{ .id = 2, .n = 222 }); // reuses the slot
    const got = old.get();
    std.debug.print("\nB1: stale handle to item 1 read n={d} (item 2's value), stale count={d}\n", .{ got.n, s.core.stats.stale });
    try t.expectEqual(@as(u16, 222), got.n);
}

// B2: a renderer callback fires synchronously while a view is running (GTK
// emits "toggled"/"changed" when a property is set programmatically). The
// handler writes state from inside the view run.
var g_store: *S = undefined;
fn reentrantView(s: *S, id: u32) u16 {
    const it = s.item(id) orelse return h.missing;
    const v = it.child("n").get();
    // the "renderer" sets the native widget, which emits a signal, which runs
    // the author's handler synchronously:
    if (v < 3) s.item(id).?.child("n").set(v + 1);
    return v;
}
test "write from inside a view run (synchronous native signal)" {
    var s: S = undefined;
    s.init(t.allocator, .{});
    defer s.deinit();
    _ = try s.append(1, .{ .id = 1 });
    const c = try s.mount(reentrantView, 1);
    defer s.unmount(c);
    try s.flush();
    std.debug.print("B2: survived; state n={d}, screen shows {?d}, view runs={d}, queue empty={}\n", .{ s.item(1).?.child("n").get(), c.value, c.runs, s.core.first == null });
}
