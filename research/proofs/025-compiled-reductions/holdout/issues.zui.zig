pub const Ticket = struct { escalated: bool = false, assigned: bool = false, reopened: bool = false };

pub fn pending(queue: []const Ticket) usize {
    var unresolved: usize = 0;
    for (queue) |*entry| {
        if (if (entry.escalated) entry.assigned else entry.reopened) unresolved += 1;
    }
    return unresolved;
}

pub fn escalate(entry: *Ticket, yes: bool) void {
    entry.escalated = yes;
}

pub fn assign(entry: *Ticket, yes: bool) void {
    entry.assigned = yes;
}

pub fn reopen(entry: *Ticket, yes: bool) void {
    entry.reopened = yes;
}
