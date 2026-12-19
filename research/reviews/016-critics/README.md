# Critics on the handle design and the native-widget direction

Run on 2026-12-19. Seven runs were given [one charter](CHARTER.md), each in
its own copy of the merged code. Nobody was assigned a part. An eighth run,
Astra's, was given a [second brief](CHARTER-review.md) after the first one
got its runs stopped. This page combines what came back. It was written by Claude (Fable 5.2), the model that
wrote the code and the [session record](../../sessions/2026-12-19-from-013-to-handles.md)
under review, so read the "where I disagree" section as an interested party's.

## Bottom line

**All five reports say to change direction. None says to continue as
planned, and none says to stop the project.**

They agree on the next step almost word for word: before any more work on
the reactive core, a renderer interface or templates, build one plain real
window from Zig on the Mac and on one Linux toolkit. It should hold a text
field bound both ways, a list of 10,000 rows that creates only the visible
ones, and a button. Time-box it and record every surprise.

They also agree that experiment 016 does not pass. Its charter says the
trial fails on any view left showing old data. The critics found four ways
to leave one, and reads of freed memory besides. Every defect below was
rerun by me on a clean copy and reproduces.

## Who reported

| Run | Model | What came back |
| --- | --- | --- |
| [Neon, default setting](neon-default.md) | Gemini Neon (`gemini-4-neon-low`) | Report and 3 tests |
| [Neon, high effort](neon-high.md) | Gemini Neon (`gemini-4-neon-high`) | Report, 8 tests, a memory and timing program |
| [Opus](opus.md) | Claude Opus 5.5 | Report, 2 tests, timings, a GTK probe |
| [Fable, fresh](fable.md) | Claude Fable 5.2, with none of the session | Report, 4 tests, timings |
| Astra, three runs on the first charter | Astra 6.3 (`gpt-6.3-astra`), high effort | **No report.** 7 tests, 8 probes and a GTK probe |
| Sol | GPT 6.2 Sol, high effort | **No report.** 8 tests |
| [Astra, second brief](astra.md) | Astra 6.3, high effort, writes confined to its own folder | Report and 2 tests |

The first three Astra runs and the Sol run were each stopped part-way by
their provider's automated "possible cybersecurity risk" filter. One
unchanged retry was stopped the same way. The logs show a different last
step each time, so the exact trigger is not known. Their test files survived
and are in [tests](tests).

The first charter asked critics to "break" the code and to write tests that
pass when the bad thing happens, and the runs had no sandbox. The
[second brief](CHARTER-review.md) says what this is: a quality review of the
owner's own research code, whose aim is reactive convenience in Zig without
memory errors. It asks about the correctness and growth of the algorithm and
about the direction. It leaves the hunt for memory-safety defects to a tool
built for that. That run finished normally. Astra did not see the other
reports. Its brief told it only that others had found defects in removed
items, text ownership and running out of memory.

## What the critics broke, and what I reran

All tests are written so that passing means the bad behaviour happened.
To rerun one, copy it beside `research/proofs/016-handles/store.zig` and run
`zig test <file>`. Opus's files expect to sit in a `critic` folder at the
top of the repository and use `zig build test`.

| Defect | Found by | Rerun by me |
| --- | --- | --- |
| Reading through a handle to a removed item returns the data of whichever item now holds that slot. Writes were refused. Reads were only counted | Neon (both), Opus, Fable, Astra, Sol | Yes |
| A view that asks whether a key exists (`has`) is not told when it is added or removed, and shows the old answer for good | Neon high, Astra, Sol | Yes |
| A view that holds a handle to an item is not told when the item is removed | Astra, Sol | Yes |
| A write from inside a running view leaves the screen wrong for good in an optimized build, and crashes a debug build. GTK calls back while a value is being set, so every two-way binding would do this | Opus. Sol found the same through `swap` | Yes |
| Swapping two text fields of one item with a single `set` reads freed memory | Neon high, Fable | Yes |
| The same through `borrow`, and by keeping an item read earlier across a rename | Neon high | Yes |
| Code lent a plain pointer can remove its own item. Its write then lands on the next item to take the slot, and nothing is counted | Astra | Yes |
| Setting an item's `id` through a handle leaves the key and the value disagreeing | Neon high, Astra | Yes |
| Running out of memory while a row mounts loses that row from the screen for good, and leaks a view | Neon high, Astra, Sol | Yes |
| Running out of memory inside `borrow` leaves a later number edit unannounced | Sol | Yes |
| Every event re-checks every key that some view is waiting for. 10,000 waiting views means 10,000 checks on an unrelated edit | Astra, Sol | Yes |
| 1,000 writes to one value read by 1,000 views take a million steps in one event | Astra | Yes |
| Swapping text between a live item and a draft, or between two stores, hands a store bytes it does not own. Only a debug check guards it | Neon default, Opus, Sol | Yes, for two stores |
| A waiting key is never released if its last watcher goes away | Neon high | Yes |
| Decimal numbers, tagged unions, fixed arrays, optional text and nested lists do not compile | Neon (both), Opus, Fable | Read in `store.zig`, not rerun |

