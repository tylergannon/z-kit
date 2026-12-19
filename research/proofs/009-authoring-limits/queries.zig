const Task = @import("list").Task;
const policy = @import("policy");

// Each compiles directly as Zig and also as an input to the probe compiler.
pub fn urgent(tasks: []const Task) []const u8 {
    for (tasks) |task| {
        if (!task.done and policy.urgent(task)) return "yes";
    }
    return "no";
}

pub fn expanded(tasks: []const Task) []const u8 {
    for (tasks) |task| {
        if (!task.done and task.points >= 5) return "yes";
    }
    return "no";
}

pub fn available(tasks: []const Task) []const u8 {
    for (tasks) |task| {
        if (policy.open(task)) return "yes";
    }
    return "no";
}
