# What should a keystroke recompute?

## Abstract

A task title changes. Should a badge counting completed, urgent tasks run again? We used this question to investigate whether a native user interface can respond efficiently to ordinary Zig assignments. Two experimental compilers observed the same application helpers. Across seventeen rounds, we varied how the runtime represented dependencies, scheduled calculations and reused previous results. On 500,000 tasks, a rename that took 27–28 milliseconds with one large formula took less than a microsecond with cached row contributions. Both compilers supported the improvement. The central unresolved problem is how authors can express enough structure for the compiler to construct such graphs reliably.

## Research question

Z-Kit aims to let developers write a helper such as `task.done = true` and have every affected view update correctly. A hidden task makes the requirement concrete. If the filter tests completion before urgency, completing a nonurgent task leaves it hidden. The filter must nevertheless begin watching urgency. Otherwise the task will stay hidden when someone later marks it urgent.

We distinguished two decisions. First, how does the runtime learn which fields a helper reads or writes? Second, how much computation does a changed field invalidate? Our initial benchmark coupled these decisions. Its unexpectedly poor performance motivated a controlled comparison of alternative graphs.

## Methods

We transformed a restricted subset of Zig using two source generators [1]. One classified pointers on entry and passed handles carrying tracking information through helpers. The other retained ordinary pointers and located observed fields by address within a registered task array. A shared journal recorded original values, retained borrowed text through each synchronous edit and published net changes at commit [2]. Both strategies used fixed slots during each experiment.

Nine rounds exercised generated code. Eight isolated scheduling and range calculations in a separate numeric model with acyclic dependencies supplied in evaluation order [3]. We ran optimized builds with Zig 0.17.1 on a shared Linux x86-64 machine. Rename measurements report medians of fifteen edits after two warmups. Numeric timings use eleven measured samples. We measured computation separately from drawing, native event delivery and initial graph construction. Submicrosecond measurements include clock overhead.

We checked behavior as well as elapsed time. Two edits in different groups could cancel, leaving the total unchanged. We required the runtime to update both groups without publishing an intermediate count. In a separate invoice calculation, paths of unequal length converged on one result. We required each derived amount to run exactly once per batch, even when the final formula received a changed input before its other dependencies.

## The cost of one formula

Half the tasks were complete and every fifth task was urgent. We compared a plain recount with a subscribed badge. Reading through a pointer recorded only fields the predicate consulted. Copying a task before testing it conservatively recorded all six fields. A rename then invalidated the entire badge, although the answer could never depend on the title.

At 500,000 rows the copied version rebuilt three million links per keystroke [4]. A plain recount took 0.38–0.46 milliseconds. The subscribed copy took 27.21–27.97 milliseconds. Passing a pointer eliminated that recount, but changing completion still took 7.47–7.92 milliseconds. Precise observation alone left an expensive unit of recomputation.

## Incremental calculation

We retained the field subscriptions and replaced the single formula with one predicate per task. Changed contributions updated subtotals over groups of 256 rows. The runtime combined those subtotals once per batch. Repeating the copied rename now evaluated one predicate and changed no subtotal. Its median cost was 80 nanoseconds with handles and 90 with addresses. Across 32,768 scattered completions, median batch costs per edit rose to approximately 0.7 microseconds for both copied versions.

The linked representation requested 184 MB of graph storage at startup for copied tasks. For predicates confined to one row, six dependency bits, a result bit and a queue flag fit in one byte. Including the work queue and subtotals, this implementation requested 2.56 MB. A predicate reading another task requires additional machinery. The linked graph correctly tracked such a prerequisite and dropped the dependency when local eligibility changed.

We replayed 1,024 seeded batches across both compilers, both storage layouts and both predicate styles. After each commit, every cached row, total and publication decision agreed with a plain scan of committed state. These 8,192 replays test propagation. A shared error in the underlying writes could escape that comparison.

## When many results change

Making 500,000 predicates consult one shared setting produced 48–109 millisecond toggles. For a single count, applying the setting once to the cached sum reduced the toggle below one microsecond. This algebraic simplification preserves the count. It cannot supply half a million independently updated outputs.

We therefore changed a common rate feeding 100,000 distinct prices. A priority queue took 3.90 milliseconds, an ordered bitset took 0.50 milliseconds and a contiguous pass took 0.10 milliseconds in one run. With just 5,000 scattered quantity changes, the bitset beat the full pass. Reusing a result also mattered. Reducing stock from 100 to one reevaluated availability on every decrement while skipping all 10,000 dependents. Selling the last unit updated each dependent once.

A running balance illustrated the role of demand. Changing the first payment propagated through 500,000 balances in 2.92 milliseconds using the bitset. A Fenwick tree stored partial sums, allowing one opening balance query followed by forty adjacent additions. Computing only that window took approximately 60 nanoseconds. The two methods answer different requests. Exporting every balance with the latter approach took 0.117 milliseconds.

## Limitations and conclusion

The experiments support ordinary assignment syntax within the tested subset. They also show why the initial slowdown cannot decide between handles and addresses. The largest observed savings came from choosing what to cache, which dependencies to represent and which outputs to request. The study used one machine, fixed collections and manually chosen graphs. It establishes neither interactive frame times nor automatic optimization of arbitrary Zig loops.

The next test should give authors a predicate, a reduction and a visible range to express once. The compiler must generate the maintenance logic. Comparing its output with a full scan after insertion, deletion, reordering and hidden edits would test whether the convenience promised to developers survives beyond the benchmark.

## Research artifacts

1. [Two source generators and the common helper suite](../../../proofs/021-reactive-helpers/README.md)
2. [Owned text and the commit journal](../../../proofs/023-owned-text/README.md)
3. [Seventeen experiments, measurements and reproduction commands](../latency/INCREMENTAL.md)
4. [Single-formula controls and measurement protocol](../latency/REVIEW.md)
