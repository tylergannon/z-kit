# Q016 · Can a helper edit live state through a handle and compile once?

**Partly demonstrated. The trial fails its own charter.** A helper that
edits state takes a `Handle(T)` and calls `set` on it. The handle carries
where it points as data, so every helper compiles to one body. An event that
changes nothing costs 0.003 µs at any size. Those two results stand.

Two things fail. A [review by other models](../../reviews/016-critics/README.md) found ways to leave a view
showing old data and ways to read freed memory, and the charter fails the
trial for any stale view. Editing a random item also slows down as the list
outgrows the processor's cache, which fails the charter's "within two times"
line.

This page first said "demonstrated" and "correctness: pass". It was
corrected on 2026-12-19 after that review. The code is unchanged: none of
the defects is fixed yet.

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
  a removed item fails its generation check. A write is refused and
  counted. A read is only counted: it still returns whatever item now sits
  in that slot. That is a defect.
- **A key that a view still waits for** keeps its slot until that view stops
  waiting, so an item that returns is found again. If the last such view is
  unmounted the slot is never released. That is a defect too.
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
| Correctness | **Fails.** The three traces of 4,096 batches agree with plain Zig and with both compare-after builds after every command. The [review](../../reviews/016-critics/README.md#what-the-critics-broke-and-what-i-reran) then found four ways to leave a view showing old data, none of which the traces exercise. The charter fails the trial for any stale view |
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

The review added these, each rerun on a clean copy:

- **Two list changes in one event** take the same full walk as a reverse.
  At 100,000 items one append costs 0.5 µs and two appends cost 133 µs.
- **Removing an item by its key** searches the list: 22 to 26 µs at 100,000
  items.
- **Every event re-checks every key some view is waiting for.**
- **Writes multiply by readers.** 128 writes to one value with 64 readers
  visit 8,192 links to run 64 views.
- **Any list change wakes every reader of the length or of any position**,
  including a swap elsewhere in the list.
- **Memory.** 100,000 items of 24 bytes with three views each take 76.5 MB,
  which is 32 times the data. After shrinking to 10 items, 54.9 MB is still
  held.

## Rules the author must follow that nothing enforces

The charter requires these to be named and counted. This page first counted
four. The review found six more, so there are at least ten.

1. **Do not write through a raw address taken out of a handle.** Zig has no
   private fields. The write lands unseen. [A test records the miss](tests_mixed.zig).
2. **Do not change a string's bytes in place.** It takes a deliberate cast,
   and nothing sees it. [A test records the miss](tests_text.zig).
3. **Do not keep a string read from the store past a later write to that
   same string.** The old copy is freed. This one can crash.
4. **Do not move the store in memory once it holds items.**

Rule 3 is wider than it reads. It also covers a whole item read with `get`
and kept across a rename, and a single `set` that swaps an item's two text
fields. Both read freed memory.

Found by the review:

5. **Do not write from inside a running view.** A debug build stops on
   `set`. An optimized build leaves the screen wrong for good. `swap` and
   `borrow` have no check at all. GTK calls the app back while a value is
   being set, so a two-way binding would break this rule by itself.
6. **Do not read through a handle once its item may have been removed.**
   The read returns the next item to take that slot.
7. **Do not ask `has` inside a view.** The view is not told when the answer
   changes.
8. **Do not change an item's `id` through a handle.** The key and the value
   then disagree.
9. **Do not swap text between a live item and a draft, or between two
   stores.** A store ends up holding bytes it does not own.
10. **Do not remove an item from inside code that `borrow` lent a pointer to
    it.** The write lands on the next item to take the slot.

## Borrowed and ours

| Part | Source |
| --- | --- |
| A handle that carries its position as data, and list operations as store methods | Dioxus stores |
| Lists of readers hanging off each value | Preact, Vue, Svelte |
| Who re-runs when a list changes | Floem's store, rules 5 and 6, without its re-keying when a key field is written. Rule 7 is not followed: Floem wakes only the positions whose value changed, and this store wakes every position reader |
| Refusing a write through a handle to a removed item by generation | mach, zpool, [proof 004](../004-list-identity/README.md) |
| Matching rows by key after a reorder | Svelte's keyed each block |
| The position as one number instead of an array of steps | First marked ours. It is [011](../011-observed-writes/README.md)'s field numbering used while running. A reviewer cites LLVM's `ComputeLinearIndex` for the numbering. Not opened here |
| Telling the row block which single change happened | First marked ours. A reviewer cites the `VecDiff` type in Rust's futures-signals. Not opened here. Native list controls take the same kind of description. Dioxus announces a different extent per list method |
| Keeping a removed key's slot while a view still waits for it | First marked ours. MobX's observable map does this and also drops the tracker when nobody watches, which this store does not. Read in the cache |
| The store copies text it is given and frees what it replaces | First marked ours. A reviewer cites GLib's `g_set_str`. Not opened here |

The review found a precedent for each of the four rows first marked "ours".
One was read in the cache and three are cited and not yet opened. The search
that should have come before building also skipped lazily-zig, a Zig library
in the cache with a keyed map that has separate readers for value,
membership and order.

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

None of this caught what the review found. The tests and the planted faults
followed the paths the author had in mind. The checks are also weaker than
they look. Every view shows a 16-bit number. A title is shown as a hash with
65,535 possible values, so two different titles can look equal. The count
view squeezes the list length into 16 bits. The timing run compares rows
only after the timed rounds and never checks the three whole-screen views.

## Limits

- **Views are hand-written.** There is no compiler step for reads, and
  nothing is drawn.
- **One list per store.** No lists inside items. Text only inside list items.
- **Code that needs the whole list as a plain slice cannot have one.** Items
  do not sit side by side in memory.
- **No computed values**, no views that mount other views, and no views
  that mount and retire by scrolling. Views run in the order they were
  queued, which is safe only while no view depends on another.
- **Simple values only.** Decimal numbers, tagged unions, fixed arrays and
  optional text do not compile.
- **One thread.**
- **Running out of memory** while a row mounts loses that row from the
  screen and leaks a view. Inside `borrow` it leaves a later number edit
  unannounced.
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

The reviewers' tests are in [the review's tests folder](../../reviews/016-critics/tests).
