//! Proves results from edited input to published value, and reactive teardown when a workbook closes.
const std = @import("std");
const g = @import("reactive_graph");
const t = @import("../types.zig");
const parser = @import("../formula/parser.zig");
const eval = @import("../formula/eval.zig");
const Engine = @import("engine.zig").Engine;
const Jobs = @import("jobs.zig").Jobs;
const Grid = @import("../model/grid.zig").Grid;
const History = @import("../model/history.zig").History;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

/// A workbook without a window. Every edit goes through Grid, then Engine.
const Book = struct {
    rt: g.Runtime,
    owner: g.Owner,
    worker: g.Worker,
    grid: Grid,
    engine: Engine,

    fn init(self: *Book, gpa: std.mem.Allocator) !void {
        self.rt = .init(gpa);
        errdefer self.rt.deinit();
        self.owner = try .new(&self.rt);
        errdefer self.owner.deinit();
        self.worker = .{ .rt = &self.rt, .gpa = std.testing.allocator, .io = std.testing.io, .limit = 1, .host = self, .wake = struct {
            fn wake(_: *anyopaque) void {}
        }.wake };
        errdefer self.worker.deinit();
        self.grid = try .init(self.owner, .{ .max_cells = 1 << 22, .max_cell_bytes = 1 << 26, .max_content_bytes = 1 << 26, .max_history_bytes = 1 << 20, .max_import_bytes = 0 });
        errdefer self.grid.deinit();
        self.engine = try .init(self.owner, &self.worker, &self.grid);
    }

    /// Anything the engine left alive fails here, apart from what the test's owner holds.
    fn deinit(self: *Book) void {
        self.engine.deinit();
        self.grid.deinit();
        self.owner.deinit();
        self.worker.deinit();
        self.rt.executor.runUntilIdle() catch @panic("a task failed during shutdown");
        var stats = self.rt.stats;
        stats.unobserved_reads = 0;
        expectEqual(g.Stats{}, stats) catch @panic("live reactive state after close");
        self.rt.deinit();
    }

    fn apply(self: *Book, changes: []const t.EditDelta.Change) !void {
        try self.grid.apply(changes);
        try self.engine.invalidate(changes);
    }

    fn put(self: *Book, at: t.Address, content: t.CellContent) !void {
        try self.apply(&.{.{ .address = at, .before = try self.grid.read(at), .after = .{ .content = content } }});
    }

    fn set(self: *Book, name: []const u8, input: []const u8) !void {
        try self.put(address(name), typed(input));
    }

    fn get(self: *Book, name: []const u8) !t.Value {
        return self.engine.value(address(name));
    }

    fn expectNumber(self: *Book, name: []const u8, wanted: f64) !void {
        const found = try self.get(name);
        errdefer std.debug.print("{s} is {any}\n", .{ name, found });
        try expect(found == .number);
        try expectEqual(wanted, found.number);
    }

    fn expectText(self: *Book, name: []const u8, wanted: []const u8) !void {
        const found = try self.get(name);
        errdefer std.debug.print("{s} is {any}\n", .{ name, found });
        try expect(found == .text);
        try std.testing.expectEqualStrings(wanted, found.text);
    }

    fn expectError(self: *Book, name: []const u8, wanted: t.ErrorCode) !void {
        const found = try self.get(name);
        errdefer std.debug.print("{s} is {any}\n", .{ name, found });
        try expect(found == .err);
        try expectEqual(wanted, found.err.code);
    }

    /// A member names itself as the origin. A reader names the member it read.
    fn expectMember(self: *Book, name: []const u8) !void {
        try self.expectError(name, .cycle);
        try expectEqual(address(name), (try self.get(name)).err.origin.?);
    }
};

fn typed(input: []const u8) t.CellContent {
    if (input.len == 0) return .{ .literal = .blank };
    if (input[0] == '=') return .{ .formula = input };
    if (std.fmt.parseFloat(f64, input)) |x| return .{ .literal = .{ .number = x } } else |_| {}
    return .{ .literal = .{ .text = input } };
}

fn address(name: []const u8) t.Address {
    const row = std.fmt.parseInt(u32, name[1..], 10) catch unreachable;
    return cell(row - 1, name[0] - 'A');
}

fn cell(row: usize, col: usize) t.Address {
    return .{ .sheet = .first, .cell = t.CellCoord.init(row, col) catch unreachable };
}

