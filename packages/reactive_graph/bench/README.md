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
header records the Zig version, mode, OS, architecture, target CPU, CPU model
from `/proc/cpuinfo` when available, and the start time in Unix nanoseconds.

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

Cleanup closes each owner, drains pending tasks, and checks that the runtime's
live owner, node, guard, effect, and task counts are zero. The debug GPA checks
for leaks even in `ReleaseFast`.
