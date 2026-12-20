# Recheck the badge with incremental calculation

Hold the 021 generators, 023 commit, 016 field subscriptions, author
helpers and dataset fixed. Compare a single count formula with one formula
per row feeding cached subtotals and a final count. This is an explicit
choice of graph by the host. The compiler has no special knowledge of counts.

* Replay the title edits and completions from graph.zig. Require the same
  results as a plain scan. A title edit can run at most one row formula,
  including when a local copy broadens its dependencies.
* Completion can change the fields read even if the count stays the same.
  Mark that row urgent later. Check that the badge catches up.
* Change two fields of a row and multiple rows in one commit. Recalculate
  each affected row and each affected subtotal once. Publish the final
  count at most once. Include a batch that cancels out.
* Measure initial construction separately from warmed edits. Report work,
  time and storage. Include scattered edits so a hot first row cannot
  stand in for a large working set. Keep UI, sorting and structural
  changes outside this comparison.

## Round 1 · Change the graph, hold both compilers fixed

Prediction — once one row can invalidate just its own contribution, the
copy case runs one predicate and sends no change to its subtotal.
Ran — [incremental.zig](incremental.zig), 15 warmed edits as in graph.zig.
At 500,000 rows the copied rename fell from 27–28 ms to 80/90 ns
(handles/addresses). Direct rename ran zero predicates. Copied startup
cost 90/88 ms and 184,062,528 requested live graph bytes across 3,500,004
allocations. Direct cost 45/44 ms and 94,062,528 bytes. Setup includes
a counting allocator and excludes the task data. First-row edits may be
unusually cheap. Test scattered rather than repeated access.

## Round 2 · Scatter the writes

Prediction — random locations will increase latency but work stays bounded
to one predicate. Time a seeded batch of distinct completions and compare
with a fresh plain count afterwards.

Ran — 32,768 distinct unfinished tasks in 16 batches on 500,000 rows.
Median batch cost per edit was 537/556 ns direct and 720/703 ns copy.
One predicate ran per edit. The total matched a full recount. Repeated
edits understated the cost. Next check whether batching produces glitches.

## Round 3 · Converging changes

Prediction — three two-field edits in two blocks yield one new total,
and equal opposite changes across blocks publish nothing.

Ran — both compilers, both styles, 513 rows. 3 predicate runs, 2
subtotals, 1 publication. Cancelling batch gave 2, 2, 0. Each total
matched the oracle. Test removal of a dependency next.

## Round 4 · A formula stops reading a field

Prediction — after clearing done while urgency is false, the predicate
still returns false. A subsequent urgency edit should run no direct
predicate and one copied predicate. Restoring done should reveal the row.

Ran — branchCheck passed on both. Direct dropped the link, copy kept it.
Neither missed reactivation. Given the bounds of one predicate per row,
try replacing linked subscriptions by one small field mask.

## Round 5 · Compact subscriptions

Prediction — six fields, one Boolean output and a queued bit fit in a
byte per row. A preallocated u32 queue adds four bytes. Aim for less
than 3 MB for 500,000 rows while retaining rounds 2–4.

Ran — [compact.zig](compact.zig) used 2,562,528 requested bytes and four
allocations at 500,000 rows. Setup was 1.42/2.36 ms direct and 4.27/4.83 ms
copy. Scattered completions cost 85/150 ns direct and 150/161 ns copy.
Batch and branch checks passed. This layout can only represent dependencies
on the same row. Try a second row as a prerequisite using 016 links.

## Round 6 · A prerequisite on another row

Prediction — a hidden task exposed by a prerequisite changing must subscribe
to that other row. On removing its own eligibility, the task must let go of
that subscription. The narrow mask cannot represent this. Test the linked
graph with the generated predicate called for both records.

Ran — linked graph passed. Opening the gate ran two formulas, withdrawing
one task ran one, then closing the gate ran only the gate. One remaining
question is how many rows can share that gate before an edit gets slow.

## Round 7 · One gate with many readers

Prediction — flipping a project-wide inclusion setting can wake every
eligible row. Even one displayed total could then consume a frame.
Time edits with every task eligible, all depending on row zero.

Ran — every toggle visited every row. Nine-sample medians after two
warmups, milliseconds per toggle, direct and copied respectively.

| Rows | Handles | Addresses |
| ---: | ---: | ---: |
| 10,000 | 0.23 / 0.89 | 0.31 / 0.87 |
| 100,000 | 6.98 / 20.60 | 8.91 / 20.74 |
| 500,000 | 48.30 / 105.84 | 52.03 / 108.73 |

The setting is identical for every row. Test moving it above the count.

## Round 8 · Factor a common dependency out of the rows

Prediction — for this badge, sum(local AND gate) equals gate times
sum(local). A toggle now updates the gate's own row and the final output.
Check changes while hidden and simultaneous changes on reopening.

Ran — toggles at 500,000 rows cost 50/51 ns direct and 80/80 ns copied.
Only one row ran. A separate check against plain Zig passed across seven
edits with the gate open or shut. This optimization assumes a common factor
and a single output. It does not produce 500,000 distinct updated values.

## Round 9 · Many genuinely different outputs

Prediction — when every row computes a different amount times a shared
rate, factoring above a sum cannot serve all the individual outputs.
Try a topologically ordered queue that follows only changed values.
Compare with a contiguous full pass for 100,000 distinct results.
Use a separate numeric fixture to isolate the scheduling algorithm after
inputs arrive. This part is independent of both compiler front ends.

Ran — [formulas.zig](formulas.zig) used the same records and arithmetic
for both. Every output was checked after each change. At 100,000 outputs
the queue took 3.68 ms and a full pass took 0.171 ms (11-sample medians).
Ordering work dominated this wide level. Try sparse scattered writes.

