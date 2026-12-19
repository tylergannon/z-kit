# Q015 · Can the compare-after control follow items through a changing list?

**Demonstrated, as a control.** Items can be added, removed and reordered
with `std.ArrayList` in ordinary Zig. After each event,
[keyed.zig](keyed.zig) matches the live list against a kept copy by an `id`
field the author supplies. A view names an item by that id and never by
where it sits, so it follows the item wherever it moves.

Like [014](../014-snapshot-control/README.md), this pays for the whole list
on every event. It stays as a control and as the reference that
[016](../016-handles/README.md) is tested against.

## Where the rules come from

- **Matching by key.** Svelte's keyed each block. Trim the unchanged front
  and back, then look up the rest by key.
- **Who re-runs.** Floem's store, rules 5 to 7. A reader of an item whose
  key stays present does not re-run on an add, a remove or a reorder. A
  reader of the list's shape re-runs on any of them.

## Results

On 4,096 random batches of 17 commands, compared with plain Zig after every
command: 14,209 view runs for 11,459 view updates. Of the runs that changed
nothing, 2,749 were two views that read the list's shape and one was a value
changed and changed back.

The [targeted tests](tests.zig) show that reordering runs no item's view, an
insert mounts one row, and a view bound to one item follows it through
moves, reports its removal and finds it again after an undo. Seven planted
faults were each caught.

Cost of one event with three views per item, median of seven rounds,
optimized build, one Linux laptop (Ryzen 7 255), Zig 0.17.1, rerun on
2026-12-19:

| Event | 1,000 items | 10,000 | 100,000 |
| --- | ---: | ---: | ---: |
| Nothing changed | 1.9 µs | 19 µs | 195 µs |
| Edit one item | 2.1 µs | 20 µs | 196 µs |
| Add or remove at the end | 3.3 µs | 29 µs | 321 µs |
| Add or remove in the middle | 5.1 µs | 53 µs | 1,133 µs |
| Add or remove at the front | 6.5 µs | 69 µs | 1,384 µs |
| Swap two neighbours | 2.9 µs | 30 µs | 319 µs |
| Reverse the list | 13 µs | 230 µs | 4,663 µs |
| Table cleanup, when due | 62 µs | 905 µs | 8,224 µs |

## A finding about Zig's hash table

`std.HashMap` leaves a mark for every removed entry and never clears it. With
items coming and going, lookups slow down. A front insert at 1,000 items
cost 70 µs where it should cost 7. This proof rebuilds its tables after
enough removals, which is the last row above.

The [011 runtime](../011-observed-writes/runtime.zig) has the same weakness,
and no earlier proof exercised it. Vue, Preact and Svelte avoid the problem
by hanging the list of readers off the value. 016 does the same and needs no
cleanup.

## Limits

- **Every event pays for the whole list**, including one that changes
  nothing.
- **Items hold simple values.** No text.
- **A duplicate key is only asserted**, not reported.
- **Reads are hand-written** in [views.zig](views.zig), in the form a
  compiler would emit.
- **The 011 runtime is unmodified and expects positions.** This proof hands
  it ids in their place, with a reserved number for the list's shape.

## Reproduce

Zig 0.17.1 on a 64-bit POSIX host.

```sh
zig build test --summary all   # 7 tests
zig build time
```
