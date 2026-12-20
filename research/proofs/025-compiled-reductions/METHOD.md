# Reproducing Q025

Use stock Zig 0.17.1. From this directory run

```sh
sha256sum -c FROZEN.sha256
sha256sum -c CONTROL.sha256
sha256sum -c SUBMISSIONS.sha256
(cd holdout && sha256sum -c ../HOLDOUT.sha256 && sha256sum -c ../HOLDOUT_TESTS.sha256)
zig build test --summary all
zig build test -Doptimize=fast --summary all
zig build -Doptimize=fast
python3 measure.py > my-run.jsonl
python3 variants.py
```

Use e.g. `-Dreactivity=handles -Dcase=invoice` with the build or test step
to narrow the run. The default build leaves the native tools in
`zig-out/bin/lower-{handles,addresses}`, the emitted Zig modules in
`zig-out/` and three benchmark executables in `zig-out/bin/`. To inspect a
rewrite on a new input, run e.g.
`zig-out/bin/lower-addresses cases/tasks.zui.zig /tmp/tasks-generated.zig`.
The [build](build.zig) shows the two imports needed to compile that output.

## Procedure

1. Before the two implementations began, freeze the [protocol](TRIAL.md),
   three [programs](cases), their common tests and the hashes of five
   additional programs. Give each implementer only the public workload
   and the same interface. The authors use ordinary field assignments
   and loops. The compiler identifies the public reduction by
   its signature. The host supplies the storage.
2. Write tests for the five withheld programs separately and benchmark
   against the hand control. Add [lifetime tests](lifetime_test.zig)
   for cleanup on failed allocation and live storage adjacent to drafts.
   These supplement the original tests. Share the public pilot timings
   with the implementers. Wait for both implementations to freeze
   before running either against any withheld program.
3. Compile the application as plain Zig and again through each compiler.
   The unchanged file supplies the types and reference functions.
   Generate and compile the actual test modules via a native Zig build
   step. For the randomized task and invoice trials, replay each edit on
   separate plain and reactive storage. Check stored fields, aggregate and
   publication count after each batch. A publication is a returned flag
   that the aggregate changed. No renderer or subscriber runs.
4. Evaluate the withheld workloads, then probe nearby syntax in
   [variants.py](variants.py) outside the frozen score. A correct fallback
   runs the original reduction on every flush. A fallback on a compatible
   workload gets no optimization credit.

## Timing

[bench.zig](bench.zig) measures synchronous edits through publication
decision. [hand.zig](hand.zig) is a deliberately lean counter built for
this exact toggle. It caches one Boolean and a queue bit in one byte,
reserves one 32-bit index per row, and knows every toggle affects a read.
It supports batching, queue deduplication and drafts. It has no general
field tracking. A separate plain control performs the same bulk writes
in the same order and recounts the whole array.

- Scattered edits draw uniform indices with replacement from a fixed seed.
  Each sample times 32,768 toggles, each flushed separately. Report
  elapsed time divided by edits. Every edit must evaluate exactly one
  row. Check the publication against urgency, and the count after each
  timing sample. Compare checksums across executables.
- Hot edits repeat one index in the same pool, with the same checks.
  This secondary diagnostic was added after measuring the hand baseline.
- Bulk edits use a prefix of a seeded permutation. Each sample repeats
  the same distinct indices, toggles them and flushes once. A separate
  array receives the same uninstrumented toggles followed by a full scan.
  Each bulk sample must agree in count, publication and work. The scan
  always runs second. Its timing can include a different cache state.
- Discard three warmups, take the median of 21 samples. [measure.py](measure.py)
  runs each executable three times rotating the order. Report the median
  of those medians. Values are throughput averages for single edits and
  elapsed time per command for batches. Individual nanosecond timings
  are below reliable clock resolution. The raw scatter data also records
  the third and nineteenth sorted sample averages in each run.
- Initialization includes reserving the queue and evaluating all rows.
  Record outstanding allocator bytes after init, excluding application
  storage, stack, allocator overhead and untapped capacity outside those
  requests. No further allocations are allowed in the measured edits.
- Shared Linux x86-64 machine, AMD Ryzen 7 255, Zig 0.17.1, fast mode.
  No CPU isolation. This measures computation and memory traffic only.
  The trial uses borrowed immutable text. 023's text copying, journal,
  callback identity checks and native frame processing are absent.
