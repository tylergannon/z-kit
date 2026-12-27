//! Owns formula results and cycle verdicts from an edit until the next one.
//!
//! The Grid is the only copy of the inputs. The engine adds graph nodes around it:
//! - Ordinary reads track a tile trigger for 64 rows of one column, even
//!   for blank cells. Sparse reductions track tiles, a column, or the entire
//!   sheet so they can skip gaps without missing insertions.
//!   An edit reruns direct readers and equal results stop there.
//! - A formula is a memo, made when something first reads the cell. Replacing
//!   the input closes the memo. Its readers rerun because their tile changed.
//! - A group is a memo for cells caught in a cycle, described at `Analysis`.
//!
//! Computations never write a signal.
//!
//! Depth. The graph settles an established chain in a loop, but a formula that
//! never ran, or whose earlier input changed (`=$A$1+B1` when A1 changes),
//! pulls its precedent from inside its own run. That would use native stack
//! for the whole chain. Past `max_nested` formulas or `max_stack` bytes a run
//! gives up with error.Suspended, and the outermost run settles the formula
//! that gave up before it starts over. Any chain length works. Such a chain
//! runs most formulas about twice.
const std = @import("std");
const g = @import("reactive_graph");
const t = @import("../types.zig");
const ast = @import("../formula/ast.zig");
const parser = @import("../formula/parser.zig");
const Reducer = @import("../formula/reduce.zig").Reducer;
const eval = @import("../formula/eval.zig");
const model = @import("../model/grid.zig");
const Grid = model.Grid;
const Jobs = @import("jobs.zig").Jobs;

const Allocator = std.mem.Allocator;

const max_nested = 100;
const max_stack = 1536 * 1024;
/// The graph finds repeated reads in constant time only in its outer 32
/// levels. A formula that reads many others deeper down is moved up instead.
const wide_nested = 24;
const wide_reads = 256;

/// Gives the stable ID behind a sheet name as spelled in a formula.
pub const SheetNames = struct {
    context: *const anyopaque,
    find: *const fn (*const anyopaque, []const u8) ?t.SheetId,
};

pub const Engine = struct {
    jobs: Jobs,
    /// Pinned, because every formula points at it.
    state: *State,

    pub fn init(owner: g.Owner, worker: *g.Worker, grid: *const Grid) !Engine {
        var jobs = try Jobs.init(owner, worker);
        errdefer jobs.deinit();
        const scope = try owner.child();
        errdefer scope.deinit();
        const state = try owner.rt.allocator.create(State);
        state.* = .{ .rt = owner.rt, .gpa = owner.rt.allocator, .scope = scope, .grid = grid };
        return .{ .jobs = jobs, .state = state };
    }

    pub fn deinit(self: *Engine) void {
        self.jobs.deinit();
        self.state.deinit();
    }

    /// Tracks the cell when called from an effect or memo. Text stays valid
    /// until the next edit of the Grid or call to `invalidate`.
    pub fn value(self: *const Engine, at: t.Address) !t.Value {
        return switch (try self.state.lookup(at, null)) {
            .value => |literal| literal,
            .formula => |formula| (try formula.result(self.state.rt.isTracking())).value,
        };
    }

    /// Count every nonblank result. As in the status bar, only numbers
    /// contribute to sum and average. Errors flag the selection without
    /// hiding the other values. Tracks insertions even in an empty range.
    pub fn rangeSummary(self: *const Engine, range: t.Range) !RangeSummary {
        var summary: Summary = .{ .engine = self, .reducer = try .init(.SUM, .simd) };
        try self.state.trackRange(range);
        try self.state.grid.forEachInRange(range, &summary, Summary.add);
        const total = summary.reducer.finish();
        if (total == .err) summary.result.has_error = true else {
            summary.result.sum = total.number;
            if (summary.result.numeric_count != 0)
                summary.result.average = total.number / @as(f64, @floatFromInt(summary.result.numeric_count));
        }
        return summary.result;
    }

    /// Why the formula in this cell could not be read, or null. Such a cell
    /// shows #VALUE!. Tracks like `value`.
    pub fn syntaxError(self: *const Engine, at: t.Address) !?anyerror {
        return switch (try self.state.lookup(at, null)) {
            .value => null,
            .formula => |formula| formula.syntax_error,
        };
    }

    /// Call right after the Grid has changed, for an edit, undo or redo alike.
    /// Uses the addresses only. Current contents come from the Grid, so either
    /// direction of a delta works, and its cells may borrow text that the edit
    /// has already released. Allocates nothing. An error comes from an immediate effect that
    /// reacted to the edit. The edit itself always takes hold.
    pub fn invalidate(self: *Engine, changes: []const t.EditDelta.Change) !void {
        if (self.state.pull_base != null) return error.Recalculating;
        if (changes.len == 0) return;
        try self.state.rt.batch(Edit{ .state = self.state, .changes = changes }, Edit.publish);
    }

    /// Optional legacy alias provider for names outside the Grid's namespace.
    /// Workbook names always use the IDs recorded by Grid.apply.
    pub fn useSheets(self: *Engine, names: SheetNames) void {
        self.state.names = names;
    }
};