test "formulas of every kind follow their inputs from source text to result" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    try b.set("A1", "2");
    try b.set("A2", "3.5");
    try b.set("A3", "note");
    try b.set("B1", "=A1*A2+10%");
    try b.set("B2", "=SUM(A1:A9)");
    try b.set("B3", "=UPPER(A3)&\"-\"&A1");
    try b.set("B4", "=DATE(2026,A1,1)+27");
    try b.set("B5", "=VLOOKUP(2,A1:B3,2,FALSE)");
    try b.set("B6", "=MONTH(B4)");
    try b.expectNumber("B1", 7.1);
    try b.expectNumber("B2", 5.5);
    try b.expectText("B3", "NOTE-2");
    try expectEqual(t.Value{ .date = .{ .year = 2026, .month = 2, .day = 28 } }, try b.get("B4"));
    try b.expectNumber("B5", 7.1);
    try b.expectNumber("B6", 2);
    try expect(try b.get("Z99") == .blank);

    try b.set("A1", "4");
    try b.set("A3", "ß");
    try b.set("A9", "100");
    try b.expectNumber("B1", 14.1);
    try b.expectNumber("B2", 107.5);
    try b.expectText("B3", "ß-4");
    try b.expectNumber("B6", 4);
    try b.expectError("B5", .na);
}

test "undo and redo recalculate from the grid, whichever way the delta runs" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    var history: History = try .init(std.testing.allocator, 1 << 20);
    defer history.deinit();
    try b.set("A1", "1");
    try b.set("B1", "=A1+1");
    try b.expectNumber("B1", 2);
    const one = t.Range.init(.first, address("A1").cell, address("A1").cell);
    const changes = [_]t.EditDelta.Change{
        .{ .address = address("A1"), .before = try b.grid.read(address("A1")), .after = .{ .content = typed("5") } },
        .{ .address = address("B1"), .before = try b.grid.read(address("B1")), .after = .{ .content = typed("=A1*10") } },
    };
    try history.commit(&b.grid, .{ .changes = &changes, .selection_before = one, .selection_after = one });
    try b.engine.invalidate(&changes);
    try b.expectNumber("B1", 50);
    try b.engine.invalidate((try history.undo(&b.grid)).?.changes);
    try b.expectNumber("B1", 2);
    try b.engine.invalidate((try history.redo(&b.grid)).?.changes);
    try b.expectNumber("B1", 50);
}

const Watch = struct {
    engine: *Engine,
    at: t.Address,
    runs: usize = 0,
    seen: t.Value = .blank,

    fn run(self: *Watch) anyerror!void {
        self.runs += 1;
        self.seen = try self.engine.value(self.at);
    }
};

test "observers never see a mix of old and new inputs" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    try b.set("A1", "1");
    try b.set("A2", "10");
    try b.set("B1", "=A1+A2");
    try b.set("B2", "=A1-A2");
    // Zero for every consistent pair of inputs.
    try b.set("C1", "=B1+B2-2*A1");
    try b.set("C2", "=IF(C1=0,B1,\"torn\")");
    var same: Watch = .{ .engine = &b.engine, .at = address("C1") };
    var total: Watch = .{ .engine = &b.engine, .at = address("C2") };
    _ = try g.ImmediateEffect.new(b.owner, &same, Watch.run);
    _ = try g.ImmediateEffect.new(b.owner, &total, Watch.run);
    try expectEqual(1, same.runs);
    try expectEqual(t.Value{ .number = 11 }, total.seen);
    const before = [_]t.Cell{ try b.grid.read(address("A1")), try b.grid.read(address("A2")) };
    try b.apply(&.{
        .{ .address = address("A1"), .before = before[0], .after = .{ .content = typed("7") } },
        .{ .address = address("A2"), .before = before[1], .after = .{ .content = typed("30") } },
    });
    // Two edits, one update. The unchanged difference wakes nobody.
    try expectEqual(1, same.runs);
    try expectEqual(2, total.runs);
    try expectEqual(t.Value{ .number = 37 }, total.seen);
}

test "a change of format alone leaves results equal and dependents asleep" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    try b.set("A1", "1");
    try b.set("B1", "=A1+1");
    try b.set("C1", "=B1+1");
    var watch: Watch = .{ .engine = &b.engine, .at = address("C1") };
    _ = try g.ImmediateEffect.new(b.owner, &watch, Watch.run);
    for ([_][]const u8{ "A1", "B1" }) |name| {
        const before = try b.grid.read(address(name));
        var after = before;
        after.format.style.bold = true;
        try b.apply(&.{.{ .address = address(name), .before = before, .after = after }});
    }
    try expectEqual(1, watch.runs);
    try b.expectNumber("C1", 3);
}

