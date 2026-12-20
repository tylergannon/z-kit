pub const Bin = struct { in_stock: usize = 0, reserved: usize = 0, blocked: bool = false };

fn hasSpare(b: *const Bin) bool {
    return b.in_stock > b.reserved;
}

fn available(b: *const Bin) bool {
    return !b.blocked and hasSpare(b);
}

pub fn freeBins(bins: []const Bin) usize {
    var n: usize = 0;
    for (bins) |*b| {
        if (available(b)) n += 1;
    }
    return n;
}

pub fn reserve(bin: *Bin, amount: usize) void {
    bin.reserved = amount;
}

pub fn block(bin: *Bin, hidden: bool) void {
    bin.blocked = hidden;
}
