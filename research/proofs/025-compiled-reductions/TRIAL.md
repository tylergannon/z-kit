# Q025 · Can plain Zig produce the fast graph?

Freeze the cases and tests before either implementation. Keep the application
source valid as standalone Zig. No feedback to implementers from unseen inputs
until both submissions are frozen. No changes to earlier proofs.

## Interface

Each strategy owns driver.zig and runtime.zig in its own directory.
A native Zig executable driver.zig takes two positional paths (input, output).
It parses a file and emits Zig. The output imports "plain" (the unchanged
input module, source of the row type) and "runtime" (your generic support
module, which can also import "plain"). Each file defines named public
structs, exactly one pub fn reduction taking []const T and returning usize,
zero or more private helpers and public void mutations. Recognize the shape
from syntax. No special names, field lists, source fingerprints, per-case
runtime paths or hidden hand-written maintenance. No copying known benchmark
outputs. Generate instrumented field reads and writes using your architecture.
Preserve short circuit reads, including through helpers.

Generated module exports
- pub const incremental: bool (false explicitly selects plain recomputation)
- pub const Plan with pub fn init(a: std.mem.Allocator, rows: []T) !Plan,
  pub fn deinit(self: *Plan) void, field total: usize available after init,
  pub fn flush(self: *Plan) Work. Work has usize fields rows (actual row
  evaluations including scans) and published (1 iff total changed, else 0).
- Each pub void edit with original name and arguments preceded by *Plan.
  Accept draft pointers outside the registered slice, update only the draft.
  No allocations on ordinary edits. Synchronous edits, borrowed immutable
  strings valid for the trial, pure readers, arithmetic fits usize including
  all authored operations. Do not introduce overflow for cancelling updates.
- Host owns collection structure and signals changes between clean batches.
  After growing by one (potentially relocated), try plan.append(new_rows).
  After moving the last element over i and shrinking, plan.swapRemove(new_rows,i).
  After exchanging two elements, plan.swap(i,j). append returns !void,
  the others void. Host calls flush once after each such operation. Old
  storage may already be freed. Preserve caches on swap and removal. No
  mutable row pointer survives a batch. On allocation failure allow teardown.
- Fallback may run the original function once per flush, reporting rows.len.
  For unrecognized pure reductions choose this path or diagnose unsupported
  source. For the supplied order case a working fallback is required.
  Never silently treat a recurrence or cross-row read as row-local.

## Score

Public tests require exact reads as measured by work, independent state
and output equivalence, one publication on net change, structural operations
and fallback. No field touches for unrelated host events. Hidden cases
vary schema, names, nested helpers, comparisons, conditional expressions,
unconditional sums, cross-row references and order. Report failures before
any revisions. Run the fixed tasks workload at 500,000 rows and compare
scattered single toggles at 1k, 500k and 1M with a hand-built incremental
counter supporting the same batching. Target <=3x hand median at each size,
and <=3x median per edit growth over 1000x rows, recording cache effects
and evaluations separately. Record initialization, storage and batch cost.
No claim about native frame times. Root project remains independent.
