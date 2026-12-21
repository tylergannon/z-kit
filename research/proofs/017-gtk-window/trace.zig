//! Records every call GTK makes back into the program, together with what
//! the program was in the middle of asking GTK to do at that moment.
//!
//! The program marks each call it makes into GTK with `call`, and each
//! handler GTK invokes with `callback` or `saw`. A handler that runs while a
//! `call` is open was invoked by GTK before that call returned.
const std = @import("std");

const gpa = std.heap.c_allocator;
const arrow = " > ";

/// Print each handler that does work to standard error as it runs.
pub var verbose = false;
/// Where `report` writes.
pub var sink: *const fn ([]const u8) void = undefined;
/// The deepest nesting seen. A binding that loops would run this up.
pub var deepest: usize = 0;

var stack: [24][]const u8 = undefined;
var depth: usize = 0;
var open_calls: usize = 0;

/// `examples` keeps the detail given with the first three sightings.
const Entry = struct { during: []u8, event: []const u8, count: u64, examples: std.ArrayList(u8) };
var entries: std.ArrayList(Entry) = .empty;
/// The entry counted last, valid until the stack next changes. The filter
/// asks about 10,000 rows in a row, and this keeps counting them cheap.
var last: ?usize = null;

pub const Scope = struct {
    is_call: bool,

    pub fn end(scope: Scope) void {
        depth -= 1;
        if (scope.is_call) open_calls -= 1;
        last = null;
    }
};

/// The program is about to call into GTK.
pub fn call(comptime name: []const u8) Scope {
    return push(name, true);
}

/// GTK has called the program, and the handler goes on to do work.
pub fn callback(comptime name: []const u8, detail: []const u8) Scope {
    if (verbose) std.debug.print("{s}  . {s}  {s}\n", .{ ("                        ")[0..depth], name, detail });
    saw(name, detail);
    return push("[" ++ name ++ "]", false);
}

/// True when a handler is running before a call into GTK has returned.
pub fn insideCall() bool {
    return open_calls > 0;
}

fn push(name: []const u8, is_call: bool) Scope {
    if (depth == stack.len) @panic("callbacks nested 24 deep: the binding is looping");
    stack[depth] = name;
    depth += 1;
    deepest = @max(deepest, depth);
    if (is_call) open_calls += 1;
    last = null;
    return .{ .is_call = is_call };
}

/// GTK has called the program. `event` must be a string literal.
pub fn saw(event: []const u8, detail: []const u8) void {
    if (last) |i| {
        if (entries.items[i].event.ptr == event.ptr) {
            entries.items[i].count += 1;
            return;
        }
    }
    var buffer: [1024]u8 = undefined;
    var len: usize = 0;
    for (stack[0..depth], 0..) |name, i| {
        const piece = if (i == 0) "" else arrow;
        if (len + piece.len + name.len > buffer.len) break;
        @memcpy(buffer[len..][0..piece.len], piece);
        @memcpy(buffer[len + piece.len ..][0..name.len], name);
        len += piece.len + name.len;
    }
    const during = buffer[0..len];
    for (entries.items, 0..) |*entry, i| {
        if (entry.event.ptr == event.ptr and std.mem.eql(u8, entry.during, during)) {
            entry.count += 1;
            if (entry.count <= 3) note(entry, detail);
            // Events with a detail keep taking the slow path, to record it.
            last = if (detail.len == 0) i else null;
            return;
        }
    }
    entries.append(gpa, .{
        .during = gpa.dupe(u8, during) catch @panic("out of memory"),
        .event = event,
        .count = 1,
        .examples = .empty,
    }) catch @panic("out of memory");
    note(&entries.items[entries.items.len - 1], detail);
    last = if (detail.len == 0) entries.items.len - 1 else null;
}

fn note(entry: *Entry, detail: []const u8) void {
    if (detail.len == 0) return;
    var buffer: [80]u8 = undefined;
    const text = std.mem.print(&buffer, "{s}'{s}'", .{ if (entry.examples.items.len == 0) "" else ", then ", detail[0..@min(detail.len, 60)] }) catch return;
    entry.examples.appendSlice(gpa, text) catch @panic("out of memory");
}

/// Forget what was seen, without writing it.
pub fn discard() void {
    for (entries.items) |*entry| {
        gpa.free(entry.during);
        entry.examples.deinit(gpa);
    }
    entries.clearRetainingCapacity();
    last = null;
}

/// How many times an event was seen since the last report, in any setting.
pub fn count(event: []const u8) u64 {
    var n: u64 = 0;
    for (entries.items) |entry| {
        if (std.mem.eql(u8, entry.event, event)) n += entry.count;
    }
    return n;
}

/// Write what was seen since the last report, then forget it.
pub fn report(indent: []const u8) void {
    var line: [1400]u8 = undefined;
    if (entries.items.len == 0) {
        sink(std.mem.print(&line, "{s}(GTK made no calls back)\n", .{indent}) catch unreachable);
    }
    for (entries.items) |entry| {
        const where = if (entry.during.len == 0) "from GTK's own loop" else entry.during;
        const text = if (entry.examples.items.len == 0)
            std.mem.print(&line, "{s}{s}{s}{s} x{d}\n", .{ indent, where, arrow, entry.event, entry.count })
        else
            std.mem.print(&line, "{s}{s}{s}{s} x{d}   saw {s}\n", .{ indent, where, arrow, entry.event, entry.count, entry.examples.items });
        sink(text catch line[0..]);
    }
    discard();
}