Measurements the critics added, rerun by me while the machine was quiet:

| Measurement | Result |
| --- | --- |
| Memory for 100,000 items of 24 bytes with three views each | 76.5 MB, which is 32 times the data, in a million separate allocations |
| Memory still held after shrinking that list to 10 items | 54.9 MB |
| Appending one row in an event, at 100,000 items | 0.5 µs |
| Appending two rows in one event | 133 µs |
| One insert at the front and one append in the same event | 5,500 µs |
| Removing an item by its key | 22 to 26 µs, because the list is searched |

My tests and my 20 planted faults missed all of this. They followed the
paths I had in mind when I wrote the store.

## What Astra's review added

Astra reached the same verdict from a different question: keep handles, but
settle what a view may read, who owns it and when it runs before fixing the
interface. Most of its report is new ground. What I checked is marked.

| Finding | My check |
| --- | --- |
| **The checks cannot tell whether a screen is right.** Every view shows a 16-bit number. A title is shown as a hash with 65,535 possible values, so two different titles can look equal. The count view squeezes the list length into 16 bits, and the benchmark mounts it at 100,000 and 1,000,000 items in an optimized build, where that conversion is not checked. 65,535 means both "missing" and a legal points value. The benchmark compares rows only after the timed rounds and never checks the three whole-screen views | Read `views.zig` 23 to 36, `store.zig` 23, `bench.zig` 46 to 57 and `screen.zig` 24. All as described |
| **`has` has a known answer elsewhere.** MobX's map tracks a question about a key that is not there yet, and drops the tracker when nobody is watching. That covers the `has` defect and the unreleased waiting key above, and it means "waiting keys" is not our invention | Reran Astra's test: `item` shows 1, `has` stays 0. Read MobX `observablemap.ts` 119 to 136 in the cache |
| **128 writes to one value with 64 readers visit 8,192 links for 64 view runs.** Marking a changed field once per event would visit 64 | Reran: `edges=8192 runs=64` |
| **Any list change wakes every reader of length and of any position.** Floem wakes only the positions whose value changed: two for a swap. 015 followed Floem here. 016 does not | Read `store.zig` 604 to 610 and Floem's rule 7 in the cache |
| **Nobody decided what removing and restoring a key means.** Within one screen update the row and its widget survive. Across two updates the row is dropped and built again. A half-typed title would be kept in one case and lost in the other | Read `store.zig` 794 to 808. Not run |
| **Views run in whatever order they were queued.** That is harmless only while no view depends on another. Shared computed values need their own readers, a stale mark and a cycle check. Nested views need parents before children. Vue sorts its queue that way | Read Vue `scheduler.ts` 80 to 87 in the cache. The rest is Astra's reasoning |
| **Native lists reuse row widgets.** GTK, AppKit and UIKit hand the same row widget to a different item as the user scrolls. A late edit event for item A can land on item B unless each binding carries a number and old numbers are ignored | Not opened by me. It matches how those toolkits are documented as far as I know |
| **`swap` and `borrow` lack the debug guard that `set` has** against writing while a view runs | Read `store.zig` 347 to 395. `set` asserts, the other two do not |
| **Other entries marked "ours" have precedents.** Numbering the fields of a nested record: LLVM. Describing a list change as insert, remove or move: the `VecDiff` type in Rust's futures-signals. Compare, copy and free on a text write: GLib's `g_set_str` | Not opened by me. These exist as far as I know |
| **SwiftCrossUI already drives AppKit, UIKit and GTK from one codebase.** Astra suggests trying it with a Zig core first if native feel alone decides | Opened its page. It lists AppKit, UIKit, GTK 4, GTK 3, WinUI and Android backends. Apps are written in Swift. The page says nothing about driving it from another language, so this would be Swift for the screen and Zig for the logic |
| **A handler that reports failure still has its edits shown.** Whether a rejected command commits is undecided | Read `tests_list.zig` 322 to 333. The test asserts exactly that |

