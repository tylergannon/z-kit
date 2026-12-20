# 021 · Ordinary Zig helpers with two kinds of tracking

**Both compilers tracked the same unchanged [Zig program](tasks.zui.zig) for
this small value schema.** Neither needed a separate copy of a helper for
each combination of live and draft arguments. Neither protects a raw
pointer kept past the call. The [trial](TRIAL.md) records the original
contract and the extra cases tried after the first pass.

An author writes this once.

```zig
fn complete(task: *Task) void {
    task.done = true;
}
```

The build compiles that file as plain Zig for the reference results. Each
native build tool also parses it, rewrites the supported reads, writes and
calls, then emits another Zig module. The two generated versions of the
helper show the main difference.

```zig
// handles
fn complete(task: rt.Ref(*Task)) void {
    task.set("done", true);
}

// addresses
fn complete(ctx: *d.Context, task: *Task) void {
    rt.set(ctx, &task.done, true);
}
```

* [Handles](handles/runtime.zig) checks the address of an incoming task or
  slice at the public entry point. Private helpers carry the resulting slot
  and field path as data. Two fields of the same type can share a helper.
* [Addresses](addresses/runtime.zig) leaves pointers intact. At each scalar
  read or changed write it uses the registered pool's bounds, task stride
  and field offsets to determine whether and where to notify the host.

The host supplies the observation context. Both implementations use one
contiguous task pool, stable during a call, with disjoint drafts or a larger
backing array. Both use address arithmetic. They differ in **when** they
identify the live storage and **what** travels between functions.

## Results on Linux x86-64, Zig 0.17.1

The [common suite](tests.zig) checks exact read and changed-write sequences,
aliases, nested fields, slice loops, short-circuit reads, saturation, drafts,
all 256 combinations of eight live/draft choices and 4,096 seeded batches.
The test host subscribes a filter and a badge to the fields actually read,
replaces those subscriptions even when output stays equal, and coalesces
updates. The host also rejects stale and foreign tokens **before** passing
pointers to either implementation. It uses one reusable slot and two effects.

An extra case caught a missed update after the first ten tests passed.
Register the middle two elements of a six-task array and call
`completeAll` over all six. Both changed the right data. Addresses sent
two notifications. Handles sent zero because it classified the slice by
its first element. Handles now computes the overlap at entry. The suite
checks the entire array and overlaps at both ends.

[Growth probe](growth.py) generated a second program with 1, 2, 4 and 8
independent choices. At each width, LLVM debug output contained one
definition each of `apply`, `batch` and `change` for both implementations.
This checks the particular failure mode from [013](../../reviews/013-independent/README.md).
Whole-application growth and build latency remain open.

[Timing probe](bench.zig) toggles a live task and reads its badge. The
observer only counts notifications. The table gives nanoseconds per
operation, ranges of three consecutive runs, each the median of nine
samples of 262,144 operations. The random index sequence is precomputed
and replayed twice to restore state. Other work was running on the machine.

| Pool size | Handles, same task | Addresses, same task | Handles, random | Addresses, random |
| ---: | ---: | ---: | ---: | ---: |
| 1,000 | 5.13–5.17 | 5.95–6.35 | 7.62–7.93 | 8.31–8.34 |
| 100,000 | 5.06–5.30 | 5.81–5.88 | 7.81–8.17 | 8.49–8.65 |
| 1,000,000 | 5.15–5.25 | 5.76–5.96 | 6.39–6.44 | 6.99–7.42 |

An earlier run during development reached about 25 ns for random edits at
one million tasks on both paths. These numbers cannot establish a winner
for a real UI. They exclude subscription maintenance, layout and drawing.

## Boundaries

* The two parsers accept a small overlapping subset of Zig. They expect
  the fixture's imports, types and field names. The shared cases use public
  host entry points, private direct helpers, scalar expressions, indexed
  task copies and pointer-capture loops. Non-void functions are readers.
  The suite requires rejection of pointer returns, pointer-to-integer
  conversions and unknown calls, including inside unused functions.
* The value schema owns no dynamically allocated text or nested lists.
  Pointer escapes, external mutation, multiple live stores in one call,
  relocation during a call and reentrant updates are outside this proof.
  [023](../023-owned-text/README.md) extends both compilers with owned
  text and checks renames, copies and delayed edits against a separate host.
* The common host is a test fixture. No native toolkit, general scheduler,
  template language or production store was added.

## Reproduce

From this directory, the proof has its own build like the other experiments.

```sh
zig build test --summary all
zig build test -Doptimize=fast --summary all
zig build test -Dreactivity=handles
zig build test -Dreactivity=addresses
zig build                         # generated modules under zig-out/
python3 growth.py                 # requires Zig with LLVM
zig build bench -Doptimize=fast
```

The build tools and their own unit tests run in debug mode in both builds.
The generated modules, runtime tests and common suite use the selected mode.