test "an edit made of cells borrowed from the grid recalculates after their text is released" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    var history: History = try .init(std.testing.allocator, 1 << 20);
    defer history.deinit();
    const one = t.Range.init(.first, address("A1").cell, address("A2").cell);
    try b.set("A1", "ABC");
    try b.set("A2", "XYZ");
    try b.set("B1", "=A1&A2");
    try b.set("C1", "=1+1");
    try b.set("C2", "=2+2");
    try b.expectText("B1", "ABCXYZ");
    try b.expectNumber("C1", 2);
    try b.expectNumber("C2", 4);
    const names = [_][]const u8{ "A1", "A2", "C1", "C2" };
    const sources = [_][]const u8{ "A2", "A1", "C2", "C1" };
    var changes: [4]t.EditDelta.Change = undefined;
    // Two swaps of equal length. The grid frees every one of these slices.
    for (&changes, names, sources) |*change, name, source| change.* = .{
        .address = address(name),
        .before = try b.grid.read(address(name)),
        .after = try b.grid.read(address(source)),
    };
    try history.commit(&b.grid, .{ .changes = &changes, .selection_before = one, .selection_after = one });
    try b.engine.invalidate(&changes);
    try b.expectText("B1", "XYZABC");
    try b.expectNumber("C1", 4);
    try b.expectNumber("C2", 2);
    try b.engine.invalidate((try history.undo(&b.grid)).?.changes);
    try b.expectText("B1", "ABCXYZ");
    try b.expectNumber("C1", 2);
}

test "IF leaves errors and self-references in the other branch alone" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    try b.set("A1", "1");
    try b.set("A2", "=1/0");
    try b.set("B1", "=IF(A1=1,5,A2)");
    try b.set("B2", "=IF(A1=1,6,B2+B3)");
    try b.set("B3", "=B2+1");
    try b.expectNumber("B1", 5);
    try b.expectNumber("B2", 6);
    try b.expectNumber("B3", 7);
    try b.set("A1", "2");
    try b.expectError("B1", .div_zero);
    try b.expectMember("B2");
    try b.expectMember("B3");
    try b.set("A1", "1");
    try b.expectNumber("B2", 6);
    try b.expectNumber("B3", 7);
}

test "a cycle marks every member whatever function hides it, and heals when broken" {
    const hidden = [_][]const u8{
        "=IFERROR(A2,0)",    "=COUNT(A2)",                           "=COUNTA(A2:A3)",
        "=MATCH(1,A2:A3,0)", "=IFERROR(VLOOKUP(1,A2:B3,2,FALSE),9)", "=COUNTIF(A1:A3,1)",
        "=INDEX(A1:A3,2,1)", "=SUM(A1:A9)",                          "=SUMIF(A2:A2,\">0\")",
    };
    for (hidden) |source| {
        var b: Book = undefined;
        try b.init(std.testing.allocator);
        defer b.deinit();
        errdefer std.debug.print("in {s}\n", .{source});
        try b.set("A1", source);
        try b.set("A2", "=IFERROR(A3,1)");
        try b.set("A3", "=COUNT(A1)");
        try b.set("C1", "=COUNTA(A1:A3)"); // Reads the cycle from outside.
        try b.set("C2", "=IFERROR(A1,5)");
        try b.set("C3", "=2+2");
        try b.expectNumber("C1", 3);
        for ([_][]const u8{ "A3", "A1", "A2" }) |name| try b.expectMember(name);
        try b.expectError("C2", .cycle);
        try expectEqual(address("A1"), (try b.get("C2")).err.origin.?);
        try b.expectNumber("C3", 4);
        try b.set("A3", "1");
        try b.expectNumber("A2", 1);
        const healed = source[1] != 'S' and std.mem.indexOf(u8, source, "A1") == null;
        if (healed) try expect((try b.get("A1")) != .err) else if (source[1] == 'I') try b.expectNumber("A1", 1);
        if (std.mem.startsWith(u8, source, "=SUM(") or source[1] == 'C' and source[6] == 'I') try b.expectMember("A1");
    }
}

test "cycles of one, two and three cells, and one through another sheet" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    const second = try b.grid.addSheet();
    const Names = struct {
        fn find(context: *const anyopaque, name: []const u8) ?t.SheetId {
            const id: *const t.SheetId = @ptrCast(@alignCast(context));
            return if (std.mem.eql(u8, name, "Other sheet")) id.* else null;
        }
    };
    b.engine.useSheets(.{ .context = &second, .find = Names.find });

    try b.set("A1", "=IFERROR(A1,1)");
    try b.expectMember("A1");
    try b.set("A1", "=B1");
    try b.set("B1", "=A1");
    try b.expectMember("A1");
    try b.expectMember("B1");
    try b.set("B1", "=C1");
    try b.set("C1", "=A1+1");
    for ([_][]const u8{ "A1", "B1", "C1" }) |name| try b.expectMember(name);
    try b.set("C1", "4");
    try b.expectNumber("A1", 4);

    const far: t.Address = .{ .sheet = second, .cell = address("A1").cell };
    try b.set("C1", "='Other sheet'!A1*2");
    try b.put(far, typed("=8"));
    try b.expectNumber("A1", 16);
    try b.put(far, typed("=D1"));
    try b.set("D1", "=A1");
    try b.expectNumber("A1", 0); // D1 on the other sheet is a blank cell.
    try b.set("E1", "=missing!A1");
    try b.expectError("E1", .ref);
    // Two sheets that lead back to each other.
    b.engine.useSheets(.{ .context = &t.SheetId.first, .find = struct {
        fn find(context: *const anyopaque, _: []const u8) ?t.SheetId {
            const id: *const t.SheetId = @ptrCast(@alignCast(context));
            return id.*;
        }
    }.find });
    try b.put(far, typed("=COUNT(Back!A1)"));
    for ([_][]const u8{ "A1", "B1", "C1" }) |name| try b.expectMember(name);
    try expectEqual(far, (try b.engine.value(far)).err.origin.?);
    try b.put(far, .{ .literal = .{ .number = 3 } });
    try b.expectNumber("A1", 6);
}