pub const RangeSummary = struct {
    sum: f64 = 0,
    average: ?f64 = null,
    count: u64 = 0,
    numeric_count: u64 = 0,
    has_error: bool = false,
};

const Summary = struct {
    engine: *const Engine,
    reducer: Reducer,
    result: RangeSummary = .{},

    fn add(self: *Summary, at: t.Address, cell: t.Cell) !void {
        const value = switch (cell.content) {
            .literal => |literal| literal,
            .formula => try self.engine.value(at),
        };
        if (value != .blank) self.result.count += 1;
        switch (value) {
            .number => |number| {
                if (!std.math.isFinite(number)) {
                    self.result.has_error = true;
                    return;
                }
                self.result.numeric_count += 1;
                self.reducer.add(value);
            },
            .err => self.result.has_error = true,
            else => {},
        }
    }
};

const Edit = struct {
    state: *State,
    changes: []const t.EditDelta.Change,

    fn publish(self: Edit) anyerror!void {
        var touched: ?*Tile = null;
        for (self.changes) |change| {
            const place = Place.of(change.address);
            const at = change.address;
            for ([_]u64{ place.tile, rangeKey(at.sheet, at.cell.col), rangeKey(at.sheet, null) }) |key| {
                const tile = self.state.tiles.get(key) orelse continue;
                if (key == place.tile) tile.remove(place.slot, self.state.gpa);
                if (tile.touched) continue;
                tile.touched = true;
                tile.next = touched;
                touched = tile;
            }
        }
        var failure: anyerror!void = {};
        while (touched) |tile| {
            touched = tile.next;
            tile.touched = false;
            tile.next = null;
            tile.trigger.notify() catch |err| {
                failure = err;
            };
        }
        return failure;
    }
};

const Place = struct {
    tile: u64,
    slot: u6,

    fn of(at: t.Address) Place {
        const sheet: u64 = @backingInt(at.sheet);
        return .{
            .tile = sheet << 32 | @as(u64, at.cell.col) << 16 | at.cell.row >> 6,
            .slot = @truncate(at.cell.row),
        };
    }
};

// Row block 0xffff is outside the address space. One trigger covers
// insertions in skipped blocks, even when a column or sheet is empty.
fn rangeKey(sheet: t.SheetId, col: ?u16) u64 {
    return @as(u64, @backingInt(sheet)) << 32 | @as(u64, col orelse 0xffff) << 16 | 0xffff;
}

const TrackedTile = struct { key: u64, tile: *Tile };

const Tile = struct {
    trigger: g.ArcTrigger,
    formulas: ?*[64]?*Formula = null,
    count: u7 = 0,
    touched: bool = false,
    next: ?*Tile = null,

    fn at(self: *const Tile, slot: u6) ?*Formula {
        return if (self.formulas) |formulas| formulas[slot] else null;
    }

    fn remove(self: *Tile, slot: u6, gpa: Allocator) void {
        const formula = self.at(slot) orelse return;
        const formulas = self.formulas.?;
        formulas[slot] = null;
        self.count -= 1;
        if (self.count == 0) {
            gpa.destroy(formulas);
            self.formulas = null;
        }
        formula.destroy();
    }

    /// The caller has released the trigger.
    fn destroy(self: *Tile, gpa: Allocator) void {
        if (self.formulas != null) for (0..64) |slot| self.remove(@intCast(slot), gpa);
        gpa.destroy(self);
    }
};

