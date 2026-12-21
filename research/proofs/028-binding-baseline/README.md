# Q028 · One command, two bindings

**Reference implementation for the [two-count failure](../../reviews/025-composition/README.md).**
One click toggles one task through an ordinary Zig pointer. The host calls
`flush` once after a batch. It gets one complete pair of counts if either
changed, or nothing if both stayed equal. The initial flush always publishes.

Run here with Zig 0.17.1.

```sh
zig build test --summary all
zig build
# Inspect zig-out/Counts.zig
```

The [build step](build.zig) runs a native [generator](compile.zig) over
[Counts.zui](Counts.zui). It copies the script and emits one function
per binding, a nominal state type, mount and flush. The [tests](tests.zig)
check literal values for two independent instances, cancelling edits,
batching and changes to a short-circuit condition.

The build also routes an explicitly supplied [`.zui.zig` module](../021-reactive-helpers/tasks.zui.zig)
through Q021's handles and address transformers. It runs the [existing
differential suite](../021-reactive-helpers/tests.zig) for each against plain
Zig. The ordinary `domain.zig` dependency bypasses transformation. These
paths are independent. The proof has no automatic import discovery and
the module transformers still cover only Q021's subset.

| Action in one instance | Published (completed, urgent completed) |
| --- | --- |
| Mount with one urgent task and one ordinary task, both unfinished | (0, 0) |
| Complete the ordinary task | (1, 0) |
| Mark that task urgent | (1, 1) |
| Reopen it | (0, 0) |
| Clear its urgency | Nothing |

For a separate authoring check, edit only the lines after `</script>`.
After completing the ordinary task, the first line alone should produce
`(1)`, the two lines reversed should produce `(0, 1)`, and appending
`{completed(&model.tasks) - urgentCompleted(&model.tasks)}` to the original
should produce `(1, 0, 1)`. All three variants were compiled and run on Linux
x86-64 separately from the fixed two-output suite.

## What remains to prove

This control evaluates every binding on every flush. It measures the
observable result only. The provisional grammar assumes a trusted Zig
script defining `Model` and a pure single-line `usize` expression using
`model` inside each brace pair. No widgets, subscription graph or dependency
analysis are involved. Ordinary Zig enforces types. Purity is assumed.

Keep this control while adding a tracked implementation. Run both on the
same edits and compare model contents and publications after every batch.
Count evaluations separately. On the final action above a tracked version
should run neither count. When the second action leaves the urgent count
equal, its new dependency on urgency must still be recorded. Test retiring
a reader before pending work runs. See [Svelte's graph](../../svelte-index/reactivity/graph.md)
and [effect lifetime](../../svelte-index/reactivity/effects.md).