test "errors travel to readers, name their origin and clear with the cause" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    try b.set("A2", "=1/A1");
    try b.set("A3", "=A2+1");
    try b.set("A4", "=IFERROR(A3,-1)");
    try b.expectError("A3", .div_zero);
    try expectEqual(address("A2"), (try b.get("A3")).err.origin.?);
    try b.expectNumber("A4", -1);
    try b.set("A1", "2");
    try b.expectNumber("A3", 1.5);
    try b.expectNumber("A4", 1.5);
    try b.set("A1", "");
    try b.expectError("A3", .div_zero);
}

test "a malformed formula is #VALUE! with a reason and recovers when corrected" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    try b.set("B1", "=A1");
    for ([_][]const u8{ "=", "=1+", "=SUM(A2", "=\"open", "=A9999999", "=2026-03-01", "=\xff" }) |source| {
        try b.set("A1", source);
        try b.expectError("A1", .value);
        try b.expectError("B1", .value);
        try expectEqual(address("A1"), (try b.get("B1")).err.origin.?);
        try expect(try b.engine.syntaxError(address("A1")) != null);
    }
    try b.set("A1", "=1+1");
    try b.expectNumber("B1", 2);
    try expectEqual(null, try b.engine.syntaxError(address("A1")));
}

test "text results stay readable until the next edit and are released after it" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    try b.set("A1", "abc");
    try b.set("B1", "=A1&\"-one\"");
    try b.set("B2", "=B1&\"-two\"");
    const first = try b.get("B1");
    const second = try b.get("B2");
    try std.testing.expectEqualStrings("abc-one", first.text);
    try std.testing.expectEqualStrings("abc-one-two", second.text);
    for ([_][]const u8{ "x", "longer text", "" }) |text| {
        try b.set("A1", text);
        _ = try b.get("B2");
    }
    try b.expectText("B2", "-one-two");
}

test "looking at blank cells leaves nothing behind and blanking a cell removes its nodes" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    const idle = b.rt.stats;
    for (0..5000) |i| try expect(try b.engine.value(cell(i * 100, i % 9)) == .blank);
    try expectEqual(idle.nodes, b.rt.stats.nodes);

    // A viewport that scrolls far keeps a bounded number of nodes.
    var most: usize = 0;
    for (0..20_000) |i| {
        var watch: Watch = .{ .engine = &b.engine, .at = cell(i * 50, 1) };
        const pane = try b.owner.child();
        defer pane.deinit();
        _ = try g.ImmediateEffect.new(pane, &watch, Watch.run);
        most = @max(most, b.rt.stats.nodes);
    }
    try expect(most < idle.nodes + 1100);

    // A formula over 100,000 blanks costs one node per 64 rows.
    const before = b.rt.stats;
    try b.set("C1", "=COUNTA(A1:A100000)");
    try b.expectNumber("C1", 0);
    try expect(b.rt.stats.nodes < before.nodes + 1600);
    try b.set("A77777", "here");
    try b.expectNumber("C1", 1);
    try b.set("A77777", "");
    try b.expectNumber("C1", 0);

    try b.set("D1", "=1");
    try b.expectNumber("D1", 1);
    const with_formula = b.rt.stats;
    try b.set("D1", "");
    try expect(try b.get("D1") == .blank);
    try expectEqual(with_formula.nodes - 1, b.rt.stats.nodes);
    try expectEqual(with_formula.owners - 1, b.rt.stats.owners);
}

test "one edit reaches a thousand dependents" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    try b.set("A1", "1");
    var source: [32]u8 = undefined;
    for (0..1000) |i| try b.put(cell(i, 1), .{ .formula = try std.fmt.bufPrint(&source, "=$A$1*{d}", .{i}) });
    try b.set("C1", "=SUM(B1:B1000)");
    try b.expectNumber("C1", 499_500);
    try b.set("A1", "3");
    for (0..1000) |i| try expectEqual(@as(f64, @floatFromInt(3 * i)), (try b.engine.value(cell(i, 1))).number);
    try b.expectNumber("C1", 3 * 499_500);
}