const Entry = union(enum) { value: t.Value, formula: *Formula };

const State = struct {
    rt: *g.Runtime,
    gpa: Allocator,
    scope: g.Owner,
    grid: *const Grid,
    names: ?SheetNames = null,
    tiles: std.AutoHashMapUnmanaged(u64, *Tile) = .empty,
    sweep_at: usize = 1024,

    // Bookkeeping of the pull in progress. No result outlives it here.
    /// Where the outermost run, or the analysis inside it, began.
    pull_base: ?Base = null,
    suspended: ?*Formula = null,
    launching: ?*Analysis = null,
    analysis: ?*Analysis = null,

    const Base = struct { frame: usize, depth: usize };

    fn deinit(self: *State) void {
        const gpa = self.gpa;
        // Triggers first. Unsubscribing each formula from a shared input
        // would search its list of readers every time.
        var triggers = self.tiles.valueIterator();
        while (triggers.next()) |tile| tile.*.trigger.deinit();
        var tiles = self.tiles.valueIterator();
        while (tiles.next()) |tile| tile.*.destroy(gpa);
        self.tiles.deinit(gpa);
        self.scope.deinit();
        gpa.destroy(self);
    }

    fn trackRange(self: *State, range: t.Range) !void {
        if (!self.rt.isTracking()) return;
        const key = rangeKey(range.sheet, if (range.first.col == range.last.col) range.first.col else null);
        try self.trackTile(key);
    }

    fn trackTile(self: *State, key: u64) !void {
        const tile = self.tiles.get(key) orelse try self.addTile(key);
        try tile.trigger.track();
    }

    /// Only cache after track succeeds. The staged subscription prevents
    /// sweep from freeing this tile even during a nested formula pull.
    fn lookup(self: *State, at: t.Address, last: ?*?TrackedTile) !Entry {
        _ = try t.CellCoord.init(at.cell.row, at.cell.col);
        const place = Place.of(at);
        const found = blk: {
            if (last) |cache| if (cache.*) |hit| {
                if (hit.key == place.tile) break :blk hit.tile;
            };
            const existing = self.tiles.get(place.tile);
            if (!self.rt.isTracking()) break :blk existing;
            const tracked = existing orelse try self.addTile(place.tile);
            try tracked.trigger.track();
            if (last) |cache| cache.* = .{ .key = place.tile, .tile = tracked };
            break :blk tracked;
        };
        if (found) |tile| if (tile.at(place.slot)) |formula| return .{ .formula = formula };
        const source = switch ((try self.grid.read(at)).content) {
            .literal => |literal| return .{ .value = literal },
            .formula => |source| source,
        };
        const tile = found orelse try self.addTile(place.tile);
        if (tile.formulas == null) {
            const formulas = try self.gpa.create([64]?*Formula);
            formulas.* = @splat(null);
            tile.formulas = formulas;
        }
        const formula = Formula.create(self, at, source) catch |err| {
            if (tile.count == 0) {
                self.gpa.destroy(tile.formulas.?);
                tile.formulas = null;
            }
            return err;
        };
        tile.formulas.?[place.slot] = formula;
        tile.count += 1;
        return .{ .formula = formula };
    }

    fn addTile(self: *State, key: u64) !*Tile {
        if (self.tiles.count() >= self.sweep_at) self.sweep();
        try self.tiles.ensureUnusedCapacity(self.gpa, 1);
        const tile = try self.gpa.create(Tile);
        errdefer self.gpa.destroy(tile);
        tile.* = .{ .trigger = try .new(self.rt) };
        self.tiles.putAssumeCapacity(key, tile);
        return tile;
    }

    /// Scrolling and closed ranges leave tiles nobody watches. Waiting for
    /// the count to double keeps the cost of looking for them constant per tile.
    fn sweep(self: *State) void {
        var it = self.tiles.iterator();
        while (it.next()) |entry| {
            const tile = entry.value_ptr.*;
            if (tile.count != 0 or tile.trigger.hasLiveSubscribers()) continue;
            tile.trigger.deinit();
            self.gpa.destroy(tile);
            self.tiles.removeByPtr(entry.key_ptr);
        }
        self.sweep_at = @max(1024, 2 * self.tiles.count());
    }

    fn exhausted(self: *const State) bool {
        const base = self.pull_base.?;
        const frame = @frameAddress();
        const used = @max(frame, base.frame) - @min(frame, base.frame);
        return used > max_stack or self.rt.tracking_depth > base.depth + max_nested;
    }

    fn here(self: *const State) Base {
        return .{ .frame = @frameAddress(), .depth = self.rt.tracking_depth };
    }
};

