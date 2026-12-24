const s = @import("reactive_stores");
const Item = struct {
    price: u32,
    pub const store_options = .{ .price = .{ .skipp = true } };
};

comptime {
    _ = s.Store(Item);
}
