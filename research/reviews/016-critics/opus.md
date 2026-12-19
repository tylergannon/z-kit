# Critique of the handle design and the native-widget direction

By one critic (Claude Opus 5.5), 2026-12-19. My test programs are in
`critic/` in this copy. Six other critics shared this machine, so my timings
are noisy. I use them only where the gap is ten times or more.

## Verdict

Change direction. Don't stop the project. The handle store is a sound start,
but the record calls the reactive core "close" when it has only been tested
on its easiest shape. I broke it in two ways in an afternoon. The big risk is
the native-widget plan. Others have tried it and stalled: capy in Zig, libui,
and the author of zig-objc himself, who wrote Ghostty's Mac UI in Swift. The
record has spent its evidence on bookkeeping, which costs about a thousandth
of what the toolkit costs. Next, build one ugly, real window with a two-way
text field and a 10,000-row list on AppKit and on a Linux toolkit. Do it
before freezing any interface or tuning the store further.

## What is most likely wrong, biggest first

### 1. The native-widget direction is the real risk, and it is untested

The call picked "templates compile to a renderer, and each platform's backend
makes real widgets". This has been tried many times, and the record cites
none of the attempts that stalled.

- **capy is exactly this plan, in Zig, and it is in the cache.** It is a
  declarative Zig UI library that uses each OS's own widgets and has reactive
  `Atom` values. The record cites it only for returning `*const T`. Its macOS
  backend is 655 lines with one component, `Button.zig`. The Win32 backend is
  2,514 lines, and GTK has 16 component files. The README says it is "NOT
  ready for use in production" and pins Zig 0.14.1. (Read:
  `repos/5c55924b946f89cde1af162b/*/README.md`, `src/backends/*`.) Its
  `Container` has `move` and `resize`, so capy does its own layout and
  places native widgets by coordinates. That is the layout answer the record
  leaves open.
- **libui and libui-ng** are C libraries that wrap native widgets on Cocoa,
  GTK and Win32. Both READMEs still say "mid-alpha" after years of work.
  (Read: `repos/e2b4bd407c387db14797f635/*/README.md`,
  `repos/a1f35823ed3bac2500991698/*/README.md`.)
- **Ghostty.** Its macOS app is 201 Swift files, 39,061 lines, and 65 of those
  files import SwiftUI. The Linux app is a separate 26,590 lines of Zig over
  GTK. (Read: the ghostty tree in the cache. The record had this as
  unchecked.) The person most able to drive AppKit from Zig chose Swift for
  the UI and wrote the UI twice. That is evidence against "write once,
  native, from Zig". It does not prove it impossible.
- **"Native" on Hyprland was assumed to mean GTK.** On this machine, the
  Omarchy app skill says Omarchy's own apps are written in C++ and Qt Quick.
  (Read: the `omarchy-make-app` skill description in this session.) The
  owner's own desktop does not use GTK for its native apps.

**Cheapest test.** Do step 3 of the call's plan first, and keep it small:
one window with a text field bound both ways and a 10,000-row list. Build it
on AppKit via zig-objc and on one Linux toolkit, with no template compiler.
Give it two days and record every surprise. If it takes far longer, that is
the answer.

### 2. The requirements contradict each other, and nobody has chosen

The bar is: anything Svelte can do, a native look on each platform, written
once, plus Asteroids, Super Mario World and Excel. These pull apart.

- Much of Svelte's power is the browser underneath it: CSS, free-form
  layout, transitions, any element you like. Native widgets allow little
  restyling. "Anything Svelte can do" and "looks completely native" conflict
  for any custom-looking UI.
- Two of the three named targets are drawn by hand, not built from widgets.
  Games draw every frame. A spreadsheet grid is normally a custom-drawn view
  (unchecked). Neither is served by "create a native button". The record
  notes this for games (assumption 19). It misses that the spreadsheet has
  the same problem.
