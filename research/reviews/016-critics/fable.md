# Critique of the handle design and the native-widget direction

Critic: Claude (Fable 5.2), 2026-12-19. I am the same model that wrote the
record. Treat my blind spots as shared with the author (see 2.8).

Each claim is marked **Ran**, **Read** or **Unchecked**, as the charter asks.
Paths starting `cache:` are under
`<token-cache>/repos/`.

## 1. Verdict

Change the order of work. Do not continue as planned.

Sixteen experiments have now polished the cheapest part of the project, the
bookkeeping that decides which views re-run. The part that decides whether
the project is possible, real platform widgets driven from Zig, has not been
touched, and the planned next step (a renderer that only writes a log) avoids
it again. A Zig project with the same goal already exists in the cache and
was never weighed. The handle store itself works for the tests its author
wrote, but it holds far less than "anything you can do in Svelte", and I
broke it in four ways in an hour. Build the smallest real AppKit and GTK
screen first, then decide whether the goal survives.

## 2. What is most likely wrong, most important first

### 2.1 The risk is in the widgets, and nothing has measured it

The record calls painting "well-trodden ground" and says that for the
reactive core "what remains is tuning" (section 6.2 and 6.3). Both were said
before the call chose real native widgets. That choice moves the hard work
to a place no experiment has looked.

Evidence:

- **Read.** Capy is "a GUI library for Zig… using native controls from the
  operating system", declarative, with reactive values called `Atom`
  (`cache:5c55924b946f89cde1af162b/…/README.md`, `src/data.zig:153`). It uses
  zig-objc for macOS (`build.zig.zon:7`). Its own table of supported widgets
  shows GTK with 13 of 15, and **macOS with three: Button, Label, Window**.
  Its README says it is "NOT ready for use in production" and is still on
  Zig 0.14.1. That is how far an effort of several years (**unchecked**) at this goal has
  got on the Mac.
- **Read.** Svelte's custom renderer page, the anchor Tyler chose, lists
  what does not work with a custom renderer: "`bind:` on elements" and
  transitions and animations
  (`cache:5c82cad75d9184267683c8e0/…/documentation/docs/*/08-custom-renderers.md:246-247`).
  A text field bound both ways is the first thing a native form needs.
  Svelte's own answer to it is "compile error".
- **Read.** Ghostty, which Tyler cites for feeling native, does the opposite
  of this plan. Its Mac app is 201 Swift files. Its Linux app is about
  26,600 lines of Zig against GTK and libadwaita, with 20 Blueprint files
  (`cache:9b69c30392a5669ceda4ca9a/…/macos`, `src/apprt/gtk`). Blueprint is
  GTK's own template language with property bindings. So is SwiftUI on
  Apple. Each platform already ships a reactive template system. Z-Kit
  would be a third one beside them, not a replacement for an absence.
- **Unchecked.** "Write once, real native widgets" has been tried many
  times (wxWidgets, libui, Xamarin.Forms and MAUI, React Native). From
  memory, the common outcome is a lowest-common-denominator widget set plus
  per-platform escape hatches, and years of bugs in the layer between.

Cheapest test: two days, no framework. From Zig, on AppKit and on GTK: one
window, one text field bound both ways to a string with the cursor
surviving an update, one table of 10,000 rows that creates only visible
rows, one button. Count lines and surprises. If this is painful, nothing in
proofs 001 to 016 matters.

### 2.2 The search for existing answers skipped the goal itself

Tyler's bar: "prove beyond reasonable doubt that there's no existing
solution". The sweep applied that bar to six small decisions inside proof
013. It was not applied to the product.

- **Read.** `research/cache-review/inventory.tsv` lists capy as
  "4 reserve… screened, on demand", libui-ng as reserve, wxWidgets as
  "5 defer… adds no specific retained-state question". The record mentions
  capy once, for one function's return type.
- **Read.** The record marks "Ghostty's macOS app is Swift…" as unchecked.
  Ghostty is in the cache.
- **Read.** The simplest design in the same family was never built as a
  control. Capy's `Atom(T)` and Leptos signals put the list of readers
  inside each field. An author writes `task.done.set(true)` with a real
  field name. A draft is just a struct nobody subscribed to, so one helper
  body serves live and draft with no branch and no path number. This avoids
  two of the four parts the record calls "ours". 016 was compared only
  with compare-after and with 013, both already rejected.

Cheapest test: port 016's two handler files to plain per-field atoms and
rerun the same three traces and `growth.py`. One day.

### 2.3 The store holds one flat list. "Tuning" is not what remains

**Ran** (`crit_t.zig` loop, section 4): the store refuses, at compile time,
a float field, a fixed array, a tagged union, optional text, a slice of
numbers and a nested list. Text is refused outside the list
(`store.zig:408`). Keys must be 32-bit numbers (`store.zig:415`). There is
exactly one list per store.