/// The memo compares serials only. Its previous text may already be released.
const Result = struct {
    value: t.Value = .blank,
    serial: u64 = 0,

    fn same(a: Result, b: Result) bool {
        return a.serial == b.serial;
    }
};

const Formula = struct {
    state: *State,
    at: t.Address,
    syntax: std.heap.ArenaAllocator,
    expr: ?*const ast.Expr = null,
    syntax_error: ?anyerror = null,
    memo: g.Memo(Result),
    /// Owns its text. The memo's value is a copy of this.
    last: Result = .{},
    /// Set when an analysis finds this cell in a cycle. Holds while the group is true.
    group: ?Group = null,
    /// Counts the times `group` was set, to notice a verdict that arrives during a run.
    verdicts: u64 = 0,
    /// The group the last result rests on. A source that expires is skipped,
    /// not reported as changed, so it has to live until the next result.
    basis: ?Group = null,
    /// Some formula on the outermost run's list waits for this one.
    waiting: bool = false,

    fn create(state: *State, at: t.Address, source: []const u8) !*Formula {
        const self = try state.gpa.create(Formula);
        errdefer state.gpa.destroy(self);
        self.* = .{ .state = state, .at = at, .syntax = .init(state.gpa), .memo = undefined };
        errdefer self.syntax.deinit();
        if (parser.parse(self.syntax.allocator(), source)) |expr| {
            // The parser allocated these nodes in our arena just now.
            if (std.mem.indexOfScalar(u8, source, '!') != null) {
                var bindings: Binder = .{ .ids = state.grid.sheetBindings(at), .aliases = state.names };
                try model.visitNames(@constCast(expr), &bindings, Binder.bind);
            }
            self.expr = expr;
        } else |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            self.syntax_error = err;
        }
        self.memo = try .newWithCompare(state.scope, self, compute, Result.same);
        return self;
    }

    fn destroy(self: *Formula) void {
        const gpa = self.state.gpa;
        self.memo.deinit();
        if (self.group) |group| group.deinit();
        if (self.basis) |basis| basis.deinit();
        if (self.last.value == .text) gpa.free(self.last.value.text);
        self.syntax.deinit();
        gpa.destroy(self);
    }

    fn result(self: *Formula, tracked: bool) anyerror!Result {
        return if (tracked) self.memo.get() else self.memo.getUntracked();
    }

    fn compute(self: *Formula) anyerror!Result {
        const state = self.state;
        if (state.pull_base == null) return self.computeOutermost();
        const failure: anyerror = if (self.waiting)
            // Something this formula waits for needs it in turn.
            error.ReactiveCycle
        else if (state.exhausted()) failure: {
            state.suspended = self;
            break :failure error.Suspended;
        } else if (self.run()) |res| return res else |err| err;
        const analysis = state.analysis orelse return failure;
        switch (failure) {
            error.ReactiveCycle, error.Unsettled, error.Suspended => {
                (try analysis.visit(self)).unsettled = true;
                return error.Unsettled;
            },
            else => return failure,
        }
    }

    fn computeOutermost(self: *Formula) anyerror!Result {
        const state = self.state;
        state.pull_base = state.here();
        defer state.pull_base = null;
        // Each formula here waits for the next one.
        var list: std.ArrayList(*Formula) = .empty;
        defer {
            for (list.items) |formula| formula.waiting = false;
            list.deinit(state.gpa);
        }
        while (true) {
            const next = list.getLastOrNull();
            if (next) |formula| formula.waiting = false;
            const outcome: anyerror!Result = if (next) |formula| formula.result(false) else self.run();
            if (outcome) |res| {
                if (next == null) return res;
                _ = list.pop();
            } else |err| {
                if (err != error.Suspended) return err;
                if (next) |formula| formula.waiting = true;
                const formula = state.suspended.?;
                std.debug.assert(formula != self);
                if (formula.waiting) continue; // Gave up again before it got to run.
                try list.append(state.gpa, formula);
                formula.waiting = true;
            }
        }
    }

    fn run(self: *Formula) anyerror!Result {
        var arena = std.heap.ArenaAllocator.init(self.state.gpa);
        defer arena.deinit();
        while (true) {
            if (try self.inCycle()) return self.publish(cycleAt(self.at), self.group);
            var reader: Reader = .{ .formula = self, .arena = arena.allocator(), .verdicts = self.verdicts };
            defer if (reader.analyzed) |found| found.group.deinit();
            const value = self.evaluate(arena.allocator(), &reader, Reader.read) catch |err| {
                if (err != error.Analyzed) return err;
                if (self.verdicts != reader.verdicts) continue;
                // Outside every cycle, but it met one of the cells being
                // settled. The analysis has worked out the value.
                const found = reader.analyzed.?;
                return self.publishOutside(found.value, found.group);
            };
            return self.publishOutside(value, null);
        }
    }

    /// The run has shown that an earlier verdict no longer applies.
    fn publishOutside(self: *Formula, value: t.Value, basis: ?Group) !Result {
        const res = try self.publish(value, basis);
        if (self.group) |group| group.deinit();
        self.group = null;
        return res;
    }

    /// Tracks the group, which stands for everything the verdict rests on.
    fn inCycle(self: *Formula) !bool {
        while (self.group) |current| {
            const verdicts = self.verdicts;
            const group = current.clone();
            defer group.deinit();
            const holds = group.get() catch |err| switch (err) {
                // One of its inputs is asking. Find out anew, but keep the
                // verdict: if that run fails, it may still turn out to hold.
                error.ReactiveCycle => null,
                else => return err,
            };
            // Settling the group may have brought a newer verdict.
            if (self.verdicts != verdicts) continue;
            if (holds orelse return false) return true;
            current.deinit();
            self.group = null;
        }
        return false;
    }

    fn evaluate(self: *Formula, arena: Allocator, data: *anyopaque, read: *const fn (*anyopaque, t.Address) anyerror!t.Value) anyerror!t.Value {
        const failed: t.Value = .{ .err = .{ .code = .value, .origin = self.at } };
        const expr = self.expr orelse return failed;
        if (expr.* == .call) {
            if (try ColumnFold.run(self, expr, data, read)) |value| return value;
        }
        return eval.evaluate(.{ .arena = arena, .current = self.at, .data = data, .read = read }, expr) catch |err| switch (err) {
            error.Unsupported, error.FormulaTooDeep => failed,
            else => err,
        };
    }

    /// An equal value keeps the serial, so readers do not rerun. A cycle always
    /// counts as new: a reader may have joined it while seeing the same error.
    fn publish(self: *Formula, value: t.Value, basis: ?Group) !Result {
        const cyclic = value == .err and value.err.code == .cycle;
        if (self.last.serial == 0 or cyclic or !sameValue(self.last.value, value)) {
            const owned: t.Value = if (value == .text) .{ .text = try self.state.gpa.dupe(u8, value.text) } else value;
            if (self.last.value == .text) self.state.gpa.free(self.last.value.text);
            self.last = .{ .value = owned, .serial = self.last.serial + 1 };
        }
        const previous = self.basis;
        self.basis = if (basis) |group| group.clone() else null;
        if (previous) |group| group.deinit();
        return self.last;
    }
};

