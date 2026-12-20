pub const Product = struct { quantity: usize = 0, cents: usize = 0 };

pub fn subtotal(basket: []const Product) usize {
    var result: usize = 0;
    for (basket) |*sku| {
        result += sku.quantity * sku.cents;
    }
    return result;
}

pub fn change(sku: *Product, n: usize) void {
    sku.quantity = n;
}