/// Loads a sheet the way opening a file does: in one edit.
fn fill(b: *Book, count: usize, col: usize, comptime source: fn (std.mem.Allocator, usize) anyerror!t.CellContent) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const changes = try arena.allocator().alloc(t.EditDelta.Change, count);
    for (changes, 0..) |*change, i| change.* = .{
        .address = cell(i, col),
        .before = .{},
        .after = .{ .content = try source(arena.allocator(), i) },
    };
    try b.apply(changes);
}

test "aggregates over fifty thousand rows follow a single edit" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    try fill(&b, 50_000, 0, struct {
        fn source(_: std.mem.Allocator, i: usize) !t.CellContent {
            return .{ .literal = .{ .number = @floatFromInt(i + 1) } };
        }
    }.source);
    try b.set("B1", "=SUM(A1:A50000)");
    try b.set("B2", "=AVERAGE(A1:A50000)");
    try b.set("B3", "=MAX(A1:A50000)");
    try b.expectNumber("B1", 1_250_025_000);
    try b.set("A25000", "0");
    try b.expectNumber("B1", 1_250_000_000);
    try b.expectNumber("B2", 25_000);
    try b.set("A50000", "x");
    try b.expectNumber("B3", 49_999);
}

const chain_length = 100_000;

test "a chain of 100,000 cells settles from its far end at any time" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    try fill(&b, chain_length, 0, struct {
        fn source(a: std.mem.Allocator, i: usize) !t.CellContent {
            if (i == 0) return .{ .literal = .{ .number = 1 } };
            return .{ .formula = try std.fmt.allocPrint(a, "=A{d}+1", .{i}) };
        }
    }.source);
    try b.expectNumber("A100000", chain_length); // Nothing has run yet.
    try b.set("A1", "11");
    try b.expectNumber("A100000", chain_length + 10);
    // Close it into one cycle and open it again.
    try b.set("A1", "=A100000");
    try b.expectMember("A100000");
    try b.expectMember("A1");
    try b.expectMember("A50000");
    try b.set("A1", "1");
    try b.expectNumber("A100000", chain_length);
}

test "a chain whose every cell reads a shared rate first settles after the rate changes" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    try b.set("B1", "1");
    try fill(&b, chain_length, 0, struct {
        fn source(a: std.mem.Allocator, i: usize) !t.CellContent {
            if (i == 0) return .{ .formula = "=$B$1" };
            return .{ .formula = try std.fmt.allocPrint(a, "=$B$1+A{d}", .{i}) };
        }
    }.source);
    var watch: Watch = .{ .engine = &b.engine, .at = address("A100000") };
    _ = try g.ImmediateEffect.new(b.owner, &watch, Watch.run);
    try expectEqual(t.Value{ .number = chain_length }, watch.seen);
    // Here the graph starts the pull, not Engine.value.
    try b.set("B1", "2");
    try expectEqual(t.Value{ .number = 2 * chain_length }, watch.seen);
    // A second long way round to the same cycle.
    try b.set("C1", "=A100000+A99999");
    try b.set("B1", "=C1");
    try expectEqual(t.ErrorCode.cycle, watch.seen.err.code);
    try b.expectMember("C1");
    try b.set("B1", "1");
    try b.expectNumber("C1", 2 * chain_length - 1);
}

test "a wide total over long rows, and a wide cycle, take time in proportion to their cells" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    const rows = 5_000;
    // Column A holds inputs. Each further column adds one to its left neighbor.
    for (1..12) |col| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const changes = try arena.allocator().alloc(t.EditDelta.Change, rows);
        for (changes, 0..) |*change, row| change.* = .{
            .address = cell(row, col),
            .before = .{},
            .after = .{ .content = .{ .formula = try std.fmt.allocPrint(arena.allocator(), "={c}{d}+1", .{ @as(u8, @intCast('A' + col - 1)), row + 1 }) } },
        };
        try b.apply(changes);
    }
    try b.set("M1", "=SUM(L1:L5000)");
    try b.expectNumber("M1", 11 * rows);
    try b.set("A1", "=M1");
    try b.expectMember("M1");
    try b.expectMember("L1");
    try b.expectNumber("L2", 11);
    try fill(&b, rows, 0, struct {
        fn source(_: std.mem.Allocator, _: usize) !t.CellContent {
            return .{ .formula = "=$M$1/2" };
        }
    }.source);
    for (0..rows) |row| try expectEqual(t.ErrorCode.cycle, (try b.engine.value(cell(row, 3))).err.code);
    try b.set("M1", "4");
    try b.expectNumber("L5000", 13);
}