- Every cross-platform native-widget kit ends up supporting only what all
  platforms share (wxWidgets, SWT, Xamarin.Forms; unchecked, from memory).
  The owner wants apps that feel at home on each platform. Those two pull
  against each other.

**Cheapest test.** Write down the screens of the first real app the owner
wants. Mark each element as native widget, custom-drawn or platform-specific.
The mix decides the architecture. Today it is decided by what was discussed
on a voice call.

### 3. The store breaks when a toolkit calls back during an update

Native toolkits often fire their "user changed this" signal even when the
program sets the value. I checked GTK 4.24. `set_active`, `set_text` and
`set_value` fired `toggled`, `changed` and `value-changed` immediately,
before returning (Ran: `critic/gtk_probe.py`). With the planned design, a
view sets a widget, the widget fires its signal, and the author's handler
writes state while the view is still running.

I simulated exactly that (Ran: `critic/breaks.zig`, test B2):

- **Debug build:** an assertion fails and the program panics at
  `store.zig:352`.
- **Release build:** no error. State says `n=1` but the screen shows `0`,
  and the queue is empty, so it never catches up. The view was still queued
  while it ran, so `schedule` ignored the new wake-up. The screen stays wrong
  until something else touches that value.

Every two-way binding (text field, checkbox, slider) hits this on Linux. The
record's assumption 15 names two owners of one value as a risk. It does not
notice that the store has no plan for writes made while views run.

**Cheapest test.** Make the planned recording renderer fire the bound
handler at once whenever a property is set, and rerun the 016 traces.

### 4. The safety claims are wider than the code

- **A stale handle reads another item's data.** The record says a handle to
  a removed item "is checked: the write is refused and counted." Reads are
  counted but not refused. I kept a handle to item 1, removed it, flushed,
  then added item 2. The old handle then returned item 2's value, 222, and
  the only sign was a counter (Ran: B1). A handler that holds a handle across
  a removal can quietly act on the wrong row.
- **A fifth unenforced rule.** `Handle.swap` checks only in debug builds
  that both sides are live or both are plain when text is involved
  (`store.zig:363`). In a release build, swapping a store title with a local
  draft's title hands the store a string it does not own, which it later
  frees. That is a likely crash, and it is not among the four rules (Read).
- "No writes while a view runs" is also checked only in debug builds
  (`store.zig:352`). Finding 3 shows what release builds do instead.

**Cheapest test.** Run the existing traces in ReleaseSafe and ReleaseFast
with handles held across removals, and with live-and-draft swaps.

### 5. The reactive core is not close. It is the easy subset

The call concluded the core is "close" and only tuning remains. What 016
covers: one store, one flat list, bools, integers, enums and text, with no
computed values. What it leaves out:

- **No floats, no tagged unions, no arrays.** Asteroids state with `f32`
  positions fails to compile, and so does a spreadsheet cell that is
  `union(enum)` (Ran: `critic/f/floats.zig` and `critic/f/union.zig` give
  "state holds values and text only"). Floats are easy to add. Unions break
  the fixed leaf numbering the whole handle relies on, because each variant
  has a different shape.
- **No nested lists.** A handle is a pointer plus a 16-bit leaf number into
  one record. Lists inside items need a different addressing scheme. That is
  the hard part of Dioxus and Floem stores, and it was not attempted.
- **No derived values or effects.** These are Svelte's `$derived` and
  `$effect`. The flush runs views most recently queued first, with no
  ordering. Once one value is computed from another, the classic signal
  problems arrive: ordering, diamonds (one value read twice along two paths),
  briefly inconsistent values and cleanup. None of these is tested.
- **No threads or async.** Native apps receive network and file results on
  other threads. The store has no lock and no hand-off to the main thread.
  AppKit requires the main thread. The assumption list does not mention this.

**Cheapest test.** Hand-port one real Svelte component that has a
`$derived`, a nested `{#each}`, an `{#if}` that mounts and unmounts, and a
float. Count what breaks.

