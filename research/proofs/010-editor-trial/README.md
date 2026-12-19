# Q009b · Can a second author add a conditional badge in one edit?

**Demonstrated for a retained text editor.** [The addition](extended.zig#L20)
is one function appended to [the original four](base.zig). It handles
selection, visibility, saving, rejection and the difference between an empty
and absent owner. The [editor and writers](domain.zig) were frozen. The host
discovers public functions by reflection. No registration or subscription
lists changed. Plain Zig passed too.

**This answers the authoring question for one convention.** It leaves
change detection open. The most selective general strategy here still
inspects the model on publication. [011](../011-observed-writes/README.md)
tries observing writes directly on a smaller model.

## Reproduce

From this directory with Zig 0.17.1, Python 3 and POSIX patch, run

```sh
zig build test --summary all
python3 verify.py
zig build compare
zig build
```

The last command stages generated Zig in `zig-out/`. Codex verified this
on Linux x86_64. These experiments are disposable.

- [Trial plan](TRIAL.md) and [inputs](frozen.sha256). Independent Sol runs
  supplied the domain, the additional view and later the graph. The view
  author saw the domain and existing bindings. I saved the initial compiler
  and host hashes before inspecting the addition. [The replay](verify.py)
  reconstructs those files in a temporary directory, checks their hashes,
  then runs the later [literal oracle](oracle.zig) against all three modes.
  Opus supplied the expectations from a description and separately supplied
  the [writer analysis](writes.zig). These are model-authored tests.
- [Strategies](engine.zig) share the same copying [surface](surface.zig).
  Plain invokes all views. Whole copies changed inputs and reruns the row.
  Dynamic adds [instrumented reads](lower.zig) and per-view masks.
  Helpers receiving the row observe the entire row. Masks cover up to 128
  leaves. View purity, value semantics and single-threaded publication are
  assumptions. Pointer identity, globals and hidden side effects can break
  them. The compiler does not enforce purity.
- [Differential tests](stress.zig) run 4,096 commands against plain Zig.
  Other tests cover same-length title overwrite, save tickets, undo,
  movement with retained caret, stale callbacks and failed allocations.
  The host preserves the previous publication on failure. The model has
  already changed. Retry publication without replaying the command.
- [Graph challenge](graph_views.zig). The first copier rejected slices of
  records. Extending the [copier](shape.zig) made the graph work but a
  cosmetic edit ran five queries. A [second transform](indexed_lower.zig)
  records visited positions and trusts [indexOf](graph.zig) to depend only
  on the ID sequence. It ran one query for that edit. Reordering or changing
  membership invalidates all. This still scans the graph and assumes at most
  64 nodes. [Tests](graph_integration.zig) include 4,096 graph changes,
  cycles, equal-title rewiring, duplicate row keys and missing targets.
- The replay also plants two mistakes. Comparing lengths alone misses
  `Fix login` changing to `Fix logon`. Keeping old dependencies on equal
  output misses a later rename of the new blocker. Both failures reproduced.

## What the timing actually measured

One local run of [the comparison](bench.zig) toggling urgency on the last
of 2,048 rows, median of seven samples. Time includes command dispatch,
lookup, view evaluation and text publication. No paint or layout.

| Strategy | Rows visited by host | View calls | µs/edit |
| --- | ---: | ---: | ---: |
| Plain | 2,048 | 10,240 | 91.5 |
| Whole | 2,048 | 5 | 317.9 |
| Dynamic | 2,048 | 1 | 354.3 |
| Plain with writer hint | 1 | 5 | 1.85 |
| Dynamic with writer hint | 1 | 1 | 1.87 |

Whole and dynamic offered 22,528 title bytes to equality checks each edit.
Skipping view calls alone was insufficient. The hint recognizes two scalar
writers and relies on the exact tokens of trusted editor helpers. The
application still does linear ID lookup. [Writer tests](writer_tests.zig)
check the hint against actual before/after values. These numbers concern
this snapshot implementation only. They cannot predict a compiler that
observes writes. See [cache evidence](CACHE.md).
