const h = @import("store");
const CellValue = union(enum) { empty, number: i64, formula: u32 };
const Cell = struct { id: u32, v: CellValue = .empty, xs: [4]u8 = @splat(0) };
test "spreadsheet-style state" { var s: h.Store(struct { n: u32 = 0 }, Cell) = undefined; s.init(@import("std").testing.allocator, .{}); defer s.deinit(); if (s.order.items.len > 0) _ = s.at(0).get(); }
