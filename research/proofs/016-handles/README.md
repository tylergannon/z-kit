# Q016 · Can a helper edit live state through a handle and compile once?

**Demonstrated, with one pre-set line failing as it was worded.** A helper
that edits state takes a `Handle(T)` and calls `set` on it. The handle
carries where it points as data, so every helper compiles to one body. An
event that changes nothing costs 0.003 µs at any size. Text in state is
cheap. Editing a random item slows down as the list outgrows the processor's
cache, which fails the charter's "within two times" line.

The charter, written before any code, is [TRIAL.md](TRIAL.md). The
[session record](../../sessions/2026-12-19-from-013-to-handles.md) tells how
the question arose and what it leaves open. This also answers Q013b.

## What the author writes

```zig
fn mark(f: *d.Flags) void { f.done = true; }          // plain Zig, as in 013
fn mark(f: Flags) void { f.child("done").set(true); } // here, Flags = Handle(d.Flags)
```

`flags` and `backup` both give a `Handle(d.Flags)`, so `mark` is one
function whichever it is handed. A handle can also wrap a plain local value
with no store behind it. The same helper body then serves live state and a
draft, through one branch inside the handle.

| File | What it is |
| --- | --- |
| [store.zig](store.zig) | The handle, the store, keyed items, text, and a stand-in for an each block |
| [mixed.h.zig](mixed.h.zig) | 013's handlers, written with handles |
| [list.h.zig](list.h.zig) | 015's list commands and new text commands, written with handles |
| [titles.ui.zig](titles.ui.zig) | The text commands in plain Zig, as the reference |
| [views.zig](views.zig), [screen.zig](screen.zig) | Hand-written views in the form a compiler would emit |

## How it works

- **A handle** holds a pointer to the value, the record it lives in, the
  number of its first leaf within that record, and a generation number. A
  leaf is one simple value such as a flag or a number. Taking a field adds a
  number worked out at compile time.
- **Readers hang off each leaf** in a linked list. A write walks the list of
  the leaf it changed. There is no hash table on the write path, so nothing
  needs the cleanup that [015](../015-keyed-list/README.md) needed.
- **Reading a whole struct** subscribes to every leaf under it. **Writing a
  whole struct** wakes only the leaves whose values differ.
- **List items live in pooled slots** found by the author's key. A handle to
  a removed item fails its generation check. The write is refused and
  counted.
- **A key that a view still waits for** keeps its slot until that view stops
  waiting, so an item that returns is found again.
- **The store owns text.** Setting a string copies the bytes and frees the
  old ones. Moving or swapping items copies no text.
- **The store announces which single change was made** to the list, so the
  row block handles one insert, removal or swap without walking the list.
- **Foreign code** that needs a plain pointer gets one through `borrow`.
  That one value is compared afterwards.

## Results against the charter

| Question | Result |
| --- | --- |
| Code growth | **Pass.** One compiled body of the helper in all three stress cases at every size tried. 3,882 to 4,010 B of code at eight choices, against 343,580 B under 013. About 450 B per added stage, all of it source the author wrote |
| Idle cost | **Pass.** 0.002 to 0.005 µs from 1,000 to 1,000,000 items. The line was 0.1 µs |
| Cost follows writes | **Fails as worded.** See below |
| Strings | **Fails as worded, for the same reason.** Setting a title costs about 1.5 times a number edit at each size. An edit elsewhere costs the same with and without titles |
| Correctness | **Pass.** Equal to plain Zig and to both compare-after builds after every command, on three traces of 4,096 batches |
| Precision | **Pass as reworded before the first run.** The same view updates. 109 extra view runs on 013's trace and 31 on 015's, all from values written and written back. On 013's trace the count equals 013's own, 5,572 |
| List changes | Reported below |
| Author cost | 42 of 83 lines differ for 013's handlers, and 71 of 104 for the list and text commands. No helper had to be written twice |

Nanoseconds for one event, three views per item, median of seven rounds,
optimized build, one Linux laptop (Ryzen 7 255), Zig 0.17.1:

| Event | 1,000 items | 10,000 | 100,000 | 1,000,000 |
| --- | ---: | ---: | ---: | ---: |
| Nothing changed | 2 | 2 | 3 | 3 |
| A handler writes the value already there | 3 | 3 | 5 | 7 |
| Edit the same item again | 33 | 35 | 31 | 33 |
| Edit a random item | 41 | 148 | 716 | 1,093 |
| Add or remove at the end | 109 | 128 | 319 | 440 |
| Swap two neighbours | 24 | 36 | 131 | 222 |
| Add or remove in the middle | 289 | 2,025 | 22,001 | |
| Add or remove at the front | 502 | 4,831 | 60,405 | |
| Reverse the list | 7,969 | 111,201 | 5,524,155 | |
| Set a title | 63 | 248 | 1,034 | |