/// A direct one-column reduction has the same read order with absent blanks
/// omitted. Tile or column triggers cover literal edits and gap insertions.
/// Formula inputs still go through the ordinary reader or cycle walk.
/// Other functions need the original shape and stay with eval.evaluate.
const ColumnFold = struct {
    /// Up to 2,048 rows. Sliding sums of 500 and 1,000 rows then rerun only
    /// for edits near them.
    const max_local_tiles = 32;

    reducer: Reducer,
    data: *anyopaque,
    read: *const fn (*anyopaque, t.Address) anyerror!t.Value,

    fn run(formula: *Formula, expr: *const ast.Expr, data: *anyopaque, read: @FieldType(ColumnFold, "read")) anyerror!?t.Value {
        const call = expr.call;
        if (call.args.len != 1 or call.args[0].* != .range) return null;
        const refs = call.args[0].range;
        if (refs.first.cell.col != refs.last.cell.col) return null;
        const sheet = switch (refs.first.sheet) {
            .local => formula.at.sheet,
            .bound => |id| id,
            else => return null,
        };
        const state = formula.state;
        if (state.grid.sheetName(sheet) == null) return null;
        const range = t.Range.init(sheet, refs.first.cell, refs.last.cell);
        const first_tile = Place.of(.{ .sheet = sheet, .cell = range.first }).tile;
        const last_tile = Place.of(.{ .sheet = sheet, .cell = range.last }).tile;
        const tile_count: usize = @intCast(last_tile - first_tile + 1);
        if (tile_count <= 2) return null;
        var fold: ColumnFold = .{ .reducer = Reducer.init(call.function, .simd) catch return null, .data = data, .read = read };
        // Sliding ranges can skip blanks while keeping edits local. A long
        // range uses one column trigger to bound the number of subscriptions.
        if (tile_count > max_local_tiles) {
            try state.trackRange(range);
        } else if (state.rt.isTracking()) {
            for (0..tile_count) |offset| try state.trackTile(first_tile + offset);
        }
        try state.grid.forEachInRange(range, &fold, add);
        var result = fold.reducer.finish();
        if (result == .err and result.err.origin == null) result.err.origin = formula.at;
        return result;
    }

    fn add(self: *ColumnFold, at: t.Address, cell: t.Cell) anyerror!void {
        var value = switch (cell.content) {
            .literal => |literal| literal,
            .formula => try self.read(self.data, at),
        };
        if (value == .number and !std.math.isFinite(value.number)) value = .{ .err = .{ .code = .num } };
        if (value == .err and value.err.origin == null) value.err.origin = at;
        self.reducer.add(value);
    }
};

