pub const Item = struct { digit: usize = 0 };

pub fn code(items: []const Item) usize {
    var number: usize = 0;
    for (items) |*item| {
        number = number * 10 + item.digit;
    }
    return number;
}

pub fn set(item: *Item, digit: usize) void {
    item.digit = digit;
}