/// Checks each shown value against its own formula and the values it reads.
/// Together with the cycle rule below this leaves one possible answer.
const Audit = struct {
    const rows = 4;
    const cols = 3;
    const cells = rows * cols;

    book: *Book,
    from: usize = 0,
    reads: [cells][cells]bool = @splat(@splat(false)),

    fn at(i: usize) t.Address {
        return cell(i / cols, i % cols);
    }

    fn read(data: *anyopaque, target: t.Address) anyerror!t.Value {
        const self: *Audit = @ptrCast(@alignCast(data));
        self.reads[self.from][target.cell.row * cols + target.cell.col] = true;
        return self.book.engine.value(target);
    }

    fn check(self: *Audit) !void {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var computed: [cells]?t.Value = @splat(null);
        for (0..cells) |i| {
            const content = (try self.book.grid.read(at(i))).content;
            if (content != .formula) continue;
            self.from = i;
            computed[i] = try eval.evaluate(.{ .arena = arena.allocator(), .current = at(i), .data = self, .read = read }, try parser.parse(arena.allocator(), content.formula));
        }
        var reaches = self.reads;
        for (0..cells) |via| for (0..cells) |a| for (0..cells) |z| {
            if (reaches[a][via] and reaches[via][z]) reaches[a][z] = true;
        };
        for (0..cells) |i| {
            const wanted: t.Value = if (reaches[i][i]) .{ .err = .{ .code = .cycle, .origin = at(i) } } else computed[i] orelse continue;
            const found = try self.book.engine.value(at(i));
            errdefer std.debug.print("{any}\n", .{at(i)});
            try expectEqual(wanted, found);
        }
    }
};

test "random edits always leave one consistent answer, with every cycle exact" {
    for (0..400) |seed| try randomEdits(seed);
}

fn randomEdits(seed: usize) !void {
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    errdefer std.debug.print("seed {d}\n", .{seed});
    // Effects make the graph start pulls in its own order.
    var watches: [Audit.cells]Watch = undefined;
    for (&watches, 0..) |*watch, i| {
        watch.* = .{ .engine = &b.engine, .at = Audit.at(i) };
        if (seed % 3 != 0 and random.boolean()) _ = try g.ImmediateEffect.new(b.owner, watch, Watch.run) else watch.runs = std.math.maxInt(usize);
    }
    for (0..40) |_| {
        var buffers: [3][64]u8 = undefined;
        var changes: [3]t.EditDelta.Change = undefined;
        const count = random.intRangeAtMost(usize, 1, 3);
        for (changes[0..count], buffers[0..count]) |*change, *buffer| {
            const at = Audit.at(random.uintLessThan(usize, Audit.cells));
            change.* = .{ .address = at, .before = .{}, .after = .{ .content = try randomInput(random, buffer) } };
        }
        try b.apply(changes[0..count]);
        // Not every edit is looked at, and never in a fixed order.
        for (0..random.uintLessThan(usize, 4)) |_| _ = try b.engine.value(Audit.at(random.uintLessThan(usize, Audit.cells)));
        if (random.uintLessThan(u8, 3) == 0) continue;
        var audit: Audit = .{ .book = &b };
        try audit.check();
        for (watches) |watch| if (watch.runs != std.math.maxInt(usize)) try expectEqual(try b.engine.value(watch.at), watch.seen);
    }
}

fn randomInput(random: std.Random, buffer: []u8) !t.CellContent {
    var names: [4][2]u8 = undefined;
    for (&names) |*name| name.* = .{ 'A' + random.uintLessThan(u8, Audit.cols), '1' + random.uintLessThan(u8, Audit.rows) };
    const a, const c, const d, const e = names;
    return .{ .formula = switch (random.uintLessThan(u8, 13)) {
        0 => return .{ .literal = .blank },
        1, 2, 3 => return .{ .literal = .{ .number = @floatFromInt(random.uintLessThan(u8, 3)) } },
        4, 5 => try std.fmt.bufPrint(buffer, "={s}+1", .{a}),
        6 => try std.fmt.bufPrint(buffer, "=IF({s}=1,{s},{s})", .{ a, c, d }),
        7 => try std.fmt.bufPrint(buffer, "=COUNT({s}:{s})", .{ a, c }),
        8 => try std.fmt.bufPrint(buffer, "=IFERROR({s},{s})", .{ a, c }),
        9 => try std.fmt.bufPrint(buffer, "=IF(COUNT({s},{s})=1,{s},{s})", .{ a, c, d, e }),
        10 => try std.fmt.bufPrint(buffer, "=INDEX(A1:C4,{s}+1,{s}+1)", .{ a, c }),
        11 => try std.fmt.bufPrint(buffer, "=MATCH(1,{s}:{c}{c},0)", .{ a, a[0], c[1] }),
        else => try std.fmt.bufPrint(buffer, "={s}*{s}", .{ a, c }),
    } };
}

test "running out of memory at any point leaks nothing and can be retried" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, everything, .{});
}