So today's state is: a few numbers, plus one list of flat records. A file
tree, nested comments, a document, a spreadsheet with formulas, or two lists
sharing items cannot be expressed.

Missing too, and these are the hard parts of every runtime of this kind:

- **Read.** No values computed from other values. No effects.
- **Read.** A view may not write state (`store.zig:352`) and may not mount
  or unmount another view (`store.zig:88`). Both are asserts, which vanish
  in an optimized build. An `{#if}` block is a view that mounts views.
- **Read.** Views re-run in last-woken-first order (`store.zig:95-101`),
  not parent before child. With nesting, a child can run on data its parent
  is about to remove.

The record lists some of this as assumption 6, then tells Tyler the core is
close to done. Those two statements disagree.

Cheapest test: one screen with a tree of nested items, a total computed
from them, and a panel that appears and disappears. See how much of
`store.zig` survives.

### 2.4 The benchmarks answer a question the direction makes moot

The headline is handles against compare-after at 100,000 mounted rows. With
real widgets nobody mounts 100,000 rows. Native tables create the few dozen
on screen (the record's own assumption 18).

At realistic sizes every design tested is thousands of times below one
16,667 µs frame. **Read**, the record's own table: at 1,000 items
compare-after costs 1.9 µs per event and handles 0.04 µs. The choice between
them was made on a workload that cannot exist under the chosen direction.
One native call to set a label's text will likely cost more than either
(**unchecked**).

Costs the record never measured, at the sizes it did use (**Ran**,
`crit_bench.zig`, optimized, best of 7, machine shared with six other
critics so treat as rough):

| What | 1,000 | 10,000 | 100,000 |
| --- | ---: | ---: | ---: |
| Load the list and mount 3 views per item | 0.22 ms | 2.5 ms | 45 ms |
| "Select all": one write per item | 0.03 ms | 0.56 ms | 18 ms |
| The same loop in plain Zig | 0.0002 ms | 0.002 ms | 0.03 ms |

Per-item cost rises with size (28, 56, 182 ns), the same memory effect
that failed the pass line. "Idle costs 0.003 µs" is the cost of testing an
empty queue. It says nothing about the design.

Memory is absent from Tyler's bar and from every table. **Ran**
(`crit_break.zig` test 3): a 40-byte item with three views holds about
1,384 bytes in an arena at 100,000 items. An arena does not reuse freed
blocks, so the true figure is lower. My own sum of the structures is about
700 bytes (**unchecked** arithmetic). Either way it is 17 to 35 times the
data.

Cheapest test: measure one `setStringValue:` and one GTK label update, then
restate every number as a share of a frame.

### 2.5 Four breaks in the store

All **Ran**, `zig test crit_break.zig`, all four tests pass, meaning the
bad behaviour is real.

1. **A kept handle reads another item's data.** Remove item 1, add item 2,
   read through the old handle: it returns `id=2 n=22 title=bob`. The
   record says a stale handle "is refused". Only writes are. A read returns
   a plain value with nothing to tell the caller it is wrong. Any handler
   that keeps a handle across an event (a timer, a network reply) can show
   one row's data in another's place.
2. **Swapping two text fields with one `set` reads freed memory.**
   `c.set(.{ .title = v.sub, .sub = v.title })` leaves `sub` as eleven
   bytes of `0xAA`, the debug allocator's mark for freed memory. In an
   optimized build this is silent corruption. The record's rule 3 says "do
   not keep a string past a later write to that same string". This is a
   different string, and the code looks innocent.
3. **Reading a whole item subscribes to every field.** A view that shows
   `.a` after `item.get()` re-ran after a write to `.g`. Passing a whole
   item to a row component is the normal way to write a list.
4. **A helper that only reads cannot take a constant.** `h.plain(&fixed)`
   fails to compile for a `const` value: "expected type '\*T', found
   '\*const T'". Read helpers need a mutable copy or a second version.

Also **Read**: no locks anywhere in `store.zig`, and the word "thread"
appears in the record once, about AppKit. Zig programs use threads. A
background thread that calls `set` corrupts the reader lists.

And **unchecked**, from memory: GTK emits "changed" synchronously when code
sets a text field. A view that updates the field would then call the
author's handler while a view is running, which trips the assert in 2.3.
This is the two-owners problem arriving through the store's own rule.

### 2.6 The author cost is larger than reported

- **Ran** (`author_cost.py`): 42 of 83 lines and 71 of 104 lines differ.
  That is half to two thirds of handler code, by the author's own count.
- **Read.** Views must read through handles too (`views.zig`), or nothing
  is tracked. View lines are not in the count.
- **Read.** `task.child("flags").child("done").set(true)` against Svelte's
  `task.flags.done = true`. Tyler said to stay "as close to Svelte as we
  possibly can". This is closer to Solid's setter style. The open option
  of rewriting assignments with a build tool is the step that sank 013.
- Field names are strings. Typos fail to compile, but editor completion and
  rename will likely not work (**unchecked**).

Cheapest test: record assumption 3, someone else ports a real small
program. Do it with views included.

### 2.7 The anchor is the least stable of three

**Read.** Svelte's page says "The API may change". Vue has shipped the same
idea as a stable interface for years
(`cache:d75b82d58656beed10e9d58b/…/packages/runtime-core/src/renderer.ts:119-156`),
and so has Solid
(`cache:2ca9b0301f7c880860898ad4/…/dom-expressions/src/universal.d.ts`).
All three need comment or text nodes as place markers and "next sibling"
queries. Those exist because the web frameworks build pages by copying a
template and walking it (**unchecked** for Svelte's reason). A Zig compiler
knows the tree at build time and needs none of that. Copy the idea of a
seam. Do not copy this shape.

### 2.8 The process produces agreement

- The author, the voice assistant that gave "thumbs up", and at least this
  critic are one model. Shared errors will not be found by a debate.
- **Read** (record 4.3): a pass line failed and was reworded after the
  number was seen. The reasoning may be right. The purpose of a pass line
  was to stop exactly that.
- The planted faults were chosen by the author of both the code and the
  tests. They show the tests catch what the author imagined. My four
  breaks were outside that.
- **Read** (`research/README.md`): sixteen proofs, no window on any screen.
  Each one answers the question the previous one raised. Nobody steps back
  to ask whether the cheap part is the risky part.
- `AGENTS.md` and `docs/` still describe a different product.

Cheapest fix: a human who ships AppKit or GTK apps reads section 6 of the
record for one hour.

## 3. Assumptions the record does not list

1. All writes come from one thread.
2. A platform widget never calls back while a view is running.
3. State is a list of flat records with 32-bit keys.
4. Many thousands of views are mounted at once. Native lists contradict it.
5. Memory per item and startup time do not need a pass line.
6. Text is owned by the store. Code that frees its own old string before
   assigning a new one through `borrow` will double free (**Read**,
   `store.zig:264-283`, not run).
7. "Uses native widgets" equals "feels native". Spacing, menus, keyboard
   focus, window behaviour and accessibility decide it as much.
8. Text input methods, accessibility, undo, drag and drop, and menus will
   come free with native widgets. They come free only when the widgets are
   used the platform's way.
9. One person plus AI can maintain three backends as each platform changes
   yearly.
10. Zig stays stable enough. Capy is three versions behind (**Read**).
11. "Native on Hyprland" means something. Hyprland draws windows, not
    buttons. Any toolkit qualifies, so one of three targets does not need
    this architecture (**unchecked**; this machine's own tooling describes
    its desktop apps as C++ with Qt Quick, which I did not verify).
12. Fast rebuilds. Svelte's appeal is partly instant reload. Nothing
    measures the edit-to-screen time here.
13. The comparison baseline is fair. Handles were never raced against an
    existing signals library, only against the project's own rejects.
14. Critics are independent of the author.

## 4. What I ran

From `research/proofs/016-handles` unless noted. Zig 0.17.1.

| Command | Result |
| --- | --- |
| `zig build test --summary all` | all three suites pass, about 2 s |
| same in `014-snapshot-control`, `015-keyed-list` | 11 of 11 and 7 of 7 pass |
| `python3 faults.py` | 20 of 20 caught |
| `python3 growth.py` | one helper body at every size; 3,882 to 4,010 B at eight choices. Matches the record |
| `python3 author_cost.py` | 42 of 83, 71 of 104. Matches |
| `zig build time` (log in `crit_time.log`) | 100,000 items: idle 3 ns, same item 34 ns, random edit 1,062 ns (record: 700), reverse 5.5 ms. Matches within noise from a shared machine |
| `zig test crit_break.zig` (mine) | 4 of 4 pass, showing the four breaks in 2.5 and the memory figure in 2.4 |
| `zig build-exe -OReleaseFast crit_bench.zig && ./crit_bench` (mine) | the table in 2.4 |
| a shell loop compiling one-field variants of an item, file since deleted | the refusals listed in 2.3; `u64` compiles |

The record's numbers are honest. My objection is to what was measured.

## 5. What I did not check

- Anything on a Mac or a phone. No AppKit, UIKit or GTK code was run.
- The web. Every claim about a project not in the cache is from memory.
- zig-objc itself, Taffy, Yoga, hyprtoolkit, React Native's history.
- Whether GTK really fires "changed" on a programmatic set.
- The "about 45 repositories" sweep. I opened five: capy, Svelte, Vue,
  dom-expressions, Ghostty.
- Proofs 001 to 013 and their review.
- The per-field atom alternative. I argue it is simpler. I did not build it.
- An optimized-build run of the freed-memory break.
- Whether my own tests are wrong. Nobody has reviewed them.
