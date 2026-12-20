pub const Sample = struct { value: usize = 0 };

pub fn aboveFirst(samples: []const Sample) usize {
    var hits: usize = 0;
    for (samples) |*s| {
        if (s.value > samples[0].value) hits += 1;
    }
    return hits;
}

pub fn write(s: *Sample, x: usize) void {
    s.value = x;
}