fn everything(gpa: std.mem.Allocator) !void {
    var b: Book = undefined;
    try b.init(gpa);
    defer b.deinit();
    try b.set("A1", "word");
    try b.set("A2", "=A1&A4");
    try b.set("A3", "=IFERROR(LEN(A2),1)+B1");
    try b.set("B1", "=IF(A4=1,A3,2)");
    try b.set("B2", "=COUNT(A3,B1)");
    try b.expectNumber("A3", 6);
    try b.set("A4", "1");
    try b.expectMember("A3");
    try b.expectNumber("B2", 0);
    try b.set("A4", "2");
    try b.expectNumber("A3", 7);
}

test "a failed recalculation succeeds on the next read" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var b: Book = undefined;
    try b.init(failing.allocator());
    defer b.deinit();
    try b.set("A2", "=A1&\"!\"");
    try b.set("A3", "=A2&A4");
    try b.set("A4", "=IF(A1=\"loop\",A3,1)");
    for ([_][]const u8{ "one", "loop", "two" }) |text| {
        try b.set("A1", text);
        for (0..200) |skip| {
            failing.fail_index = failing.alloc_index + skip;
            const found = b.get("A3");
            failing.fail_index = std.math.maxInt(usize);
            if (found) |_| break else |err| try expectEqual(error.OutOfMemory, err);
        } else return error.NeverRecovered;
        if (std.mem.eql(u8, text, "loop")) try b.expectMember("A3");
    }
    try b.expectText("A3", "two!1");
}

test "closing a calculation releases its worker scope and graph nodes" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    const before = b.rt.stats;
    {
        var engine = try Engine.init(b.owner, &b.worker, &b.grid);
        defer engine.deinit();
        try engine.invalidate(&.{});
        try expect(try engine.value(address("A1")) == .blank);
        // Close with a cycle, an unread edit and an unfinished job.
        try b.grid.apply(&.{
            .{ .address = address("A1"), .before = .{}, .after = .{ .content = typed("=A2") } },
            .{ .address = address("A2"), .before = .{}, .after = .{ .content = typed("=A1") } },
        });
        try expectEqual(t.ErrorCode.cycle, (try engine.value(address("A1"))).err.code);
        var never: usize = 0;
        try engine.jobs.start(u32, u32, 1, &never, Wait.work, Wait.done);
    }
    try expectEqual(before.owners, b.rt.stats.owners);
    try expectEqual(before.nodes, b.rt.stats.nodes);
}

const Wait = struct {
    fn work(control: g.Control, _: *const u32) anyerror!u32 {
        while (true) {
            try control.check();
            std.Thread.yield() catch {};
        }
    }

    fn echo(_: g.Control, input: *const u32) anyerror!u32 {
        return input.*;
    }

    fn done(count: *usize, result: anyerror!u32) anyerror!void {
        count.* += try result;
    }
};

test "a newer job replaces the running one, whose result never lands" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    var landed: usize = 0;
    const jobs = &b.engine.jobs;
    jobs.cancel();
    try jobs.start(u32, u32, 1, &landed, Wait.work, Wait.done);
    try jobs.start(u32, u32, 20, &landed, Wait.echo, Wait.done);
    while (landed == 0) {
        std.Thread.yield() catch {};
        b.worker.pump();
        try b.rt.executor.runUntilIdle();
    }
    try expectEqual(20, landed);
    jobs.cancel(); // Its token expired on delivery.
}

test "sheet qualifiers bind at entry and survive rename, name reuse and formula eviction" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    const old = try b.grid.addSheetNamed("Old");
    const input: t.Address = .{ .sheet = old, .cell = address("A1").cell };
    try b.put(input, typed("5"));
    try b.set("A1", "=Old!A1");
    try b.set("A2", "=SUM('Old'!A1:A2)+Old!A1");
    try b.set("A3", "=Absent!A1");
    try b.expectNumber("A1", 5);
    try b.grid.renameSheet(old, "New");
    const replacement = try b.grid.addSheetNamed("Old");
    try b.put(.{ .sheet = replacement, .cell = input.cell }, typed("99"));
    _ = try b.grid.addSheetNamed("Absent");
    try b.expectNumber("A1", 5);
    try b.expectNumber("A2", 10); // First read only after the rename.
    try b.expectError("A3", .ref);
    const at = address("A1");
    const before = try b.grid.read(at);
    var after = before;
    after.format.style.bold = true;
    try b.apply(&.{.{ .address = at, .before = before, .after = after }});
    try expect((try b.grid.read(at)).format.style.bold);
    try b.expectNumber("A1", 5);
    try b.put(input, typed("8"));
    try b.expectNumber("A1", 8);
    try b.expectNumber("A2", 16);
    try b.set("A1", "=Old!A1+1");
    try b.expectNumber("A1", 100);
    try b.set("A2", "=New!A1+Old!A1");
    try b.expectNumber("A2", 107);
}

