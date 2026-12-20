# Does one badge make typing expensive?

**Follow-up.** [Incremental calculation](INCREMENTAL.md) repeats the same
workload with cached contributions and adds tests for formula scheduling.
The table below is for the original single-formula design.

**Ran** on Linux x86-64 with Zig 0.17.1, fast mode. A fixed table has half
its rows completed and one in five urgent. The user edits the title of a
task in a detail pane. A badge counts tasks that are both completed and
urgent. This count ignores titles. The same user then marks unfinished
tasks complete, changing the count every fifth time.

[The benchmark](graph.zig) connects three existing pieces for this review.
Both 021 compilers transform the [same filter](../authoring/filter.zui.zig).
The [023 journal](../../../proofs/023-owned-text/domain.zig) sends reads and
net changes to [016's Core](../../../proofs/016-handles/store.zig) with a
subscription head per field. This uses just the scheduler and linked lists
from 016. Neither 021 nor 023 mandates that design.

* **Scan** recomputes the count with the plain Zig predicate on each edit.
  The edit still goes through the same generated helper and journal.
* **Direct** passes a pointer into the predicate. Only `done` and, when
  done, `urgent` are read. Renaming skips the count entirely. Completion
  rebuilds about 1.5 links per task.
* **Copy** takes a local copy before calling the same predicate. Each
  copy reports all six fields. Editing one title or marking one task done
  rebuilds six links per task even when the result stays the same.

Each time includes one generated edit, commit, notification, graph flush
and any recount. We verify the count, edited field, reads and view runs
after every event. We exclude initial mounting, toolkit work and drawing.
Numbers are median milliseconds of 15 edits after two warmups on this
shared machine. Very short times mainly indicate that the recount was
skipped. The programs also print minima and maxima in nanoseconds.

Each pair is handles / addresses in the final back-to-back run. For direct
renames every median was below 0.001 ms and the count never ran.

| Rows | Rename, scan | Rename, copy | Complete, scan | Complete, direct | Complete, copy |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 10,000 | 0.006 / 0.008 | 0.206 / 0.204 | 0.006 / 0.008 | 0.056 / 0.089 | 0.217 / 0.208 |
| 50,000 | 0.041 / 0.041 | 2.17 / 2.08 | 0.032 / 0.041 | 0.304 / 0.477 | 2.11 / 2.12 |
| 100,000 | 0.071 / 0.090 | 4.72 / 4.68 | 0.065 / 0.083 | 0.782 / 1.05 | 4.74 / 4.68 |
| 250,000 | 0.193 / 0.216 | 13.92 / 13.76 | 0.165 / 0.216 | 3.38 / 3.64 | 13.85 / 13.97 |
| 500,000 | 0.380 / 0.461 | 27.97 / 27.21 | 0.379 / 0.479 | 7.47 / 7.92 | 27.78 / 27.00 |

In an earlier rename-only run, copy took 5.65 / 6.12 ms at 100,000
rows and 15.89 / 15.85 ms at 250,000. The useful distinction is the
amount of work. Small differences between the two compilers vary.

**Read** [Core.flush](../../../proofs/016-handles/store.zig#L151) first
detaches the old links. The recount puts them back, reusing their storage.
Only after all that does the scheduler discover that the badge stayed
the same. With 500,000 rows and one copy per row that is three million
links. A 60 Hz display has 16.7 ms between frames. Copy exceeds that
interval here even with no widgets attached.

## Bulk edits

[The second workload](bench.zig) calls the unmodified 023 host. One command
fills a column with a short string and saves every previous title in the
adjacent note column. Every row changes both fields. The observer counts
reads and changes without maintaining subscriptions. Timing includes the
journal, owned copies, releasing old strings and notification. It excludes
validation, widgets and the graph above. Each single-title comparison uses
a batch of 1,025 edits to the same row. Each fill sample is one command.
We check all final bytes and callback counts after each sample.

Median milliseconds for one fill in the final run. Editing one title
alone took 29–32 ns per edit in these batches.

| Rows | Handles | Addresses |
| ---: | ---: | ---: |
| 1,000 | 0.244 | 0.240 |
| 10,000 | 2.37 | 2.40 |
| 25,000 | 6.72 | 6.83 |
| 50,000 | 12.60 | 12.77 |
| 100,000 | 32.52 | 32.56 |
| 250,000 | 88.50 | 96.83 |

Two earlier runs measured 40–45 ms for 100,000 rows and 112–133 ms
for 250,000. Even the fastest medians exceed a frame at 60 Hz.

**Unchecked** Different graph layouts and specialized bulk updates could
change these costs. Blocking the UI thread for the whole command would
delay input. A background preparation step with one atomic publish needs
its own measurement, including conflicts with edits made while it runs.

## Reproduce

Run from this directory. Each executable prints timings for one strategy.

```sh
zig build test
zig build test -Doptimize=fast
zig build -Doptimize=fast
./zig-out/bin/graph-handles
./zig-out/bin/graph-addresses
./zig-out/bin/handles
./zig-out/bin/addresses
```