## Round 10 · Vary the density of an edit

Prediction — the queue wins for isolated items. Find the crossover with
the same rate formulas when a paste changes a subset of the quantities.
Count the entire input update and compute pass. Validate each output.

Ran — 100,000 formulas, seeded quantities, 11 samples after two warmups.
At 1,000 edits the heap took 32.7 µs versus 90.6 µs for the full pass.
At 5,000 it took 281 µs versus 89.1 µs. The crossing is specific to this
workload. Try a third scheduler instead of fixing a universal threshold.

## Round 11 · Dirty bitsets

Prediction — since cell IDs already follow dependency order, visiting
set bits in ascending order should avoid heap cost at medium density.
Scan only the span of words containing queued cells. Repeat round 10.

Ran — at 5,000 edits, heap 283 µs, bitset 69 µs, full pass 110 µs.
At 10,000 the bitset and scan were close (136 vs 143 µs). At 50,000 the
scan won (203 vs 676 µs). A single changed rate reaching all outputs cost
3.90 ms, 0.502 ms and 0.102 ms respectively. A wide flat graph alone
cannot test ordering. Try unequal paths meeting at one formula.

## Round 12 · Unequal paths and a shared descendant

Prediction — a batch changing units and rate should recalculate the
net amount exactly once. Place the longer branch across a word boundary
and add another input to the final formula before either branch runs.

Ran — 99 batches per scheduler. All six derived amounts ran once per
batch, with exact final values. Now test whether unchanged intermediate
outputs can stop propagation to a large downstream set.

## Round 13 · Stop at an unchanged value

Prediction — changing positive stock to another positive quantity should
recheck availability without reevaluating any price. Selling the last unit
should update all dependent prices once.

Ran — for each scheduler, 99 successive stock decreases ran only the
availability formula. Reaching zero ran it and all 10,000 dependents,
once each. Next test a case where the output changes at every step.

## Round 14 · A long running balance

Prediction — a graph with balance[i] = balance[i-1] + amount[i] will
propagate through the entire suffix. This is a deep chain instead of wide
fan-out. Time editing the first, middle and last amount. Check every
balance after each event, outside the timer.

Ran — suffix lengths 500,000 / 250,001 / 1. Heap medians were 5.48 ms /
2.74 ms / 591 ns. Bitset medians were 2.92 ms / 1.46 ms / 692 ns.
No recursion required. All balances were correct. Does a window showing
only forty rows need every intervening balance materialized?

## Round 15 · Demand-driven range sums

Prediction — keeping a Fenwick tree of payment amounts and asking for
the forty visible prefix sums avoids the long chain. Replay the three
edit locations and compare with updating the entire chain. Explicitly
test the tradeoff when an export needs every balance.

Ran — at 500,000 payments an edit to the first amount plus 40 prefix
queries at the end cost 160 ns, versus 129 µs for a plain scan from the
beginning. This trades full materialization for on-demand answers. Asking
for every prefix cost 1.38 ms versus 0.175 ms for the scan. The data has
adjacent rows, so requesting each visible balance separately wastes work.

## Round 16 · One prefix per contiguous viewport

Prediction — get the opening balance once, then add each payment in view
as we go. Expect the export to approach the scan and the viewport to stay
cheap. Check scattered edits and scrolling against a separate full pass.

Ran — editing the first row and computing the final forty cost 60 ns.
A full export took 0.117 ms against 0.175 ms for the separate scan loop.
These loops differ in branching. Only the order of magnitude is useful
here. Across 4,096 seeded edits with negative corrections and scrolling,
all visible amounts and final totals matched a full scan. Keep a range
index for additive formulas where the visible range matters. This trick
cannot infer an index for an arbitrary recurrence.

## Round 17 · Return to the generated helpers

Prediction — after all these specializations, the most likely mistake
is an outdated subscription when a batch revisits the same row. Mix
title edits, status toggles, repeated writes, many-row batches and hidden
edits. Compare both row implementations and compiler strategies against
the independently compiled predicate on every row after every commit.

Ran — 1,024 seeded batches over 519 rows, repeated on both compilers,
both storage layouts and both predicate styles. All 8,192 batch replays
matched each individual row, the total and whether a net total change
occurred. This checks incremental calculation against a full scan of the
committed state. It does not independently validate the writes. Clearing
flags uses the journal directly because the generated helpers only set them.

**Decision.** Keep ordinary Zig helpers and both ways of observing them.
Give derived data an explicit graph. Test whether authors can express a
row predicate, a reduction and a visible range once, without writing the
caches or scheduler themselves. The graph in these trials was chosen by
hand. Neither transform infers this structure from an opaque loop.

## Reproduction and limitations

Run from this directory on Zig 0.17.1. Timings were collected on Linux
x86-64 in optimized builds while the probes evolved. The final commands
rerun all cases. Results from different runs fluctuate. Sub-microsecond
samples include clock overhead. Numeric benchmarks use 11 warmed samples.
Figures exclude native widgets, input delivery, presentation and disk I/O.
The first eight rounds and the last use the real generators. Rounds 9–16
use a separate numeric fixture with preordered acyclic dependencies.
There is no formula parser, graph reordering or cycle handling. All
benchmarks assume successful allocations, fixed rows and single-threaded
execution. Full recomputation is still a useful reference for correctness.

```sh
zig build test --summary all
zig build test -Doptimize=fast --summary all
zig build -Doptimize=fast
for path in handles addresses; do
    ./zig-out/bin/graph-"$path"
    ./zig-out/bin/incremental-"$path"
    ./zig-out/bin/incremental-"$path" gate
    ./zig-out/bin/incremental-"$path" factored
done
./zig-out/bin/formulas
```
