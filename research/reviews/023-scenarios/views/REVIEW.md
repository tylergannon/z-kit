# A single visible subtotal can depend on every row

**Read** [021's helpers](../../../proofs/021-reactive-helpers/tasks.zui.zig#L45-L55)
and [its single-slot host](../../../proofs/021-reactive-helpers/tests.zig#L145-L239).
Complete a hidden, nonurgent task. It still fails `done and urgent`, but the
filter now depends on urgency. Marking it urgent must reveal it. The host
passes this case by keeping the filter active even while hidden and replacing
its dependencies on equal output. Refreshing only mounted row widgets would
miss the second edit. Keep membership in the collection and recheck each
changed task, including unmounted ones.

**Ran** [bench.zig](bench.zig) on Linux x86-64, Zig 0.17.1. Transfer a point
between neighboring tasks, then transfer it back. Three quarters are done.
About half the transfers leave the completed-points subtotal unchanged.
At 100,000 rows each observed scan still reports 175,002 reads including
the transfer. Caching one u32 per row and refreshing both changed slots
takes five or six reads total on either generated path.

Optimized time per transfer and subtotal, in microseconds. Plain ranges
cover the two builds. The observed scans count reads without recording links.

| Rows | Plain scan | Handles scan | Addresses scan | Handles cached | Addresses cached |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1,000 | 0.223–0.225 | 2.17 | 3.38 | 0.015 | 0.015 |
| 100,000 | 25.2–25.3 | 215 | 338 | 0.021 | 0.017 |
| 1,000,000 | 234–236 | 2,152 | 3,307 | 0.071 | 0.062 |

Median of nine batches, seed 42. Scans use 16,000, 160 and 32 edits
per batch respectively. Cached runs use 131,072. Each batch checks the sum of all subtotals,
the final value and read count. The test compares every edit with plain Zig.
The cache is initialized before timing. The benchmark assumes stable slots
and two distinct writes. It excludes subscription management, text ownership,
widgets and layout.

**Unchecked** [023's journal](../../../proofs/023-owned-text/domain.zig#L106-L110)
could supply the changed slots after commit. Try one filtered window with
40 mounted rows, one hidden completion followed by an urgent flag, and
one transfer. Compare ordered IDs and total to fresh scans after each edit.
If whole scans fit the window's budget, keep them. For large sheets, test
cached contributions before choosing a tracking mechanism.

```sh
export ZIG_GLOBAL_CACHE_DIR="$PWD/.zig-cache/global"
zig build test
zig build test -Doptimize=fast
zig build -Doptimize=fast
./zig-out/bin/handles
./zig-out/bin/addresses
```
