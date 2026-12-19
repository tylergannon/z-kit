# Proof 004 · Which task does a badge follow?

**Q005 · Demonstrated** for two pure text bindings over a single owned list.
[The proposed editor](../../../docs/architecture/preliminary/zig-ui.md#acceptance-cases)
needs both meanings of selection. A position follows its occupant. An ID
follows a specific task until deletion, then reports `missing` even when the
same slot has a new occupant.

## What the author gives up

Use list operations for structural changes, choose position or ID, and handle
absence. Keep IDs within the originating list. No subscriptions, manual
notifications or per-field wrappers. The [two bindings](model.zig#L290) are
handwritten examples of what a compiler could emit.

The [list](model.zig#L131) stores order separately from relocatable slots.
The ID is a slot and generation. [Removal](model.zig#L159) advances the
generation or refuses to delete at exhaustion. A [reader](model.zig#L255)
records reads. Every flush scans the views and [rechecks](model.zig#L225)
their last successful reads. The binding replaces its dependencies even if
its output stays equal. A failed binding retains its old set for retry.
Earlier views in the same flush may already have published changes.

## Is precise tracking worth it?

[This trace](tests.zig#L279) mounts two badges on A. It appends a row, edits
A's points, moves A behind B while their text matches, completes A then B,
deletes A and reuses its slot in one batch, then edits the replacement.
All three policies send the same five patches including the two mounts.

| Policy | What triggers evaluation | Follow ID | Follow position |
| --- | --- | ---: | ---: |
| Always | Every flush | 8 | 8 |
| Revisions | Changed selection or task revision, plus any structural edit for positions | 4 | 6 |
| Values | Changed selection, exact occupant or observed field | 3 | 3 |

[Exact comparison](model.zig#L96) works because each observed value fits in
one optional integer. A missing item differs from either boolean value. The
position records the entire key, even when two occupants display identical
text. The scan costs work on every flush, including when nothing changed.

**Fewer evaluations did not always save time.** One local
[comparison](compare.zig) measured the following median nanoseconds per
write plus flush. Each cell shows 16 rows / 4,096 rows with two visible
bindings in both cases.

| Edits | Always | Revisions | Values |
| --- | ---: | ---: | ---: |
| One visible flag change per eight writes | 21 / 21 | 43 / 43 | 18 / 18 |
| Every write changes the visible flag | 24 / 24 | 83 / 82 | 84 / 83 |

Each median uses nine samples of 80,000 updates in Zig's fast mode, after
warm-up. The mixed workload also changes three unobserved fields on the
visible task and four on a hidden task per eight writes. The program checks
evaluation and patch counts. Updates use two existing IDs. Varying list
length here does not measure insertion or reorder. Dependency buffers reserved 0 / 640 / 640
bytes respectively across both views, excluding shared storage and allocator
overhead. All policies use the same revision-maintaining writers. These are
tiny fixed strings on one machine. The small timing differences need more
evidence. Work per flush can still grow with view count and recorded reads.
This comparison cannot justify repeating arbitrary side effects.

## How many views are watching?

**Q005b · Demonstrated for two workloads.** A [second comparison](compare.zig#L108)
holds the list at 64 rows and gives each view its own position. Every eight
writes toggle the first row seven times and swap the first two once.
The formatted variant also builds a row description in a stack buffer
on each evaluation. Only the static flag label reaches the recording sink.

| Work per view | Visible positions | Always | Revisions | Values |
| --- | ---: | ---: | ---: | ---: |
| Flag | 2 | 25 | 42 | 44 |
| Flag | 64 | 855 | 463 | 265 |
| Flag with formatting | 2 | 53 | 59 | 61 |
| Flag with formatting | 64 | 1,877 | 595 | 279 |

Units are median nanoseconds per update over nine samples of 8,000 updates.
All cases issued 8,000 patches per sample. With 64 positions the policies
performed 512,000, 71,000 and 9,000 evaluations respectively. Every list
revision wakes all position views under the middle policy. Checking the
actual occupants limits swap work to the two positions that changed.

The faster choice flipped between 2 and 64 views. This supports keeping a
simple recomputation comparison when evaluating tracking. It gives no
universal cutoff. The timed region excludes mount, removal, layout and
drawing. The formatted variant adds CPU work without retaining dynamic text.

## Try to break it

- [Force relocation and equal-text rebinding](tests.zig#L8). An edit to the
  old occupant must stop waking the position view. An edit to the new one
  must reach it. Old IDs must refuse writes.
- [Compare against a plain list](tests.zig#L139) with never-reused keys.
  Check order, live slots, data, displayed text and callback counts after
  400 operations × 1,024 seeds × 3 policies. The [allocation sweep](tests.zig#L270)
  injects one failure at every allocation on the `0x5005` baseline per policy.
  A [targeted failure](tests.zig#L122) tests retry during rebinding.
- [Exhaust a generation](tests.zig#L323) and [disable allocation](tests.zig#L335)
  after warming both buffers for 1,000 alternating selections.
- In temporary copies, removing either generation check or increment,
  dropping the position read, omitting the item revision update, skipping
  equal-output rebinding, sampling only the slot, sampling points for done,
  and clearing dependencies before a failed read each caused a test failure.

## Reproduce and limits

Run `zig build test --summary all` and `zig build compare` here. Compare
[Zig's pointer lifetime guidance](https://ziglang.org/documentation/master/#Lifetime-and-Ownership),
[Svelte's keyed lists](https://svelte.dev/docs/svelte/each#Keyed-each-blocks)
and [generational keys in slotmap](https://docs.rs/slotmap/latest/slotmap/).

Assume one thread, trusted pure reads, scalar fields, static strings,
non-exhausted revision counters and live sinks. Storage growth deliberately
allocates before freeing the previous buffer. Slot search and order changes
can be linear. Disposed view entries stay in the scan. A push graph,
cross-list IDs, arbitrary pointer escapes and UI tree reconciliation are open.

**Experimental sign-off by Codex**, x86_64 Linux, Zig 0.17.1. Eight tests
passed without reported leaks. Opus built the first version of the list and
oracle. Gemini Neon suggested the separate identity, position and relocation
checks. [Research ledger](../../README.md)