test "a sparse million-row reduction tracks gaps, errors, cycles and boundary changes" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    const idle = b.rt.stats.nodes;
    try b.set("B1", "=SUM(A1:A1000000)");
    try b.set("B2", "=AVERAGE(A1000000:A1)");
    try b.set("B3", "=COUNT(A1:A1000000)");
    try b.expectNumber("B1", 0);
    try b.expectError("B2", .div_zero);
    try expectEqual(address("B2"), (try b.get("B2")).err.origin.?);
    try b.set("A1000000", "8");
    try b.expectNumber("B1", 8);
    try b.set("A1", "2");
    try b.expectNumber("B2", 5);
    try b.set("A500000", "=A1+3");
    try b.expectNumber("B1", 15);
    try b.expectNumber("B3", 3);
    try expect(b.rt.stats.nodes < idle + 32);
    try b.set("A1", "");
    try b.expectNumber("B1", 11);
    try b.set("A500000", "=B1");
    try b.expectMember("B1");
    try b.expectMember("A500000");
    try b.set("A500000", "=1/0");
    try b.expectError("B1", .div_zero);
    try expectEqual(address("A500000"), (try b.get("B1")).err.origin.?);
    try b.set("A1000000", "=1+");
    try expect(try b.engine.syntaxError(address("A1000000")) != null);
    try expectEqual(address("A500000"), (try b.get("B2")).err.origin.?);
    try b.set("A500000", "");
    try b.expectError("B1", .value);
    try b.set("A1000000", "");
    try b.expectNumber("B1", 0);
}

test "whole-sheet summaries track new cells, count nonblanks and keep numeric totals on errors" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    const all = t.Range.init(.first, cell(0, 0).cell, cell(999_999, 16_383).cell);
    const Observer = struct {
        engine: *Engine,
        range: t.Range,
        result: @import("engine.zig").RangeSummary = .{},

        fn run(self: *@This()) anyerror!void {
            self.result = try self.engine.rangeSummary(self.range);
        }
    };
    var watch: Observer = .{ .engine = &b.engine, .range = all };
    _ = try g.ImmediateEffect.new(b.owner, &watch, Observer.run);
    try expectEqual(null, watch.result.average);
    try b.set("A1", "2");
    try b.set("A999999", "=A1*3");
    try b.set("B1", "note");
    try b.put(cell(999_999, 16_383), typed("=1/0"));
    try b.apply(&.{.{ .address = address("B2"), .before = .{}, .after = .{ .format = .{ .style = .{ .italic = true } } } }});
    try expectEqual(4, watch.result.count);
    try expectEqual(2, watch.result.numeric_count);
    try expectEqual(8, watch.result.sum);
    try expectEqual(4, watch.result.average.?);
    try expect(watch.result.has_error);
    try b.set("A1", "3");
    try expectEqual(12, watch.result.sum);
    const column = try b.engine.rangeSummary(.init(.first, cell(0, 0).cell, cell(999_999, 0).cell));
    try expectEqual(2, column.count);
    try expect(!column.has_error);
    try expectEqual(6, column.average.?);
}

test "retyping repairs missing qualifiers without redirecting already bound names" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    const old = try b.grid.addSheetNamed("Old");
    try b.put(.{ .sheet = old, .cell = address("A1").cell }, typed("5"));
    const mixed = "=Old!A1+Budget!A1";
    try b.set("A1", mixed);
    try b.set("A2", "=Budget!A1");
    try b.expectError("A1", .ref);
    try b.expectError("A2", .ref);
    try b.grid.renameSheet(old, "New");
    _ = try b.grid.addSheetNamed("Old");
    const budget = try b.grid.addSheetNamed("Budget");
    try b.put(.{ .sheet = budget, .cell = address("A1").cell }, typed("7"));
    try b.set("A1", mixed);
    try b.set("A2", "=Budget!A1");
    try b.expectNumber("A1", 12);
    try b.expectNumber("A2", 7);
}

test "short sums including windows crossing a tile boundary ignore distant edits" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    try b.set("B1", "=SUM(A1:A10)");
    try b.set("B2", "=SUM(A70:A61)");
    try b.expectNumber("B1", 0);
    try b.expectNumber("B2", 0);
    // No trigger at all should publish for this edit. An equal result
    // alone would not distinguish a skipped run from a redundant one.
    const before = b.rt.push_id;
    try b.set("A1000", "9");
    try expectEqual(before, b.rt.push_id);
    try b.set("A10", "4");
    try b.set("A65", "7");
    try b.expectNumber("B1", 4);
    try b.expectNumber("B2", 7);
}

test "a 200-row sum ignores distant edits in its input column" {
    var b: Book = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    // Starting near the end of a tile makes this window span five tiles.
    try b.set("B1", "=SUM(A62:A261)");
    try b.expectNumber("B1", 0);

    const before = b.rt.push_id;
    try b.set("A1000", "9");
    try expectEqual(before, b.rt.push_id);
    try b.expectNumber("B1", 0);

    try b.set("A261", "7");
    try b.expectNumber("B1", 7);
}
