# Peer review: "What should a keystroke recompute?"

**Basis of review.** I read only the manuscript text. I did not run code or open the four linked artifacts. **Read** marks what the paper states; **Unchecked** marks my own inferences and arithmetic from its figures.

## Summary of assessment

The paper shows convincingly that the unit of recomputation, not the tracking mechanism, determines cost. It also gives good evidence that propagation is correct on fixed collections. It does not yet show that ordinary Zig produces the fast graph, that correctness survives structural edits, or that the result is responsive at the frame level.

## Strengths (ranked)

### 1. Observation is separated from invalidation, and coarse tracking stops mattering

- **Read:** With one formula at 500,000 rows, a copied-task rename cost 27.21–27.97 ms. Passing a pointer removed that recount, but a completion change still cost 7.47–7.92 ms. With one predicate per task and 256-row subtotals, the copied rename cost a median of 80 ns (handles) and 90 ns (addresses).
- **Unchecked:** The 10 ns gap is within clock overhead, so the two strategies are indistinguishable here. This supports the conclusion that the initial slowdown cannot decide between them.
- **Consequence:** A developer who copies a struct before testing it no longer pays a keystroke penalty, and the choice of handles or addresses can be made on other grounds.

### 2. A differential oracle checks user-visible state

- **Read:** 1,024 seeded batches were replayed across two compilers, two layouts and two predicate styles (8,192 replays). After each commit, every cached row, total and publication decision matched a plain scan. Two cancelling edits had to update both groups without publishing an intermediate count.
- **Unchecked:** Checking publication decisions, not just totals, is what catches flicker and stale badges. The paper's own caveat about shared write errors is accurate and appropriately placed.
- **Consequence:** Within fixed collections, a user should not see a wrong or transient count.

### 3. Honest controls show when each technique stops paying

- **Read:** Dropping stock from 100 to one re-evaluated availability each time but skipped all 10,000 dependents, and selling the last unit updated each once. For 100,000 prices, a priority queue took 3.90 ms, a bitset 0.50 ms and a contiguous pass 0.10 ms; with 5,000 scattered changes the bitset won. The plain recount (0.38–0.46 ms) is reported beside the slower subscribed versions.
- **Unchecked:** The bitset costs about 5 ns per node here and about 5.8 ns in the balance chain (2.92 ms over 500,000), so the numeric results are internally consistent.
- **Consequence:** Developers get usable design rules: cut off on unchanged results, and choose the scheduler by change density.

## Weaknesses (ranked)

### 1. The fast graph is not derived from ordinary Zig

- **Read:** The study used "manually chosen graphs". The conclusion says it does not establish "automatic optimization of arbitrary Zig loops". A shared setting read by 500,000 predicates cost 48–109 ms per toggle.
- **Unchecked:**
  - The single-formula design that ordinary helpers produced is about 16–21 times slower than the plain recount on a completion change, and about 60–75 times slower on a copied rename.
  - The toggle is about 96–218 ns per predicate, or three to seven frames at 60 Hz.
  - The abstract's "Both compilers supported the improvement" can be read as saying the compilers generated the improvement. The text does not show that.
- **Consequence:** An author writing the natural loop gets a result slower than no reactivity at all, and a common "show completed" toggle visibly hitches.
- **Discriminating test:** Have the author write the predicate, reduction and visible range once, as the paper proposes, and let both compilers generate the maintenance code.
- **Expected:**
  - A rename evaluates exactly one predicate and changes no subtotal.
  - Cost stays within a small constant of the hand-built 80–90 ns.
  - A setting toggle on a count is applied once to the cached sum.
  - Any loop shape the compiler cannot decompose produces a compile-time diagnostic or a declared recount fallback, never a silent slow or stale path.

### 2. Correctness is shown only for fixed slots, in an undefined subset

- **Read:**
  - "Both strategies used fixed slots during each experiment."
  - The address strategy locates fields "by address within a registered task array".
  - The subset is called "restricted" but is never specified.
  - Exactly-once evaluation was checked in a separate numeric model with order "supplied".
  - Only the linked graph handled a cross-row prerequisite.
- **Unchecked:**
  - Appending past capacity, deleting or reordering would move or reassign addresses, and the address strategy has no reported test against that.
  - The motivating hidden-task case is not reported as an explicit test, and the copied style cannot exercise it because it records all six fields.
  - Exactly-once behaviour is undemonstrated for generated code with dynamic dependencies.
- **Consequence:** After ordinary list growth, a task could stay hidden or a badge could go stale, which is the failure the paper sets out to prevent.
- **Discriminating test:** Run this regression under both compilers and both layouts, using pointer-style predicates:
  1. Complete a nonurgent task.
  2. Append until the array reallocates, then swap-remove and reorder.
  3. Mark the moved task urgent.
- **Expected:** The task appears, the count rises by exactly one, there is one publication, and no write lands on a stale address. The check should use a shadow model updated by uninstrumented code, so that it does not share the journal's write path.

### 3. "Responsive" is not measured, and large batches lack a bound

- **Read:**
  - Computation was measured "separately from drawing, native event delivery and initial graph construction".
  - Samples were fifteen edits or eleven runs on a shared machine, and some figures come from "one run".
  - Scattered completions cost about 0.7 µs per edit across 32,768 edits.
  - The linked graph requested 184 MB at startup.
- **Unchecked:**
  - That batch totals about 23 ms, more than a 60 Hz frame, against a 0.38–0.46 ms recount. The crossover is near 550–650 edits. It may be somewhat higher, since the per-edit figure probably includes write and journal costs that a recount would also pay.
  - The reported ranges are not defined as spread across runs, compilers or styles.
  - Fifteen samples at 80 ns cannot resolve small differences.
- **Consequence:** "Select all, mark done" could drop frames, and startup time is unknown.
- **Discriminating experiment:** Sweep batch size from 1 to 500,000 on an isolated machine and report:
  - 99th-percentile input-to-commit time;
  - graph construction time;
  - one end-to-end native frame measurement.
- **Expected:** Cost never exceeds journal plus plain recount by more than a small factor, because the runtime switches to a dense pass. Typical edits stay well inside one frame.

## Recommendation

**Major revision.** The decomposition result and the differential oracle are sound and worth publishing. The evidence supports "incremental graphs make fine-grained updates cheap on fixed collections". It does not yet support "authors write ordinary Zig assignments and get correct, responsive native UI".

Acceptance should depend on three additions: compiler-generated maintenance from a single authored declaration, structural-edit regressions with an independent oracle, and a batch-size sweep with end-to-end timing. The abstract should also state that the graphs were built by hand.