For comparison at 100,000 items, plain Zig with no UI takes 10 ns for the
edit, 5 for the append, 11,479 for the middle insert, 23,435 for the front
insert, 3 for the swap and 50,315 for the reverse. The compare-after build
takes 195,000 ns or more for every row of the table.

A helper call through a handle costs 3.8 ns to a live item and to a draft
alike. The same call through a plain pointer costs 1.8 ns.

### The line that fails

The charter asked for an edit to cost within two times at 1,000 and at
100,000 items. A random edit goes from 41 ns to 716 ns.

The work is the same at every size, about ten memory lookups. Editing the
same item repeatedly costs about 33 ns at every size. The slowdown is memory
that is slower to reach when more of it is in use. The curve flattens: 17
times over the first hundredfold growth and 1.5 times over the next tenfold.
Whether that counts as the tapering cost the project can accept is Tyler's
call. Placing an item's views and links together in memory might reduce it.
That was not tried.

### What still grows with the list

- **Reversing or sorting** costs about 0.05 µs per item, because every row
  is matched again by its key. That is no better than 015. Svelte makes the
  same walk on every list change.
- **Inserting at the front** shifts an array, as plain Zig does, at about
  2.5 times the plain cost.

## Rules the author must follow that nothing enforces

The charter requires these to be named and counted. There are four.

1. **Do not write through a raw address taken out of a handle.** Zig has no
   private fields. The write lands unseen. [A test records the miss](tests_mixed.zig).
2. **Do not change a string's bytes in place.** It takes a deliberate cast,
   and nothing sees it. [A test records the miss](tests_text.zig).
3. **Do not keep a string read from the store past a later write to that
   same string.** The old copy is freed. This one can crash.
4. **Do not move the store in memory once it holds items.**

## Borrowed and ours

| Part | Source |
| --- | --- |
| A handle that carries its position as data, and list operations as store methods | Dioxus stores |
| Lists of readers hanging off each value | Preact, Vue, Svelte |
| Who re-runs when a list changes | Floem's store, rules 5 to 7 |
| Refusing a handle to a removed item by generation | mach, zpool, [proof 004](../004-list-identity/README.md) |
| Matching rows by key after a reorder | Svelte's keyed each block |
| The position as one number instead of an array of steps | Ours. It is [011](../011-observed-writes/README.md)'s field numbering used while running |
| Telling the row block which single change happened | Ours. Dioxus announces a different extent per list method, which is the nearest relative in the cache |
| Keeping a removed key's slot while a view still waits for it | Ours |
| The store copies text it is given and frees what it replaces | Ours |

The four "ours" rows have not yet had a search for an existing answer.

## How it was checked

- **25 tests** in three suites.
- **Three seeded traces** of 4,096 batches each: 013's commands beside plain
  Zig, 014 and 013's own rewrite, 015's commands beside 015's own session,
  and 22 list and text commands beside plain Zig.
- **The first test run passed** with totals predicted beforehand. A first-run
  pass proves little, so `faults.py` plants 20 deliberate breakages in the
  store, one at a time. The tests catch every one.
- **The stress cases** give the right views for all 256 inputs.
- **Running out of memory** while setting text leaves the old text in place.

## Limits

- **Views are hand-written.** There is no compiler step for reads, and
  nothing is drawn.
- **One list per store.** No lists inside items. Text only inside list items.
- **Code that needs the whole list as a plain slice cannot have one.** Items
  do not sit side by side in memory.
- **No computed values**, and no views that mount and retire by scrolling.
- **A whole-item write that runs out of memory part way** can leave the
  earlier fields written. `put` in [store.zig](store.zig) writes field by
  field. Only a single text write is tested for this.
- **One machine.**

## Reproduce

Zig 0.17.1 and Python 3 on a 64-bit POSIX host. `growth.py` needs Zig's LLVM
backend and GNU `size`. The timing run needs about 2 GB of memory.

```sh
zig build test --summary all   # 25 tests
python3 faults.py              # 20 planted faults
python3 growth.py
python3 author_cost.py
zig build time
```