### 6. The measurements tune the cheap layer

- **Bookkeeping is about a thousandth of the real cost.** In GTK through
  Python, changing one label's text cost about 1 µs, and Python's own call
  overhead is about 0.4 µs. Making a label and appending it to a box cost
  about 17 µs. Measuring the layout of a 10,000-label box cost 83 ms the
  first time and 1.2 ms after one label changed (Ran: `gtk_probe.py`, no
  window shown). The store's 0.7 µs edit is noise next to that. Mounting one
  native row per item, the way the keyed each block does, would cost about
  0.2 s for 10,000 rows. That forces a list that only creates visible rows,
  which is assumption 18, and it changes the list design more than any store
  tuning could.
- **The 0.3 µs append is a best case.** The fast path works only when
  exactly one change happened since the last flush. Two appends in one event
  at 100,000 items cost about 99 µs, against about 10 µs for one. Ten cost
  about 105 µs (Ran: `zig build batch` in `critic/`, median of 7, noisy).
  Pasting rows, "add 3", and undoing a batch all take the slow walk.
- **Removing by key is linear in the list.** `removeKey` scans the order
  array: 22 µs at 100,000 (Ran). A trash icon on a row knows the key, not the
  position, so this is the common way to delete.
- **The "idle" row measures doing nothing.** The `.idle` event is `{}`
  (Read: `bench.zig:25`). Any design that keeps a change queue gets that
  number.
- I did not check the record's claim that random edits slow down only
  because of memory latency (unchecked). It is plausible. It was accepted on
  a voice call ("I believe that") as a change to a pass line. That moves the
  goalposts after the result was seen, which the charter's own rule forbade.

**Cheapest test.** Put the store behind the recording renderer and then one
real toolkit. Report the time per event split into store, renderer calls and
toolkit layout. Set the budget on the sum.

### 7. The author cost is played down

Svelte's selling point is that `count += 1` just works. Under 016 it becomes
`const c = m.field("count"); c.set(c.get() + 1);`. Field names are strings,
which are checked when compiling but which editors cannot complete. Views
must read through handles too, so the "42 of 83 lines" figure understates
the change. Ordinary Zig habits are lost: `for (items) |*t|`, `+=`, slices,
and `std.mem.sort` over items. The open question "rewrite assignments with a
build tool?" is how 011 to 013 began. Answering yes risks walking the same
path back into the rewriter that was just thrown out. This is unchecked
judgement, but the code shows it.

### 8. "Borrowed versus ours" misses the closest relatives

- capy, the closest prior art for the whole direction, appears only as a
  footnote (see 1).
- The planned stack of renderer, shared layout and native widgets is what
  React Native's newer renderer does in C++, with Yoga for layout. That is
  unchecked, from memory, and not in the cache. Its record of trouble with
  text input and list recycling is the most relevant failure history, and
  the record cites none of it.
- "Telling the row block which single change happened" is how native list
  APIs already work: `NSTableView insertRowsAtIndexes`, `GListModel
  items-changed` (unchecked). That is a reason to follow them rather than
  call it ours.
- The record models the renderer interface on Svelte's DOM-shaped custom
  renderer, which has comment nodes, text nodes and first-child queries. A
  backend interface built for native widgets already exists in capy's
  `backend.zig` (create, `Container.add/remove/move/resize`, events). It
  fits better and is in the cache. (Read.)

### 9. The process

- One model wrote the charter, the code, the planted faults and the reading
  of the results. The 20 planted faults test what the author thought of, and
  neither of my breaks was among them.
- A failed pass line was reinterpreted and accepted on a voice call.
- Zig is pre-1.0 and breaks its standard library between releases. capy is
  stuck on 0.14.1 while waiting (Read). A framework passes that churn on to
  every user. The record never weighs it.
- `AGENTS.md` still describes an architecture where the framework draws
  everything. Proofs keep going ahead of the documents, so the next agent
  reads the wrong plan first.

