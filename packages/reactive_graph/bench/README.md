# reactive_graph benchmark

This directory measures spreadsheet workloads through the public `reactive_graph` API.

Run the benchmark from the Z-Kit checkout root with Zig 0.17.1.

```sh
zig run -O ReleaseFast --dep reactive_graph \
  -Mroot=packages/reactive_graph/bench/main.zig \
  -O ReleaseFast -Mreactive_graph=packages/reactive_graph/src/root.zig
```

You can also build once for repeated runs.

```sh
bench_dir=$(mktemp -d)
zig build-exe -O ReleaseFast --dep reactive_graph \
  -Mroot=packages/reactive_graph/bench/main.zig \
  -O ReleaseFast -Mreactive_graph=packages/reactive_graph/src/root.zig \
  -femit-bin="$bench_dir/reactive-graph-bench"
"$bench_dir/reactive-graph-bench"
```

Set both module flags to `-O ReleaseSafe` to use that optimization mode. The
header records the Zig version, mode, OS, architecture, target CPU, allocator,
CPU model from `/proc/cpuinfo` when available, and the start time in Unix
nanoseconds.

Each workload uses three warmups and 21 measured iterations on one fixture.
The report gives minimum, median, nearest-rank p95, and maximum elapsed time
in microseconds from the monotonic clock.

| Workload | Operation per iteration |
| --- | --- |
| Chain | Edit the root of an established 100,000-memo `prev + 1` chain and pull the leaf. |
| Fan-out | Edit a root and pull each of its 1,000 or 100,000 dependent memos. |
| Diamond | Edit the root and run a 1,000-branch join as an immediate effect. Half the branches read through an extra memo. The join checks that every branch saw the same edit. |
| Selector scroll | Sweep 50,000 keys in 50-row pages with a reused viewport. Set the first visible key as the selection on each page and drain the executor. |
| Selector flip | Alternate selection between the first and last of 50,000 individually subscribed keys. Set the choice and drain the executor. |
| Executor | Enqueue 100,000 preallocated tasks in order, then cancel odd indices in reverse order, followed by even indices in reverse order. |

Fixture construction and teardown are outside the timed intervals. Small
checks during memo reads, the diamond join, viewport updates, and executor
operations are included. The scan that checks all 50,000 subscribed rows
after a flip and the scan for fully unlinked executor tasks are outside the
timed intervals. Every iteration, including warmups, checks the result.

Allocation columns are independent maxima across the measured samples.
`allocs` counts successful allocations, `bytes` sums requested bytes including
growth from successful resizes or remaps, and `resize/remap` counts successful
resize and remap calls. Live nodes, effects, and runtime-managed tasks are
reported after the last sample. The observed node peak includes each settled
viewport during the scroll sweep. The standalone executor has zero runtime
nodes and reports its queue workload in its label.

## ReleaseFast results after node pooling

This run of `5f1d105` started on 2026-12-25 at 23:19:01 UTC
(Unix nanoseconds `1798240741978640683`). It used Zig 0.17.1 in `ReleaseFast`
on Linux x86_64, AMD Ryzen 7 255 w/ Radeon 780M Graphics (target `znver4`),
with `std.heap.DebugAllocator` (`safety = true`). Other builds were running
on the same machine. Times are in microseconds for 21 samples after three warmups.

| Workload | Minimum | Median | p95 | Maximum |
| --- | ---: | ---: | ---: | ---: |
| Chain, 100,000 memos | 16847.143 | 18066.943 | 22661.138 | 23156.305 |
| Fan-out, 1,000 memos | 50.574 | 51.305 | 59.800 | 67.185 |
| Fan-out, 100,000 memos | 10797.081 | 12911.309 | 15663.709 | 15738.548 |
| Diamond, 1,000 branches | 66.143 | 66.784 | 67.455 | 78.686 |
| Selector scroll, 50,000 keys | 8771.807 | 9495.307 | 9915.527 | 9966.761 |
| Selector flip, 50,000 keys | 0.551 | 0.701 | 1.022 | 1.433 |
| Executor, 100,000 tasks | 144.808 | 220.118 | 330.523 | 382.418 |

Only selector scroll allocated during measurement, with a maximum of 50,000
allocations totaling 800,000 bytes per sweep. All workloads recorded zero
resizes or remaps. Cleanup passed with zero live runtime counts and no leaks.

## Allocator and cleanup

`std.heap.DebugAllocator` with safety enabled backs both fixture construction
and measured operations. Timings depend on that allocator even when the timed
operation records zero allocations. Compare runs using the same allocator.

Before node pooling, three paired runs on a Linux x86_64 Ryzen 7 255 with Zig
0.17.1 in `ReleaseFast` compared the benchmark with a scratch build backed by
`std.heap.smp_allocator`. The allocator switch cut scroll medians to about a
third, roughly doubled large fan-out medians, and increased chain medians about
fourfold. The table shows the range of per-run medians in milliseconds.

| Workload | DebugAllocator | smp_allocator |
| --- | ---: | ---: |
| Chain, 100,000 memos | 14.9–17.4 | 60.9–73.3 |
| Fan-out, 100,000 memos | 12.4–14.2 | 28.3–29.1 |
| Selector scroll, 50,000 keys | 20.0–21.2 | 6.7–6.8 |

Cleanup closes each owner, drains pending tasks, and checks that the runtime's
live owner, node, guard, effect, and task counts are zero. The debug GPA checks
for leaks even in `ReleaseFast`.
