const h = @import("store");
const Ship = struct { id: u32, x: f32 = 0, y: f32 = 0 };
test "asteroids-style state" { var s: h.Store(struct { score: u32 = 0 }, Ship) = undefined; s.init(@import("std").testing.allocator, .{}); defer s.deinit(); if (s.order.items.len > 0) _ = s.at(0).get(); }