## Assumptions the record does not list

1. Native toolkits do not call back into the app while it is updating them.
   GTK does (finding 3).
2. Every list change comes from one operation per event (finding 6).
3. Reads through a stale handle are harmless (finding 4).
4. State is single-threaded and touched only on the UI thread.
5. Floats, tagged unions and fixed arrays can be added later without
   changing the handle's addressing.
6. The store's cost matters next to the toolkit's cost.
7. "Native" means one fixed toolkit per OS. On Linux it does not (Qt vs
   GTK), and the owner's own desktop uses Qt.
8. Text input is simple. Typing systems for Chinese, Japanese and Korean
   keep half-typed text inside the widget while the user composes. A
   framework that pushes state back into the field during that time breaks
   it. (Unchecked, well known.)
9. Accessibility comes free. It does for native widgets, but not for the
   custom-drawn grid or game surface.
10. Zig's churn is acceptable for the people who will build on this.
11. A two-day spike can show the AppKit path works. Ghostty's 39,000 lines
    of Swift suggest that real polish costs far more.
12. One layout model can sit over AppKit Auto Layout, UIKit and GTK layout
    managers without fighting them.
13. Builds, signing and app packaging for macOS and iOS can be done without
    Xcode project files. (Unchecked.)

## What I ran

| Command (from this copy) | Result |
| --- | --- |
| `cd research/proofs/016-handles && zig build test --summary all` | All pass (7 + 8 + the rest; 25 per README), about 1.9 s |
| `cd critic && zig build test` (Debug) | B1 passes: a stale handle reads `n=222`, the new item's value, with `stale=1`. B2 panics at `store.zig:352` |
| `cd critic && zig build test -Doptimize=ReleaseFast` | B2: `state n=1, screen shows 0, view runs=1, queue empty=true` |
| `cd critic && zig build batch` (ReleaseFast, smp allocator, median of 7, two runs) | At 100,000 items: 1 append about 9.5 µs, 2 appends about 99 µs, 10 appends about 105 µs, `removeKey` about 22 µs. At 1,000: 0.4, 1.2 to 1.7, 9 to 11, 0.4 µs |
| `zig test ... critic/f/floats.zig` and `union.zig` | Compile error: "state holds values and text only, found f32" and "found union.CellValue" |
| `python3 -I critic/gtk_probe.py` (GTK 4.24, connected to the running Wayland session, no window shown) | Signals fired by programmatic set: `toggled`, `changed`, `value-changed`. Python call baseline 418 ns. `set_label` 1,411 ns. Create and append a label: 16.8 µs to a Box, 18.9 µs to a ListBox. `measure` on a 10,000-label box: 83.2 ms the first time, 1.2 ms after one label changed |
| File counts in the cache with `find` and `wc` | capy macOS backend 655 lines, 1 component. Ghostty: 201 Swift files, 39,061 lines, 65 importing SwiftUI. Ghostty GTK apprt 26,590 lines |

My earlier batch run with `page_allocator` gave numbers about 30 times
higher. I discarded it, because that allocator asks the OS for memory on
every allocation.

## What I did not check

- Any Apple platform. I have no Mac. Every AppKit and UIKit claim here is
  unchecked.
- Whether Svelte's custom renderer page says what the record quotes. I did
  not open it.
- React Native's renderer, Yoga, Valdi, Skip, Slint, Qt Quick and Flutter.
  All are from memory.
- The memory-latency explanation for the failed two-times line, for example
  with hardware cache-miss counters.
- 014 and 015 tests, `faults.py`, `growth.py` and the full `zig build time`.
  I reran only 016's tests.
- Whether AppKit setters fire delegate callbacks the way GTK does. I believe
  most do not, so the re-entrancy problem may be Linux-mostly (unchecked).
- GTK numbers without Python in the way. Real per-call costs from Zig would
  be lower, but probably not by a thousand times.