Astra also gives a table of what grows with what, for each kind of event,
in [its report](astra.md#5-a-small-event-can-still-walk-the-whole-list). Its
memory estimate is 656 bytes per item with three views, before tables and
allocator overhead. That agrees with the 765 bytes per item measured above.

Its timing rerun matched the write-up's. The slowdown of a random edit in a
large list was already reported there.

## What they agree on

1. **The risk is in the widgets, and no experiment has gone there.** The
   four reports on the first charter put this first or second. Astra puts
   it fourth and still asks for a real-toolkit test before any template
   work. Sixteen experiments measured the
   bookkeeping. Opus measured GTK directly: creating one label costs about
   17 µs, and laying out 10,000 of them costs 83 ms the first time. The
   store's 0.7 µs edit is small beside that.
2. **Earlier attempts at this exact goal exist, some in our own cache, and
   the record did not weigh them.** Capy is a Zig library that uses each
   platform's own widgets with reactive values. Its README says it is not
   ready for production. Its Mac side supports a button, a label and a
   window. It is pinned to Zig 0.14.1. I confirmed each of those in the
   cache. The record cited it for one function's return type.
3. **Ghostty is evidence against the plan, not for it.** Its Mac app is 201
   Swift files and 39,061 lines, 65 of them importing SwiftUI. Its Linux app
   is a separate 26,590 lines of Zig over GTK. It uses the Zig-to-Mac bridge
   for drawing and a few system calls, never for widgets. I confirmed the
   counts. The record had this marked unchecked while the source sat in the
   cache.
4. **The store handles the easy part only.** One flat list, simple values
   and text. No decimals, no tagged unions, no lists inside items, no values
   computed from other values, no view that mounts other views, no threads.
   Calling the core "close" was wrong.
5. **A web-page-shaped renderer interface does not fit native widgets.**
   Svelte's has 19 operations, including comment nodes and "next sibling".
   Its own documentation says two-way binding on elements does not work with
   a custom renderer. I confirmed both in the cache.
6. **The requirements pull against each other.** "Anything Svelte can do"
   leans on the browser's free styling. Games and a spreadsheet grid are
   drawn by hand. Neither is built from native buttons.
7. **The cost to authors is understated.** Half to two thirds of handler
   lines change, views are not counted, and field names are strings that
   editors cannot complete or rename.
8. **One model graded its own work.** It wrote the charter, the code, the
   planted faults and the reading of the results, and it reworded a failed
   line after seeing the number.

## Where they split

| Question | Views |
| --- | --- |
| What to do about native widgets from Zig | Neon high says drop it and pick either Ghostty's split or the framework-draws plan already in `docs/`. Neon default, Opus, Fable and Astra say test it with a small real window, then decide. Astra adds: if native feel is all that matters, try SwiftCrossUI over a Zig core first, and compare the same editor against Capy's approach if writing the screen in Zig matters |
| What to do about the store | Opus calls it a sound start. Astra says keep handles and settle the rules for reading, ownership and run order first. Fable says first build the simpler design the search skipped, where each field holds its own list of readers, as a control. Neon high says port the list trace onto lazily-zig, an existing Zig library, before writing more |
| Why a random edit slows down in a large list | Neon (both) says it is my layout: every item is a separate allocation, and each view looks its item up in a large table on every run. Opus did not check. Fable saw the same effect and did not dispute the cause |
| Whether the size of the benchmarks matters | Fable says no: with native lists nobody mounts 100,000 rows, so the handles-against-compare-after contest was decided on a workload that cannot exist. The others do not go that far |

## What I got wrong in the record

- **"Correctness: pass" for 016.** It fails its own charter.
- **"A handle to a removed item is checked."** Only writes are.
- **"Four rules nothing enforces."** There are at least ten.
- **"What remains is tuning."** See agreement 4.
- **The borrowed-and-ours table.** lazily-zig is in the cache with a keyed
  map that has separate readers for value, membership and order, a tree of
  such maps, computed values, effects and a thread-safe form. The record
  gave it half a sentence. Announcing which single list change happened is
  also how native list controls already work.
- **Taffy.** The cached copy is version 0.17.0 and does mark nodes dirty. I
  checked only its README and reported the claim as unconfirmed.
- **The reworded pass line.** I proposed counting work instead of time after
  the number was in. That is what a pass line exists to prevent.

## Where I disagree, as the interested party

- **The memory figure needs its denominator.** 32 times is for a 24-byte
  item with three views mounted on every one of 100,000 items. Most of it is
  the views. If native lists mount only visible rows, the same argument that
  makes my benchmarks moot shrinks this number too. The memory never being
  given back is a real fault either way.
- **The two-row append is the slow path I had already reported**, as the
  5.5 ms full walk for a reverse. The new and fair point is how easily
  ordinary code falls onto it.
- **The 16-bit view values were a shortcut I chose on purpose**, to keep
  views small. Astra is right that the shortcut went too far: a hashed title
  and a squeezed count mean a wrong screen can pass.
- **Most of the case against native widgets from Zig is marked unchecked by
  the critics themselves.** Nobody ran anything on a Mac. Capy and Ghostty
  show the path is long and that capable people chose otherwise. They do not
  show what happens when it is tried with this design. That is what the
  small real window is for.

## Assumptions none of us had listed

1. A platform widget never calls the app back while the app is updating it.
   GTK does, and it corrected a value it was given before the call returned.
2. How a list change is described decides what the user sees. Astra's probe
   on GTK 4.24: a selected row moved as one operation stays selected. Moved
   as a removal and an insert, the selection jumps to another row.
3. All writes come from one thread.
4. Each event makes at most one change to a list.
5. Memory per item, memory given back, and time to load do not need a line
   to pass.
6. Using native widgets is the same as feeling native. Spacing, menus,
   focus, window behaviour and accessibility decide it as much.
7. Text entry is simple. Keyboards for Chinese, Japanese and Korean keep
   half-typed text inside the widget.
8. "Native on Hyprland" means GTK. Omarchy, a Hyprland desktop, builds its
   own apps in C++ and Qt Quick, by its own tooling's description.
9. An app for the Mac or iPhone can be built, signed and packaged without
   Xcode or Swift.
10. Zig is stable enough for people to build on. Capy is stuck several
    versions back.
11. Compiled code in place of JavaScript removes React Native's problems.
    Its hard problems were in the layer between framework and widgets.
12. Hot reload, which `AGENTS.md` specifies, survives live native widgets.
13. Critics that share a model with the author are independent of it.
14. A row widget shows one item for its whole life. Native lists reuse
    them.
15. A command that reports failure leaves no trace. Today its edits show.
16. A view reads one store. Each store has its own queue.
17. Replies that arrive late, after an undo or a reload, lose to the current
    edit. Nothing orders them.
18. A field's number stays the same when the record's shape changes.

## What nobody checked

- Anything on a Mac or an iPhone. No critic had one.
- Whether Apple's controls call back during a programmatic change, as GTK's
  do.
- The cost of a native call from Zig. Opus's GTK figures went through
  Python.
- Whether lazily-zig or capy actually work on Zig 0.17.1.
- React Native's history, which several critics cited from memory.
- Memory-safety defects beyond those listed. Astra was asked not to look.
  The owner plans to run a dedicated tool for that.
- Astra's claims about widget reuse and text entry on real toolkits. It
  marked them unchecked and so do I.

## Reproduce

Zig 0.17.1. From `research/proofs/016-handles`, with a test file copied in:

```sh
zig test neon_high_break.zig
zig test sol_counterexamples.zig
zig test astra_a_critic.zig
zig test fable_break.zig
zig run -OReleaseFast neon_high_bench.zig
```

`astra_review_test.zig` is written the other way round: it states the
correct behaviour, so its first test fails today and should pass once `has`
is fixed. Copy it to the top of the repository and run
`zig test astra_review_test.zig`.

`astra_b_gtk_selection.py` and `opus/gtk_probe.py` need GTK 4 and its Python
bindings. They open no window.
