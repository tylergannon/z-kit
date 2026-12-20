pub const Step = struct { threshold: usize = 0 };

pub fn reached(path: []const Step) usize {
    var level: usize = 0;
    for (path) |*step| {
        if (step.threshold <= level) level += 1;
    }
    return level;
}

pub fn revise(s: *Step, x: usize) void {
    s.threshold = x;
}
