# Handles · question and failure conditions

Written before any code. Do not edit the pass lines after the first run;
add a dated note instead.

## Why this trial exists

Three ways of noticing a write to UI state have been tried.

| Trial | The author writes | Cost follows | Outcome |
| --- | --- | --- | --- |
| [011](../011-observed-writes/README.md) | Direct assignments, rewritten by a build tool into `set` calls | Writes | Works. 0.8 µs per edit with 40,000 views |
| [013](../013-mixed-calls/README.md) | Helpers taking plain `*T`, rewritten per call site | Writes | Compiled code grows 2^N. Rejected by Tyler as a non-starter |
| [014](../014-snapshot-control/), [015](../015-keyed-list/) | Any plain Zig; the runtime compares state with a kept copy after each event | Size of the state | Correct and simple, but every event pays, including one that changes nothing |

014 and 015 were built as a control, to decide whether tracking mutable
pointers was worth pursuing. They were never chosen as the design. Tyler's
judgement on reading the result: "this feels like we haven't really tried the
right approach." The untried candidate is the one the cache sweep ranked
first: helpers that take a handle and call `set` or `update` on it, with the
field path carried as ordinary data so each helper compiles once.

## Question

Can a helper that edits live state take a handle whose path is runtime data,
so that

1. each helper compiles to one body however many ways it is called,
2. the cost of an event follows what was written and not the size of the state,
3. items in a list are named by a key and survive add, remove and reorder,
4. strings in state cost nothing unless they are assigned,

and what does the author give up compared with plain Zig?

## What to build

Work in this directory. Reuse fixtures; invent nothing that an upstream
project already does.

- **Handle.** One type per value type (`Handle(Task)`, `Handle(Flags)`,
  `Handle(u16)`), holding a store pointer and a path as data. Follow Dioxus
  stores for the path (a short fixed array of small integers plus a length)
  and for waking ancestors, the exact node and descendants on a write.
  Sibling fields of the same type must share one handle type. That is the
  whole point: `flags` and `backup` both give `Handle(Flags)`.
- **Keyed items.** A handle to a list item names it by the author's `id`
  field, not its position. Follow Floem's written rules 5, 6 and 7: readers
  of an item whose key stays present do not rerun on add, remove or reorder;
  readers of the list's shape rerun on any of them.
- **Stale handles.** A handle to a removed item must fail safely and
  visibly, never write to whatever now occupies the slot. The existing Zig
  answers are a generation check (mach, zpool, proof 004) or a lookup by key
  that reports absence (015's `item`). Pick one and say why.
- **Strings.** Add `title: []const u8` to the item. The store owns the bytes.
  Decide and document who frees an old title when a new one is set.
- **Opaque calls.** For code that cannot take a handle, such as
  `std.mem.sort` over the list, compare afterwards over the piece handed out
  only, never the whole model. 014's `leaves` and 015's `commit` are the
  starting point.
- **Direct assignments in handlers** may keep 011's lowering or be written
  as handle calls by hand. Either is acceptable for this trial; say which.

Read tracking for views is out of scope. Write views by hand in the form a
compiler would emit, as 015 does.

## What to run it against

- 013's handlers in [mixed.ui.zig](../013-mixed-calls/mixed.ui.zig), with
  mutating helpers rewritten to take handles.
- The review's three stress cases at eight choices, from
  [growth.py](../../reviews/013-independent/growth.py), rewritten the same way.
- 015's list commands in [list.ui.zig](../015-keyed-list/list.ui.zig).
- The host alias counterexample from 013's tests.
- New commands that set, clear and swap titles.

**Oracle.** The handle build cannot compile as plain Zig, so plain Zig is no
longer the direct oracle. Use the compare-after builds from 014 and 015: run
the plain handlers through them and the handle handlers through the new
store on the same seeded traces, and require equal state and equal view
values after every flush. Compare-after is slow but sees every write, so a
view the handle build fails to wake shows up as a mismatch.

## Pass lines

| Question | Passes if |
| --- | --- |
| Code growth | One compiled body per helper at eight choices, in all three stress cases, counted in debug LLVM IR as the review does |
| Cost follows writes | Editing one item costs within 2× at 1,000 and at 100,000 items |
| Idle cost | An event that changes nothing costs under 0.1 µs at any size |
| Strings | Setting one title costs within 2× at 1,000 and at 100,000 items, and an edit elsewhere costs the same with and without titles present |
| Correctness | Equal to the compare-after oracle on every seeded trace, including list changes and the host alias case |
| Precision | Never more view runs than the 015 build on the same trace |
| List changes | Report the same seven timings as 015's bench at the same three sizes, side by side |
| Author cost | A count: handler and helper lines that differ from the plain Zig version, and helpers that had to be written twice |

Author cost is a number for Tyler to look at, not a pass or fail.

### Note of 2026-12-19, before the first run

Tyler restated the bar in his own words after this table was written. His
words govern where the table disagrees.

- Growth may taper, never run away. "I can totally imagine some kind of
  tapering curve e.g. log-style code expansion. We just can't put ourselves
  in a position where we're always going to be hedging and trying to minimize
  the size of our application in order to avoid this specific penalty." The
  same holds for the cost of an event: "we can pay some kind of cost of growth
  that tapers."
- Edits made the supported way are always caught. Edits that go around it,
  such as swapping two characters inside a string in place, may be missed.
  He said the framework cannot save every author from every mistake. Such
  cases are named and counted. "Would I accept a slightly narrower vision
  that allows us to build applications rapidly in Zig? Also yes."
- A walk of one list when that list's membership or order changes is
  allowed, because Svelte's keyed each block does the same.

Two rows are reworded for reasons found before any code ran.

- **Precision.** Compare-after sees only the net result of an event, so a
  value changed and changed back runs no view there and one view under any
  design that sees each write, Svelte included (014 measured 5,463 runs
  against 013's 5,572 for that reason). The row becomes: the same view
  updates as the compare-after build on every trace, with extra view runs
  reported as a count.
- **Host alias.** A handle cannot see a write through an ordinary pointer.
  The case passes if the host's write goes through a handle. Writing through
  a raw pointer into the store is counted as a rule the author must follow.

## Fail the trial for

- any stale view, or a write through a handle to a removed item landing on
  another item
- a helper body duplicated by provenance, by path, or by live-versus-plain
- an idle event whose cost grows with the state
- a draft or plain value notifying the UI
- needing a rule the author must follow that the compiler or a debug check
  cannot enforce, unless it is named and counted

## Also settle

- **One source, both ways.** Leptos lets a helper accept a plain value or a
  reactive one through a single wrapper type. Try a handle that wraps a plain
  struct with no store behind it. If one helper body can serve live state and
  a local draft through a runtime branch inside the handle, that recovers
  most of what 013 wanted at a fixed cost. Measure the branch.
- **Tables.** Zig's standard hash map keeps a mark for every removed entry.
  015 needed a periodic cleanup costing 0.9 ms at 10,000 items. Prefer
  hanging subscriber lists off the item or the value, as Vue, Preact and
  Svelte do, or a table without marks. Do not ship the cleanup.
- **Planted faults.** At least five deliberate breakages of the new store,
  each of which the tests must catch.

## Not in this trial

Drawing, layout, text input, read tracking by a compiler, nested lists,
more than one list, and state too large to hold in memory. Record anything
noticed about these; do not build for them.