/// Resolves the references of one ordinary run through the graph.
const Reader = struct {
    formula: *Formula,
    arena: Allocator,
    verdicts: u64,
    tile: ?TrackedTile = null,
    formulas_read: usize = 0,
    analyzed: ?Analysis.Finding = null,

    fn read(data: *anyopaque, at: t.Address) anyerror!t.Value {
        const self: *Reader = @ptrCast(@alignCast(data));
        const state = self.formula.state;
        const target = switch (try reference(state, at, &self.tile)) {
            .value => |value| return value,
            .formula => |formula| formula,
        };
        self.formulas_read += 1;
        if (self.formulas_read == wide_reads and state.rt.tracking_depth > state.pull_base.?.depth + wide_nested) {
            state.suspended = self.formula;
            return error.Suspended;
        }
        const res = target.result(true) catch |err| {
            if (err != error.ReactiveCycle or state.analysis != null) return err;
            // The target waits for this formula. That is almost always a cycle.
            self.analyzed = try Analysis.launch(self.formula, self.arena);
            return error.Analyzed;
        };
        // The cycle was found further down and includes this formula.
        if (self.formula.verdicts != self.verdicts) return error.Analyzed;
        return res.value;
    }
};

/// True while the cells found by one analysis still form the same cycles.
/// Its sources are all inputs of those cells from outside the cycle.
const Group = g.ArcMemo(bool);

