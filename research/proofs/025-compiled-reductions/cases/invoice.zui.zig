pub const Line = struct {
    billed: bool = false,
    units: usize = 0,
    rate: usize = 0,
};

fn price(line: *const Line) usize {
    return line.units * line.rate;
}

pub fn total(lines: []const Line) usize {
    var sum: usize = 0;
    for (lines) |*line| {
        if (line.billed) sum += price(line);
    }
    return sum;
}

pub fn bill(line: *Line, value: bool) void {
    line.billed = value;
}

pub fn charge(line: *Line, units: usize, rate: usize) void {
    line.units = units;
    line.rate = rate;
}
