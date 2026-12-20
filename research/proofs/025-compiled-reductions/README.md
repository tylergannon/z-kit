# Q025 · Can a compiler derive the fast graph from a plain Zig loop?

**Demonstrated for additive reductions over independent rows.** Two
independent Zig build tools compiled the frozen [task program](cases/tasks.zui.zig)
and [invoice](cases/invoice.zui.zig). Both chose the right strategy on
five previously unseen programs without compiler edits. Neither needed a
signal, annotation or cache in the application.

[Protocol](TRIAL.md) · [Method and commands](METHOD.md) · [Handles](handles/README.md) · [Addresses](addresses/README.md)

## What the compiler actually did

In [023](../../reviews/023-scenarios/latency/INCREMENTAL.md) we decided
by hand which computations to cache. Here the author wrote

```zig
pub fn countUrgent(tasks: []const Task) usize {
    var count: usize = 0;
    for (tasks) |*task| {
        if (qualifies(task)) count += 1;
    }
    return count;
}
```

Each tool parses the Zig syntax tree, finds a zero-initialized sum, checks
that the loop body can compute a contribution from a single row, extracts
that computation and instruments helper calls. For example, the address
compiler emitted this code for the task loop.

```zig
fn __eval(__ctx: *__Trace, task: *const Task) usize {
    var count: usize = 0;
    {
        if (qualifies(__ctx, task)) {
            count += 1;
        }
    }
    return count;
}
pub const incremental = true;
pub const Plan = __rt.Incremental(Task, u1, __eval);
fn qualifies(__ctx: ?*__Trace, task: *const Task) bool {
    return (__rt.read(__ctx, &task.done) and __rt.read(__ctx, &task.flags.urgent));
}
```

The [handles compiler](handles/driver.zig) rewrites parameters to carry
tracking information. The [address compiler](addresses/driver.zig) keeps
the pointers and instruments memory accesses. Each selects a hand-written
**generic** runtime. That runtime records the reads actually taken, caches
a contribution per row, deduplicates pending edits, and subtracts old
amounts and adds replacements once per flush. A count fits in one bit per
contribution. A weighted sum uses a machine word. Neither implementation
needed the 256-row subtotals from 023 to maintain one total.

## What generalized

| Program | Both compilers | Decisive check |
| --- | --- | --- |
| Tasks | Incremental | Rename evaluated zero rows. A completion evaluated one. Finishing 100 tasks twice evaluated 100. |
| Invoice | Incremental | Replacing a maximum-size contribution in the same batch caused no transient overflow or extra publication. |
| [Decimal digits](cases/order.zui.zig) | Scan | Reordering changed 265 to 562. |
| [Shopping cart](holdout/cart.zui.zig) | Incremental | Unconditional quantity × price. |
| [Inventory](holdout/stock.zui.zig) | Incremental | A blocked bin ignored reservation edits through nested helpers. |
| [Issue tracker](holdout/issues.zui.zig) | Incremental | Escalation switched dependencies even when the answer stayed equal. |
| [Above the first sample](holdout/cross.zui.zig) | Scan | One edit could affect every comparison. |
| [Running threshold](holdout/running.zui.zig) | Scan | The running total appeared inside the guard. |

The last five programs were withheld until both [submissions](SUBMISSIONS.sha256)
were frozen. All five passed on both paths on the first completed run.
An earlier attempt exhausted the temporary file quota during compilation.
The extra probes each replayed 1,024 edits.
Both compilers optimized seven more forms, including snapshots, aliases
and two additions per row. Both rescanned for early return, a prefix
condition and a dependency on the first row through a helper.

Each path passed 4,096 seeded task batches and 1,024 invoice batches
against separately mutated plain Zig storage. The [task suite](tasks_test.zig)
also freed the original array, moved a hidden task, marked it urgent and
observed exactly one publication. Allocation failures during initialization
and append allowed clean teardown in the debug run.

The optimized run executed all 24 application and
lifetime tests. The four compiler tests stay in debug mode. The separate
repository gate passed. The compilers and test fixtures still match their
recorded hashes.

## Speed and limits

Time per scattered toggle in nanoseconds, median of three runs. Each
toggle had its own flush. Each evaluated exactly one row.

| Tasks | Hand | Handles | Addresses |
| ---: | ---: | ---: | ---: |
| 1,000 | 1.95 | 4.18 | 4.45 |
| 500,000 | 8.01 | 9.08 | 10.05 |
| 1,000,000 | 19.73 | 19.39 | 21.76 |

**Within 3× hand at each size — passed.** The worst ratio was 2.28×.
In the pilot, both exceeded that limit at 1,000
rows. Both agents then stored the first pending index in the plan, saving
a queue round trip in the one-edit case. The address compiler also used
known offsets for direct field writes. These changes were tested together.

**At most 3× slowdown over 1,000× more rows — failed.** Scattered toggles
slowed 4.64× with handles and 4.89× with addresses. Hand slowed 10.12×.
Repeatedly toggling a single row took 2.25–2.46 ns across both generated
paths and all sizes. That points to memory locality. We did not measure
hardware cache misses. Constant work does not guarantee constant latency.

At 500,000 tasks, each generated implementation requested 4.5 MB beyond
the input, including 4 MB for the reserved queue. Initialization took
0.60 ms for handles and 0.58 ms for addresses. Hand requested 2.5 MB and
took 0.68 ms. These measurements exclude drawing and text ownership.

**One bulk command on 500,000 tasks.** Times include shuffled toggles
and one flush. The plain range spans the three matching scan controls.

| Rows toggled | Handles, ms | Addresses, ms | Plain edits + scan, ms |
| ---: | ---: | ---: | ---: |
| 100 | 0.00155 | 0.00150 | 1.30–1.31 |
| 1,000 | 0.0157 | 0.0132 | 1.30–1.31 |
| 10,000 | 0.137 | 0.122 | 1.32–1.33 |
| 100,000 | 1.85 | 1.64 | 1.64–1.67 |
| 500,000 | 11.26 | 10.54 | 3.75–3.83 |

The generated plans win decisively at
10,000 changes. Around 100,000 the results depend on the plan. At 500,000
the original loop wins decisively. That loop supplies only a total. For a
dense path to replace an incremental flush it also needs to restore the
cached values and masks or invalidate them for later repair. The scan
control does neither. This sweep cannot determine a safe switching threshold.

## What this buys the application author

Keep the loop, the helper and the assignment. The compiler can pick a
reusable maintenance algorithm for this family of programs. No evidence
here favors one tracking architecture strongly enough to retire the other.

The application still has to fit a narrow module shape with one public
reduction over one slice. Readers must be pure and the sum must fit
`usize`. The host routes edits through generated entry points, owns the
slice and **explicitly reports append, swap-remove and swap** at clean
batch boundaries. A quiet flush models an unrelated event. The trial has
no second reactive store, simultaneous views, general list diff, or
input-to-frame measurement. Neither compiler can infer arbitrary Zig
mutation outside the transformed code. The next risk is sharing a real
collection across a filter, a total and a visible range without requiring
application-specific host code to keep their caches consistent.