/// Decides which cells are in a cycle. Works on formulas directly, because
/// the graph refuses to pull a memo that is already being pulled.
///
/// This is Tarjan's strongly connected components over the references each
/// formula actually reads, found by evaluating it. A read of a cell on the
/// current path, or of one already known to lead back there, gives #CYCLE!.
/// Both kinds are certain to be members, so what a formula goes on to read,
/// as after `COUNT` or in a branch of `IF`, does not depend on where the
/// analysis began.
///
/// It runs inside a new Group memo. All tiles and settled formulas it reads
/// become sources of the group, and each member then depends on the group
/// alone. No member subscribes to another one that waits for it, so the graph
/// itself stays free of cycles. When any source changes, the group turns
/// false for good and its members run afresh.
const Analysis = struct {
    state: *State,
    start: *Formula,
    arena: Allocator,
    visits: std.AutoHashMapUnmanaged(*Formula, *Visit) = .empty,
    /// Formulas being evaluated. Each one waits for the next.
    path: std.ArrayList(*Formula) = .empty,
    /// Discovered formulas whose component is not complete.
    open: std.ArrayList(*Visit) = .empty,
    members: std.ArrayList(*Formula) = .empty,
    order: u32 = 0,

    const Visit = struct {
        formula: *Formula,
        /// A pull of this formula has failed. Do not try again.
        unsettled: bool = false,
        index: u32 = 0, // 0 until discovered
        low: u32 = 0,
        reads_itself: bool = false,
        reads_member: bool = false,
        is_open: bool = false,
        value: t.Value = .blank,
        /// See `Walk.settled`.
        streak: u5 = 0,
        skip: u32 = 0,
    };

    /// The value of the formula that asked, and the group it now tracks.
    const Finding = struct { value: t.Value, group: Group };

    /// The caller releases the group. Text is in `arena`.
    fn launch(start: *Formula, arena: Allocator) anyerror!Finding {
        const state = start.state;
        var scratch = std.heap.ArenaAllocator.init(state.gpa);
        defer scratch.deinit();
        var self: Analysis = .{ .state = state, .start = start, .arena = scratch.allocator() };
        state.launching = &self;
        defer state.launching = null;
        const group = try Group.new(state.rt, state, judge);
        errdefer group.deinit();
        _ = try group.get();
        var value = self.visits.get(start).?.value;
        if (value == .text) value.text = try arena.dupe(u8, value.text);
        for (self.members.items) |member| {
            if (member.group) |old| old.deinit();
            member.group = group.clone();
            member.verdicts += 1;
        }
        return .{ .value = value, .group = group };
    }

    fn judge(state: *State) anyerror!bool {
        const self = state.launching orelse return false;
        state.launching = null;
        const base = state.pull_base;
        state.pull_base = state.here();
        state.analysis = self;
        defer {
            state.analysis = null;
            state.pull_base = base;
        }
        _ = try self.discover(self.start);
        // Out of stack, evaluation resumes from the end of the path. What it
        // completed is kept. Formulas it had to leave start over.
        while (self.path.getLastOrNull()) |formula| {
            self.settle(formula) catch |err| if (err != error.PathTooDeep) return err;
        }
        return true;
    }

    fn visit(self: *Analysis, formula: *Formula) !*Visit {
        const slot = try self.visits.getOrPut(self.arena, formula);
        if (!slot.found_existing) {
            errdefer _ = self.visits.remove(formula);
            slot.value_ptr.* = try self.arena.create(Visit);
            slot.value_ptr.*.* = .{ .formula = formula };
        }
        return slot.value_ptr.*;
    }

    fn discover(self: *Analysis, formula: *Formula) !*Visit {
        const found = try self.visit(formula);
        try self.path.ensureUnusedCapacity(self.arena, 1);
        try self.open.append(self.arena, found);
        self.path.appendAssumeCapacity(formula);
        self.order += 1;
        found.index = self.order;
        found.low = self.order;
        found.is_open = true;
        return found;
    }

    /// Evaluates the last formula on the path and takes it off.
    fn settle(self: *Analysis, formula: *Formula) anyerror!void {
        const found = try self.visit(formula);
        var walk: Walk = .{ .analysis = self, .formula = formula, .visit = found };
        found.value = try formula.evaluate(self.arena, &walk, Walk.read);
        std.debug.assert(self.path.pop().? == formula);
        if (found.low != found.index) return;
        const first = std.mem.lastIndexOfScalar(*Visit, self.open.items, found).?;
        const component = self.open.items[first..];
        self.open.items.len = first;
        const cyclic = found.reads_itself or component.len > 1;
        // A settled member of a cycle hides the way back from its neighbors
        // here. Those in the same cycle still have the verdict it rests on,
        // and must keep it: a newer one could lapse while the member stays.
        var reads_member = false;
        for (component) |entry| {
            entry.is_open = false;
            if (entry.reads_member) reads_member = true;
        }
        for (component) |entry| {
            const member = entry.formula;
            const known = reads_member and member.inCycle() catch |err| switch (err) {
                error.Unsettled => false,
                else => return err,
            };
            if (cyclic or known) entry.value = cycleAt(member.at);
            if (cyclic and !known) try self.members.append(self.arena, member);
        }
    }

    /// Resolves the references of one formula on the path.
    const Walk = struct {
        analysis: *Analysis,
        formula: *Formula,
        visit: *Visit,
        tile: ?TrackedTile = null,

        fn read(data: *anyopaque, at: t.Address) anyerror!t.Value {
            const self: *Walk = @ptrCast(@alignCast(data));
            const analysis = self.analysis;
            const target = switch (try reference(analysis.state, at, &self.tile)) {
                .value => |value| return value,
                .formula => |formula| formula,
            };
            const found = try analysis.visit(target);
            if (found.index == 0) {
                if (try self.settled(target, found)) |value| return self.closed(target, value);
                _ = try analysis.discover(target);
                if (analysis.state.exhausted()) return error.PathTooDeep;
                try analysis.settle(target);
            }
            if (!found.is_open) return self.closed(target, found.value);
            self.visit.low = @min(self.visit.low, found.low);
            if (target == self.formula) self.visit.reads_itself = true;
            return cycleAt(target.at);
        }

        fn closed(self: *Walk, target: *Formula, value: t.Value) t.Value {
            if (std.meta.eql(value, cycleAt(target.at))) self.visit.reads_member = true;
            return value;
        }

        /// The value from the graph, or null if the target must be evaluated here.
        ///
        /// A pull can fail far below its target, after walking a long chain
        /// that is only waiting to be checked. Trying again at every step
        /// down that chain would take quadratic time. After each such failure
        /// the walk evaluates twice as many steps before it tries again.
        /// Evaluating a settled formula here is needless but gives the same value.
        fn settled(self: *Walk, target: *Formula, found: *Visit) !?t.Value {
            found.streak = self.visit.streak;
            if (found.unsettled) return null;
            if (self.visit.skip > 0) {
                found.skip = self.visit.skip - 1;
                return null;
            }
            const res = target.result(true) catch |err| switch (err) {
                error.ReactiveCycle => return null, // Failed at once.
                error.Unsettled => {
                    if (!found.unsettled) {
                        found.streak +|= 1;
                        found.skip = (@as(u32, 1) << found.streak) - 1;
                    }
                    return null;
                },
                else => return err,
            };
            return res.value;
        }
    };
};

/// A reference outside the workbook is an error value, not a failed run.
fn reference(state: *State, at: t.Address, last: *?TrackedTile) anyerror!Entry {
    return state.lookup(at, last) catch |err| switch (@as(anyerror, err)) {
        error.UnknownSheet, error.OutOfBounds => .{ .value = .{ .err = .{ .code = .ref } } },
        else => err,
    };
}

fn cycleAt(at: t.Address) t.Value {
    return .{ .err = .{ .code = .cycle, .origin = at } };
}

const Binder = struct {
    ids: []const t.SheetId,
    aliases: ?SheetNames,

    fn bind(self: *Binder, sheet: *ast.Sheet) !void {
        const id = self.ids[0];
        self.ids = self.ids[1..];
        const target = if (@backingInt(id) != 0) id else if (self.aliases) |names| names.find(names.context, sheet.named) else null;
        sheet.* = if (target) |resolved| .{ .bound = resolved } else .deleted;
    }
};

fn sameValue(a: t.Value, b: t.Value) bool {
    if (a == .text) return b == .text and std.mem.eql(u8, a.text, b.text);
    return std.meta.eql(a, b);
}
