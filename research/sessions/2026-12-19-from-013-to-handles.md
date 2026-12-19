# Session record · from the 013 growth result to handles and native renderers

Written 2026-12-19 by Claude (Fable 5.2, in Claude Code) at Tyler's request,
as the brief for a debate between agents before any further building. He
asked for a full account of the conversation, the experiments and the
decisions, and for the paths into future work that were traced but not
decided.

This is a record of one working session. It is not an architecture decision.
The [ledger's rule](../README.md) still holds: every design choice in a proof
is disposable.

## How to read this

- **Corrections after review**, just before section 1, lists what a later
  review overturned. Read it first.
- **Sections 1 and 2** are the short version and the bar Tyler set.
- **Section 3** tells the session in order, with his words quoted.
- **Section 4** gives each experiment's result with its numbers.
- **Section 5** separates what Tyler decided from what Claude recommended.
- **Section 6** records a voice call that traced where the work goes next.
- **Section 7** lists the assumptions a debate should attack.
- **Sections 8 to 10** are the limits, how to rerun everything, and a glossary.

Three kinds of statement appear, and they are marked:

- **Measured** means a command was run in this session and the number is its
  output. All timings are from one laptop (Ryzen 7 255, Linux, Zig 0.17.1,
  optimized build, median of seven rounds).
- **Read** means a source file was opened and the passage checked.
- **Unchecked** means it was said, relayed or recalled, and nobody verified it.

Some of Tyler's words are paraphrased where the original was stronger than
suits a public repository. Quoted text is verbatim, except that quotes from
the voice call come from a speech recognizer and may contain misheard words.

## Corrections after review

Added later on 2026-12-19. This record was the brief for a review by other
models. [Five reports came back](../reviews/016-critics/README.md) and all five say to change direction.
The record below is left as it was written, so it still shows what was
believed when the review began. Each passage the review overturned carries a
note marked "Corrected". The corrections, most serious first:

1. **016 does not pass on correctness.** Section 4.3 reports the traces
   agreeing with plain Zig. The reviewers found four ways to leave a view
   showing old data, and ways to read freed memory. The charter fails the
   trial for any stale view. Claude reran every one on a clean copy.
2. **"What remains is tuning" was wrong.** Section 6.2 gave that answer for
   the reactive core. The store covers one flat list of simple values and
   text. It has no computed values, no views that mount other views, no
   decimals or tagged unions, and no rule for the order views run in.
3. **A handle to a removed item is checked only for writes.** A read
   returns whatever item now sits in that slot.
4. **The unenforced rules number at least ten, not four.** They are listed
   in [016's write-up](../proofs/016-handles/README.md#rules-the-author-must-follow-that-nothing-enforces).
5. **The tests could pass a wrong screen.** Views show 16-bit numbers. A
   title is shown as a hash with 65,535 possible values, and the count view
   squeezes the list length into 16 bits.
6. **The four parts marked "ours" each have a precedent.** MobX keeps a
   tracker for a key that is not there yet, read in the cache. LLVM, Rust's
   futures-signals and GLib are cited for the other three and not yet
   opened. lazily-zig, a Zig library in the cache with a keyed map and
   computed values, got half a sentence in section 3.3 and deserved a
   comparison.
7. **Two things marked unchecked or unconfirmed were sitting in the cache.**
   The cached Taffy is version 0.17.0 and does mark nodes dirty. Ghostty's
   Mac app is 201 Swift files and its Linux app is a separate 26,590 lines
   of Zig over GTK. It uses the Zig-to-Mac bridge for drawing and system
   calls, never for widgets.
8. **Capy was under-weighed.** It is a Zig library with the same goal:
   each platform's own widgets with reactive values. Its README says it is
   not ready for production, its Mac side has a button, a label and a
   window, and it is pinned to Zig 0.14.1. Section 3.3 cited it for one
   function's return type.
9. **Svelte's renderer interface fits native widgets less well than section
   6.6 suggests.** It has 19 operations, including comment nodes and "next
   sibling". Its documentation says two-way binding on elements does not
   work with a custom renderer.
10. **The pass line for "cost follows writes" was argued after the number
    was in.** Section 4.3 proposes counting work instead of time. The line
    failed as written, and that is how it should be read.

The review also lists eighteen assumptions that section 7 does not.

## 1. The short version

Pull request #4 merged thirteen research proofs. The last one, 013, let an
ordinary Zig helper such as `fn complete(task: *Task)` edit live UI state by
rewriting the helper at build time. An independent review found that eight
independent two-way choices along a call chain made Zig compile 256 copies of
one helper, about 343 KB of code. Tyler judged that this invalidates the
finding until solved.

The session then did five things.

1. **Mapped what was borrowed and what was invented.** A sweep of the token
   cache (315 inventory rows screened, about 45 repositories read) found that
   the four decisions behind the growth have no precedent in any cached
   project. The real invention was the goal itself: an ordinary mutable
   pointer into observed state.
2. **Showed by argument that the growth is a floor.** A helper cannot accept
   both live and plain pointers, contain no runtime test, and compile to one
   body. Only two of the three are possible.
3. **Built a control (014).** Run the plain handler, then compare the state
   with a kept copy. It passes 013's own tests with one compiled body. Its
   cost grows with the size of the state.
4. **Extended the control to lists (015).** Items can be added, removed and
   reordered, each view following its own item by a key.
5. **Built the handle design (016)** after Tyler concluded that compare-after
   was not the right approach. A helper takes a small handle and calls `set`
   on it. Each helper compiles once, an idle event costs 0.003 µs at any
   size, and text in state is cheap.

A voice call then traced the next steps. Tyler wants user interfaces made of
each platform's real native widgets, written once. The anchor is the shape of
Svelte's experimental custom renderers: a small set of operations to create,
insert, remove and update nodes, with one backend per platform.

## 2. The bar Tyler set

These are his words from the session, in the order he said them.

On the 013 growth result:

> This is the thing that worries me. To me, this 100% invalidates the
> findings until solved.

On inventions:

> Anything that we invent, we need to prove beyond reasonable doubt that
> there's no existing solution we can use, and then once having done that, we
> should make sure we own the pros and cons, risks and rewards.

On the target, relayed through the side chat's handoff notes:

> we don't have to be able to rewrite UNREAL engine using this framework but
> we should definitely be able to rewrite Asteroids or Super Mario World or
> Excel.

Later, in this session, widening that:

> I mean I named those games but honestly we should really be able to do
> anything you can do in Svelte. That doesn't mean we have the bandwidth to
> reinvent all their effects and stuff, it just means we really have to
> DEMAND an architecture that doesn't give us geometric machine code growth
> (or even polynomial > 1) nor force us to accept a `O(N)` update complexity
> for every single event, unless the slope of that line is acceptably low.
> Not unless Svelte and others are doing that too?

On how strict to be:

> okay let's be more strict about this. it's a performance thing. And I
> don't know how to express it in more tangible terms than that. I can
> totally imagine some kind of tapering curve e.g. log-style code expansion.
> We just can't put ourselves in a position where we're always going to be
> hedging and trying to minimize the size of our application in order to
> avoid this specific penalty.

On cost per event: "Yes. Although again, we can pay some kind of cost of
growth that tapers."

On catching every edit. He said the framework cannot protect every author
from every mistake, gave the example of someone indexing into a string and
swapping two characters, and asked whether that matters as much as a UI
control reporting a new value back to the engine. Then:

> Do I want to be able to capture every single possible edit?
> Yes.
> Would I accept a slightly narrower vision that allows us to build
> applications rapidly in Zig?
> Also yes.

On how to report to him. He said he did not know what "lines and rows"
meant, that "pictures are good!", and, when a charter written by another
session was relayed in its own shorthand, that it felt like "a game of
telephone" and he did not know what the claims meant. Reports to him should
use plain words, define terms, lead with the biggest risk, and draw things.

Claude's restatement of the bar, which he did not correct:

- Code size and the time for one event may grow as an app grows, on a curve
  that flattens. They may not grow in step with the app.
- Edits made the supported way are always caught. Edits that go around it
  may be missed, and each such case is named and counted.

## 3. The session in order

### 3.1 "Check out the recent merge into main"

Tyler asked Claude to read the merge and talk about the work. Claude read
PR #4 (commit `1c50bb3`, research only, 164 files) and summarized the arc:
proxies and escapes (001 to 003), lists and compilation (004 to 007), the
Relay task board and its counterexample (008 to 010), and compiler-observed
writes (011 to 013).

Claude named two live problems from 013 and its reviews. First, a host can
pass a live row as a plain pointer, so the data changes and a badge stays
stale. Second, the code growth. Claude also noted that the experiments had
drifted from the locked documents: `AGENTS.md` describes a `.zvelte` to
`.zig` compiler with a host-owned `SignalStore`, while the experiments use
ordinary `.ui.zig` source with a rewriter.

Claude called the growth result "adversarial", meaning every combination had
been made reachable on purpose. Tyler replied that this was exactly what
worried him.

### 3.2 A picture of the solution and a map of borrowed versus invented

He asked for a visualization of the current solution, and for a map:

> Somewhere we adopted a code generation mechanism that zigged when it should
> have zagged (no pun intended). So I'd like for you to spend some time
> mapping out where it feels our code is relying on the wisdom of other
> projects vs inventing things.

Claude drew the growth (an interactive picture of helper copies doubling per
choice) and traced the cause to three steps that compound.

1. **011 put the field path in the type.** `Ref(T, comptime path)` makes
   `flags` and `backup` different types even though both hold a `Flags`.
2. **012 rewrote helper signatures to take that type**, so a helper's body
   depends on the path.
3. **013 added a second kind of target and forbade a runtime choice.** Its
   charter lists "a runtime decision between plain and reactive code" as a
   failure condition. That constraint was ours. No upstream project holds
   itself to it.

With two possible types per pointer parameter and no runtime branch, the
count of compiled bodies is two to the power of the number of parameters.

Claude's first map, from six projects, marked six decisions as invented. It
also corrected the cache's location: the path Tyler gave does not exist, and
the pointer file under `.agents/` resolves elsewhere.

### 3.3 "Sweep the cache first"

Four searches ran across the whole token cache. Claude opened about 25 of the
reported passages itself. The verdict on each invented decision:

| Decision in 013 | Precedent in the cache | Verdict |
| --- | --- | --- |
| Field path in the reference's type | Qt's `QObjectBindableProperty`, and reportedly Druid's lenses. Each hands consumers an erased handle | A known pattern, used without its safeguard |
| Rewriting helper bodies and signatures per call site | None. Svelte's v5 migration guide says compile-time analysis "could break in subtle ways" once code moves into a function, and Svelte 5 went to runtime | Ours. The nearest relative was abandoned |
| Static dispatch between live and plain targets | None. Leptos `Signal<T>` exists to accept "T or any reactive value" without a generic parameter | Ours |
| Duplicating the rest of a function at a mixed choice | None in any reactive compiler. Roc caps code growth explicitly | Ours, and it serves only the row above |
| A closed grammar to stop pointers escaping | None in Zig, C, C++, Go or Odin | Ours |
| The plain-Zig build as the test oracle | React Compiler's Sprout harness compares outputs of original and transformed code | Adopted. Claude had wrongly called it invented |

The finding that mattered most: nobody has a grammar like ours because
nobody, in a language without a borrow checker, hands application code a
mutable pointer into observed state.

- capy (Zig) returns `*const T` from its list.
- lazily-zig (Zig) takes the new value by copy in `set`, compares, notifies.
- mach (Zig) panics on a stale generation.
- EnTT (C++) fires update listeners only through `replace` or `patch`.

So the invention was the authoring goal. The rewriter, the specialization
and the grammar all follow from it. The original proposal in
[zig-ui.md](../../docs/architecture/preliminary/zig-ui.md) did not ask for
it. It says to reject escaping mutable pointers, edit an isolated draft, and
give live references a checked handle. Proofs 012 and 013 drifted from the
proposal.

The sweep ranked the existing designs that fit Zig:

1. **Dioxus stores.** The path is a fixed array of sixteen `u16` steps. A
   write wakes the exact node, deep readers above it and everything below.
   Helpers take an erased `WriteStore<T>`, so they compile once.
2. **Floem's store.** The best written rules for lists: keyed rows, with
   separate readers for value, membership and order. Its unerased handle
   types nest per path, which is the shape that hurt 013, so take the rules
   and not the type structure.
3. Salsa-style per-field revisions with a Qt-style address table.

Limits Claude stated at the time: the cache lacks Vue's reasons for dropping
its transform, the Compose compiler source and GPUI. Absence means absent
from this cache.

### 3.4 "Is there an experiment … that might prove that the idea is VERY hard?"

Tyler asked this carefully:

> it sounds like our "track mutable pointers" idea is kind of hard. This
> feels like a difficult question I'm about to ask you, please consider it
> and answer as carefully as you can. Is there an experiment we can run that
> might prove that the "track mutable pointers" idea is VERY hard and
> therefore should not be pursued?

Claude's answer had three parts.

**What an experiment can show.** A failed attempt proves only that the
attempt failed. An experiment can show an idea is impossible under stated
rules, that it costs at least some amount, or that something cheaper
delivers the same thing. "Should not be pursued" rests mostly on the third.

**The static version needs no experiment.** Take one helper, called once
with a pointer into the store and once with a pointer to a local. The first
call must notify and the second must not. One compiled body with no runtime
test does the same thing both times. So only two of these three can hold:

1. The helper accepts both kinds of pointer.
2. There is no runtime test.
3. There is one compiled body.

013 chose the first two, so the number of bodies is at least the number of
reachable live-or-plain combinations. The 256 in the review's "draft" case
is that floor. The 256 in its "paths" case came from the path being in the
type and was avoidable. Claude added, from memory and unchecked, that exact
pointer analysis is undecidable (Landi 1992, Ramalingam 1994).

**The runtime version survives the argument.** Drop rule 2 and a helper
could keep a plain `*T` and one body, with each write asking the store
whether the address belongs to it. Garbage collectors do this. It would be a
second invention with known costs.

**The experiment proposed.** Do not build the tracker to prove it should not
be built. Build the cheap alternative as a control, with the passing lines
fixed first: it passes 013's comparison, needs one body, and costs under a
budget. Claude proposed 1 ms at 10,000 rows. Tyler did not change that
number.

### 3.5 "Build and run"

Claude built [014](../proofs/014-snapshot-control/README.md). Results are in
section 4.1. By the lines set beforehand, pointer tracking is dominated on
the write side.

### 3.6 "what's the upshot here?"

> what's the upshot here? We are feeling like we have an algorithm that
> scales to proper UI scale? sorry I don't really know what your lines and
> rows really mean. But if someone wanted to have several thousand UI
> elements all reacting to changes in an application state distributed
> around a few places, where would we be WRT the work you've seen adn done?
> pictures are good!

Claude answered: yes for the bookkeeping, not yet for a whole UI. It reran
011's scale test for numbers in his terms (measured):

| Situation | Views that re-run | Time |
| --- | ---: | ---: |
| One item changes, 40,000 views mounted | 2 | 0.8 µs |
| A value every view shows changes, 4,096 views | 4,096 | 0.45 ms |
| The same with 20,000 views | 20,000 | 3.1 ms |

The cost follows how many views a change affects, not how many exist. Claude
listed what was not established: nothing is drawn, lists could not grow or
shrink, and items held only simple values.

### 3.7 "Test list changes"

Claude built [015](../proofs/015-keyed-list/README.md). Results are in
section 4.2. Along the way it found that Zig's standard hash table keeps a
mark for every removed entry, which made list churn ten times slower until a
periodic cleanup was added.

### 3.8 A side chat, then the handoff

While this session was compacting its context, Tyler talked with a second
Claude session. That session left two files, a handoff note and the charter
for experiment 016. This session did not witness that conversation. The
note recorded, as quotations:

- On the 013 approach as a whole: "This is a non-starter."
- On compare-after: "this feels like we haven't really tried the right
  approach."
- On a risk listed low in a report: "this is sort of buried in the
  footnotes".

The reasoning recorded there: compare-after pays on every event in
proportion to the size of the state, Svelte does not, and the handle design
that the sweep ranked first had never been built. The note also recorded
thoughts about the target applications. Games barely need reactivity since
nearly everything changes each frame, so they test a per-frame draw path
that does not exist yet. For a spreadsheet, the reactive state should hold
only the visible window of cells, with the sheet in an ordinary structure
outside.

The handoff note is not kept in the repository. Its facts are in this record
and in the three proofs' write-ups.

### 3.9 The charter, and the misunderstanding

Claude relayed the charter and said two of its pre-set passing lines should
be fixed before the first run. Tyler did not follow the shorthand. Claude
explained: a "pass line" is the result written down beforehand that will
count as success, so that the goalposts cannot move after the numbers are
seen. Claude also restated the question in his terms and checked what Svelte
does, from its source in the cache (read):

- **Code size.** No growth. Svelte tracks writes while the program runs, so
  each function compiles once.
- **Editing one thing.** The cost follows what was written and which views
  depend on it. An event that changes nothing costs nothing.
- **Adding, removing or reordering list items.** Svelte's keyed each block
  walks that whole list once per change.

He then tightened the bar as quoted in section 2. Claude took his reply as
the go-ahead for 016 and said so.

### 3.10 Building 016

Claude recorded his bar in the charter as a dated note before any code ran,
with the two reworded lines, then built the handle store, ported the
handlers of 013 and 015 to it, and tested it beside the earlier builds.

Three things happened during the build that a reader should know.

- **The first test run passed with predicted numbers.** Claude had written
  the expected totals for 013's trace into the test before running it: the
  handle build should run exactly the views that 013's own rewrite runs,
  5,572, which is 109 more than compare-after. It did. Because a first-run
  pass proves little, twenty deliberate faults were then planted in the
  store, one at a time, and the tests caught every one.
- **A real defect was found by timing, and fixed.** Appending one item to a
  list of 100,000 cost 589 µs, because the stand-in for an each block walked
  the whole list on every change. The store knows which single change was
  made, so it now says so, and an append costs 0.3 µs. Sorting and reversing
  still walk the list.
- **One pre-set line fails as it was worded.** See section 4.3.

### 3.11 The voice call

After reading the report's summary, Tyler called. The call is recorded in
section 6. It ended with the request that produced this document:

> Kind of want to have a debate between you and some other agents. Before we
> really start moving forward. I just want to try to de-risk and look for
> any assumptions that we are missing.

## 4. The experiments

### 4.1 Proof 014 · compare after each event (a control)

**What it is.** A session runs the author's handler as ordinary Zig on the
live state, then compares the state with a kept copy, field by field, and
tells the runtime which values changed. The whole mechanism is 72 lines on
top of the unmodified 011 runtime. The handlers are 013's own file, compiled
without any rewriting.

**Results (measured).**

- On 013's trace of 4,096 random batches: the same 5,296 view updates as
  013, with 5,463 view runs against 013's 5,572.
- The review's three stress cases at eight choices: one compiled body each,
  about 1.7 KB of code, against 343,580 B and 142,718 B under 013. The
  review's own numbers reproduce exactly on this machine.
- The host alias case that 013 left stale updates correctly.
- Nine things 013's grammar refuses pass a second 4,096-batch trace,
  including `std.mem.swap`, `std.mem.sort`, a pointer saved between handlers
  and a helper chosen while running.
- Five planted faults were each caught.

Cost of one event that edits one item:

| Items | 6-byte items | 256-byte items | 013 |
| ---: | ---: | ---: | ---: |
| 10 | 0.12 µs | 0.16 µs | 0.11 µs |
| 1,000 | 1.1 µs | 3.9 µs | 0.2 µs |
| 10,000 | 10 µs | 48 µs | 1.4 µs |
| 100,000 | 89 µs | 1,184 µs | 2.2 µs |

That is about 1 ms per 25 MB of state, on every event, whether or not
anything changed.

**What it settled.** Tracking mutable pointers at build time buys nothing on
the write side that this simple design does not also deliver, below roughly
25 MB of state.

**Why it is not the design.** Every event pays in proportion to the size of
the state. Svelte does not.

### 4.2 Proof 015 · lists that grow, shrink and reorder (still compare-after)

**What it is.** After each event the live list is matched against the kept
copy by an `id` field the author supplies. A view names an item by that id,
never by where it sits. Handlers use `std.ArrayList` directly. The matching
follows Svelte's keyed each block. The rules for who re-runs follow Floem's
store.

**Results (measured).**

- 4,096 random batches of 17 commands against plain Zig: 14,209 view runs
  for 11,459 view updates. Of the runs that changed nothing, 2,749 were two
  views that read the list's shape and one was a value changed back.
- Reordering runs no item's view. Inserting mounts one row. A view bound to
  one item follows it through moves, reports its removal, and finds it again
  after an undo.
- Seven planted faults were each caught.

Cost of one event with three views per item, rerun on 2026-12-19:

| Event | 1,000 | 10,000 | 100,000 |
| --- | ---: | ---: | ---: |
| Nothing changed | 1.9 µs | 19 µs | 195 µs |
| Edit one item | 2.1 µs | 20 µs | 196 µs |
| Add or remove at the end | 3.3 µs | 29 µs | 321 µs |
| Add or remove in the middle | 5.1 µs | 53 µs | 1,133 µs |
| Add or remove at the front | 6.5 µs | 69 µs | 1,384 µs |
| Swap two neighbours | 2.9 µs | 30 µs | 319 µs |
| Reverse the list | 13 µs | 230 µs | 4,663 µs |

**The hash table finding.** `std.HashMap` marks a removed entry and never
clears the mark. With items coming and going, a front insert at 1,000 items
cost 70 µs where it should cost 7. 015 rebuilds its tables after enough
removals, which itself takes 0.06 ms, 0.9 ms and 8.2 ms at the three sizes.
The 011 runtime has the same weakness, and no earlier test exercised it.
Vue, Preact and Svelte avoid the problem by hanging the list of readers off
the value. `std.ArrayHashMap` removes without marks (read).

### 4.3 Proof 016 · handles

**What it is.** A helper that edits state takes a `Handle(T)` and calls
`set` on it:

```zig
fn mark(f: *d.Flags) void { f.done = true; }          // plain Zig, as in 013
fn mark(f: Flags) void { f.child("done").set(true); } // 016, Flags = Handle(d.Flags)
```

The handle carries where it points as data, so `flags` and `backup` both
give the same type and `mark` compiles once. A handle can also wrap a plain
local value with no store behind it, so the same helper body serves live
state and a draft through one branch inside the handle.

**Results against the charter (measured).**

| Question | Result |
| --- | --- |
| Code growth | One compiled body of the helper in all three stress cases at every size. 3,882 to 4,010 B at eight choices, against 343,580 B. Size grows only with the source the author writes |
| Idle cost | 0.002 to 0.005 µs from 1,000 to 1,000,000 items. The line was 0.1 µs |
| Cost follows writes | **Fails as worded.** See below |
| Strings | Setting one item's text costs about 1.5 times a number edit at each size. An edit elsewhere costs the same with and without text present |
| Correctness | Equal to plain Zig and to both compare-after builds after every command on three traces of 4,096 batches. **Corrected:** this fails. Reviewers found stale views the traces never exercise. See correction 1 |
| Precision | The same view updates. 109 extra view runs on 013's trace and 31 on 015's, all from values written and written back. On 013's trace the count equals 013's own, 5,572 |
| Author cost | 42 of 83 handler lines differ for 013's handlers, and 71 of 104 for the list and text commands. No helper had to be written twice |

Cost of one event at 100,000 items, in µs:

| Event | Handles | Compare-after (015) | Plain Zig, no UI |
| --- | ---: | ---: | ---: |
| Nothing changed | 0.003 | 195 | n/a |
| Edit the same item again | 0.03 | 196 | 0.003 |
| Edit a random item | 0.7 | 196 | 0.01 |
| Add or remove at the end | 0.3 | 321 | 0.005 |
| Swap two neighbours | 0.13 | 319 | 0.003 |
| Add or remove in the middle | 22 | 1,133 | 11 |
| Add or remove at the front | 60 | 1,384 | 23 |
| Reverse the whole list | 5,500 | 4,663 | 50 |
| Set an item's text | 1.0 | not possible | n/a |

**The line that fails.** The charter said an edit must cost within two times
at 1,000 and at 100,000 items. Editing a random item costs 0.04 µs at 1,000,
0.15 µs at 10,000, 0.7 µs at 100,000 and 1.1 µs at 1,000,000. The work is
the same at every size, about ten memory lookups. Editing the same item
repeatedly costs 0.03 µs at every size. The slowdown is memory that is
slower to reach when more of it is in use. Claude's reading is that this is
the tapering growth Tyler said he could accept, and that the line should
count work and not elapsed time. On the call he said "I believe that". That
is recorded here as his reaction, not as a signed-off change to the charter.

**What still grows with the list.** Reversing or sorting costs about 0.05 µs
per item, because every row is matched again by key. That is no better than
015 and is the walk Svelte makes on every list change. Inserting at the
front shifts an array, as plain Zig does, at about 2.5 times the plain cost.

**Rules the author must follow that nothing enforces.** The charter requires
these to be named and counted. There are four.

1. Do not take the raw address out of a handle and write through it. Zig has
   no private fields. The write lands unseen. A test records the miss.
2. Do not change a string's bytes in place. It takes a deliberate cast, and
   nothing sees it. A test records the miss. This is Tyler's character-swap
   example.
3. Do not keep a string read from the store past a later write to that same
   string. The old copy is freed, so this can crash and not only go stale.
4. Do not move the store in memory once it holds items.

A handle to a removed item is checked: the write is refused and counted.
**Corrected:** a read through such a handle is only counted and returns the
slot's next occupant. The four rules above are at least ten. See corrections
3 and 4.

**Where each part comes from.**

| Part | Source |
| --- | --- |
| A handle that carries its position as data, and list operations as methods on the store | Dioxus stores (read) |
| Lists of readers hanging off each value | Preact, Vue, Svelte |
| Who re-runs when a list changes | Floem's store, rules 5 to 7 (read) |
| Refusing a handle to a removed item by a generation number | mach, zpool, proof 004 |
| Matching rows by key after a reorder | Svelte's keyed each block (read) |
| The position as one number instead of an array of steps | Ours. It is 011's field numbering used while running |
| Telling the row block which single change happened | Ours. The same idea exists in Rust's futures-signals as `VecDiff` (unchecked, from memory, not in the cache). Dioxus announces a different extent per list method, which is the nearest cached relative |
| Keeping a removed key's slot alive while a view still waits for it | Ours |
| The store copies text it is given and frees what it replaces | Ours |

By Tyler's bar, the four "ours" rows each still owe a search for an existing
answer and a written account of their costs. **Corrected:** the review found
a precedent for each. See correction 6.

## 5. Decisions and positions

### What Tyler decided or said, in this session

- The 013 growth "100% invalidates the findings until solved".
- Inventions must be shown to have no existing alternative, and then owned.
- Sweep the cache before anything else. Then build the control. Then test
  list changes. Then build handles.
- The bar in section 2.
- Write this record, then merge the session's work to main by a pull request
  and a squash merge.

### What was relayed from the side chat, unwitnessed

- The 013 approach is "a non-starter".
- Compare-after is not the final design. It stays as a control and as the
  reference other designs are tested against.
- Targets: Asteroids, Super Mario World, a spreadsheet.

### What Claude recommended, which is not a decision

- Narrow "invalidates" to proofs 012 and 013 as a direction. The
  notification model from Leptos and the plain-Zig oracle still stand.
- Treat the failed two-times line as memory latency and reword it to count
  work.
- Do not port Taffy to Zig now. Wrap it first, if it is used at all.
- Do not freeze the authoring API until one small real application runs end
  to end.
- Define the renderer interface against AppKit and GTK together, not AppKit
  and UIKit, because the Apple pair are close cousins and will hide
  assumptions.

### What nobody has decided

- The handle API's names and shape. `child("flags")` is a placeholder.
- Whether direct assignments in handlers get rewritten by a build tool, as
  in 011, or are written as handle calls by hand, as in 016.
- How views get written. Every view in 014 to 016 is hand-written or lowered
  by 013's tool.
- How this relates to `AGENTS.md`, which still describes `.zvelte` files and
  a `SignalStore`.
- Anything about rendering.

## 6. The voice call · where the work goes next

This section comes from a speech-recognition record of a call between Tyler
and a voice assistant that shares this session's context. Nobody typed it or
checked it. Paths were traced. Nothing here was built, and Tyler said
plainly that these are directions and not commitments.

### 6.1 Is the direction good?

He asked for a thumbs up or down before reading the report in depth. The
answer was thumbs up, mostly: both hard demands are met, everyday edits beat
compare-after by a factor of several hundred, a whole-list reverse is no
better, and nothing has been drawn yet.

He noted that 5,500 µs is 5 ms. He accepted the explanation of the failed
line ("Okay. Okay. I believe that.").

### 6.2 Fix the rules now and tune later?

He asked whether the project is near the point where it could settle the
rules and the API, accept this level of performance, and push further only
after building and using the product. The answer: close, for the reactive
core. What remains there is tuning. The pushback was that nothing is drawn
and that the API has not been used on a real application. **Corrected:**
that answer was wrong. See correction 2.

The gotchas named on the call:

1. Nothing is drawn. Layout, text and painting are unmeasured.
2. What the handle API asks of authors, and what happens to a write that
   skips a handle. (Section 4.3 of this record now spells both out.)
3. No real application has been built on it.

He asked whether strings were still missing. They are covered in state.
Drawing text is not.

### 6.3 Templates or painting first?

He asked whether validating the design requires building the template
system. The answer: not for performance, since views can be wired by hand to
a renderer. The template system is needed to judge whether authoring feels
right. Asked which comes first, the assistant leaned to templates, because
the authoring API is the thing to freeze and painting is well-trodden
ground. The one thing to protect is the seam: a single changed value should
cause new layout only for what it touches.

Tyler: "that's one place where we're going to stay. Kind of as close to
Svelte as we possibly can."

The assistant pointed out that Svelte gets incremental layout from the
browser for free. In native Zig, whoever owns layout must mark what is dirty
and lay out only that.

### 6.4 The targets

> we want to be building native Mac OS applications. And we want to be
> building native Hyperland applications on Linux. Um, and then if the same
> kit can be used for iOS, then I'm going to feel like a world champion.

Taffy, a Rust layout library, came up as a candidate, with claims about its
caching and a bug fixed in a particular version. Tyler floated porting it to
Zig ("Make a Zaffy or whatever"). The assistant advised wrapping it behind a
C boundary first. It said Taffy was the only library it had looked at and
that Yoga and native Zig options were not compared.

### 6.5 Who draws the buttons

He asked what writing Swift applications for macOS would look like. The
discussion became a three-way choice, which the assistant reduced to "who
draws the buttons":

1. **The framework draws them**, like a game engine. One codebase. The
   buttons are imitations of native ones.
2. **The Ghostty way.** The UI is written separately for each platform, in
   Swift on the Mac and GTK on Linux, and Zig holds only the logic.
3. **The React Native way, without the JavaScript.** The UI is written once
   in the framework's templates. On each platform the framework asks for
   that platform's own real widgets.

At first, hearing only the first two, Tyler said the project was "starting
to sound like … kind of a bad idea". Then he stated what he actually wants:

> there's React Native, and then there's work going on to get Svelte to be
> similar. And my thought is like, okay, like why the hell are we going to
> have like a JavaScript layer underneath a native application? Why not have
> compiled code that behaves the same? As those reactive frameworks do? And
> that produces, importantly, like proper actual native user interfaces. And
> that's really important to me. I don't want to go through the process of
> building a whole application framework unless the result is going to be
> user interfaces that … just look and feel completely native to the
> environment that they're in.

He cited Mitchell Hashimoto saying the same about Ghostty feeling at home on
macOS.

The piece he had not known: Swift is only the usual language for talking to
Apple's UI toolkits. AppKit can be driven from other languages through the
Objective-C runtime, Zig included, so a Zig framework can create real Mac
buttons directly with no Swift layer.

> Oh, okay. That's the part that I totally didn't understand. … So we could
> actually have like a Zig UI that where like we call all of those buttons
> directly from Zig.

### 6.6 The anchor: Svelte's custom renderers

Tyler recalled that Svelte recently released custom renderers and said the
work should anchor on that idea. Shown the documentation page:

> That's exactly it. That is totally what we want.

And on how closely to follow it:

> the whole thing has to be completely changed anyways because we're not
> writing a JavaScript tool. Zig. So it's more the concept and the
> inspiration that we want than the precise shape.

So the path is option 3: templates compile to calls on a small renderer
interface, and each platform has a backend that makes real widgets. Only one
backend goes into each build.

### 6.7 What the seam allows

Tyler saw that a clear renderer interface lets work proceed in parallel:

> now that it seems like we've developed some confidence that the reactive
> state … can be built to perform in a suitable way. If we could define that
> renderer interface, we could start building the renderers … for iOS and
> Mac OS.

He asked how to put "a cheap little driver" behind the interface so that
user interfaces can be built against it before the framework exists. The
answer had two pieces:

- **A hand-written driver.** Plain Zig that does what the template compiler
  will later generate: create, insert and set-property calls, with each
  bound property hooked to a small reactive effect from the handle runtime.
- **A recording renderer.** A backend that only logs every operation, so the
  driver can be tested with no window, and logs compared, before AppKit or
  GTK is involved.

The order proposed on the call:

1. Write a one-page renderer interface: create, insert, remove, set
   property, set text and events, with a note on how layout works on each
   platform.
2. Build the recording renderer and a hand-driven demo, a counter and a
   keyed list, on the handle runtime.
3. Bring up AppKit through zig-objc and GTK side by side on the same demo.

Tyler chose to hold a debate first.

### 6.8 What was checked after the call

Claude fetched three public pages on 2026-12-19.

| Claim on the call | After checking |
| --- | --- |
| Svelte has a custom renderers feature, behind an experimental flag | **Confirmed** (read). [The page](https://svelte.dev/docs/svelte/custom-renderers) says a custom renderer lets components render to "a WebGL scene, a native mobile UI, a terminal, a PDF document". It is experimental, enabled by `experimental.customRenderer`, and "The API may change before the experimental flag is removed" |
| It landed in Svelte 5.59.0 | **Not confirmed.** The page's prose gives no version |
| The renderer is a small object with operations to create and update nodes | **Confirmed** for `createFragment`, `createElement`, `createText`, `createComment`, `getNodeType`, `getText`, `setText`, the four attribute operations and `getFirstChild` and `getLastChild`. The page also says event attributes such as `onclick` are passed to the renderer's `addEventListener`. Operations for insert, remove, parent and sibling were reported from a machine summary of the page and not read directly |
| zig-objc lets Zig call Objective-C, and its author uses it in shipping code | **Confirmed** (read). [The README](https://github.com/mitchellh/zig-objc) says so in those words. It also says the library "does not currently have 100% coverage over the Objective-C runtime" |
| Taffy implements flexbox, grid and block layout | **Confirmed** (read) from [its README](https://github.com/DioxusLabs/taffy) |
| Taffy skips clean subtrees through `mark_dirty`, had a bug that laid out clean subtrees again, and version 0.14 fixes it | **Not confirmed.** The README says nothing about caching, dirty marking or versions. **Corrected:** the cached source is version 0.17.0 and has `mark_dirty`. The bug and the 0.14 fix remain unconfirmed |
| Ghostty's macOS app is Swift over a C API to a Zig core, and its Linux app is Zig over GTK | **Unchecked.** It matches Claude's recollection. **Corrected:** confirmed from the cached source. See correction 7 |

One thing in the Svelte interface deserves the debate's attention. It is
shaped like a document tree: text nodes, comment nodes used as anchors, and
queries such as first child and node type. Native widget toolkits have no
comment nodes and do not treat text as a node. The concept carries over. The
shape may not.

## 7. Assumptions to attack

These are the places where the work so far could be wrong or thin. Each says
what would test it.

### About the reactive core

1. **"A view" has been a function that returns a number.** Every test
   compares 16-bit values. Real views produce widget operations, hold
   resources and nest. *Test:* drive the recording renderer from the handle
   runtime and repeat the traces.
2. **Reads still have no compiler step.** Views are hand-written, or lowered
   by 013's tool, which belongs to the rejected approach. A helper that
   reads through a pointer inside a view is tested by no design. Whether
   reads need handles too, and what that costs authors, is open. *Test:*
   write the read side of one real component by hand and count what an
   author must know.
3. **The handle API has been used only by its author.** Half the handler
   lines change. Field names are strings. Root values need a verbose call.
   *Test:* have someone else port a small real program.
4. **Four rules are unenforced** (**corrected:** at least ten), and one of
   them can crash. Is that
   acceptable, and can debug builds catch any of them? Rule 3 would not
   exist if text were returned by copy or by a guarded borrow. *Test:* try
   each alternative and measure it.
5. **Memory latency was accepted on the strength of one benchmark shape.**
   A random edit touches about ten separate places in memory. Co-locating an
   item's views and links might cut that several times over. *Test:* count
   cache misses, then try one layout change.
6. **One store, one list, text only inside list items.** No nested lists, no
   list of lists, no two lists sharing items, no values computed from other
   values, no views that mount and retire by scrolling. Svelte has all of
   these. The bar is "anything you can do in Svelte".
7. **Reordering is linear with a hash lookup per row.** At 10,000 items a
   sort costs 0.1 ms. Is that acceptable, or should rows be found without a
   hash?
8. **Whole-list foreign code is not supported.** `borrow` hands out one
   value. Code that wants a plain `[]Task` cannot have one, because items do
   not sit side by side in memory. Is that an acceptable narrowing?
9. **Extra view runs.** A value written and written back runs its views
   once for nothing. Svelte behaves the same. With expensive views, does it
   matter?
10. **The "ours" rows in section 4.3 have not met Tyler's bar.** Each needs
    a search for prior art and a written account of its costs.
11. **All timings are one laptop**, one allocator, one optimized build. No
    Apple silicon, no phone.

### About the direction traced on the call

12. **Real native widgets from Zig, with no Swift, is unproven here.**
    zig-objc exists and its coverage is admittedly incomplete. AppKit leans
    on things that are awkward without a compiler's help: delegates, blocks,
    target-action, automatic reference counting, layout constraints, main
    thread rules. Which of these does a reactive framework hit first?
    *Test:* a window with a button and a text field, driven from Zig, with
    the count of lines and surprises recorded.
13. **SwiftUI is not reachable this way.** Only the Objective-C toolkits
    are. Is AppKit and UIKit "native enough" in look and feel for the goal,
    given that Apple's newer controls arrive in SwiftUI first?
14. **Hyprland has no toolkit of its own.** "Native" there means choosing
    one. GTK was assumed without being examined. What do applications that
    feel at home on Hyprland actually use?
15. **Does a retained widget tree fit this runtime at all?** The handle
    store wakes small views. A native toolkit owns its own tree, its own
    layout and its own state, such as the text inside a field while the user
    types. Two owners of one piece of state is the classic failure of this
    design. React Native and others have long histories with it. *Test:* a
    text field bound both ways, with the cursor position surviving an
    update.
16. **Svelte's renderer interface is shaped like a document.** See the end
    of section 6.8. Which parts survive contact with AppKit and GTK?
17. **Layout.** With native widgets, does each toolkit's own layout do the
    job, making Taffy unnecessary? Or does "write once" require one layout
    model everywhere, which brings Taffy or a port back?
18. **Lists in native toolkits recycle rows.** `NSTableView`, `UITableView`
    and GTK's list views create only the visible rows and ask for data by
    index. A keyed each block that mounts a row per item is the opposite
    model. The spreadsheet target makes this unavoidable.
19. **Games were named as targets and the native-widget path does not serve
    them.** Asteroids needs a surface to draw on every frame. Does the
    framework need that second surface, and does it share anything with the
    reactive one?
20. **The repository's locked documents disagree with all of this.**
    `AGENTS.md` and the architecture documents describe `.zvelte` files, a
    generational `SignalStore`, a batched C interface of draw commands and a
    Flexbox engine in Zig. That is option 1, the framework draws. The call
    chose option 3. One of them has to change.
21. **"Write once" across macOS, iOS and Linux.** Platforms differ in more
    than widgets: menus, navigation, window management, touch against
    pointer. React Native did not escape this. How much shared UI is
    realistic?
22. **Hot reload.** `AGENTS.md` specifies it in detail for the draw-command
    design. What does it mean when the screen is made of live native
    widgets?

### About the process

23. **A debate needs people who did not write the code.** Section 4's
    numbers are reproducible from section 9. The reading of them is one
    model's.
24. **A game of telephone already happened once.** A second session wrote a
    charter in shorthand that Tyler could not read. Any debate output should
    come back in plain words.

## 8. Known limits, in one place

- Nothing is drawn. Layout, text shaping and painting are unmeasured.
- Views are hand-written. There is no template system and no read-side
  compiler step.
- One store, one list, simple values and text. No nested lists.
- Running out of memory is tested only for setting one text. A whole-item
  write that fails part way can leave the earlier fields written.
- Duplicate keys are refused in 016 and only asserted in 015.
- 014 and 015 sit on 011's runtime unmodified. 015 hands it ids where it
  expects positions. 016 replaces it.
- The undecidability citation and the futures-signals comparison are from
  memory.
- The cache sweep means "absent from this cache", not "absent anywhere".

## 9. Where things are and how to rerun them

| What | Where |
| --- | --- |
| The control | [proofs/014-snapshot-control](../proofs/014-snapshot-control/README.md) |
| Keyed lists under the control | [proofs/015-keyed-list](../proofs/015-keyed-list/README.md) |
| Handles | [proofs/016-handles](../proofs/016-handles/README.md), with its charter in [TRIAL.md](../proofs/016-handles/TRIAL.md) |
| The store itself | [proofs/016-handles/store.zig](../proofs/016-handles/store.zig) |
| The review that found the growth | [reviews/013-independent](../reviews/013-independent/README.md) |

With Zig 0.17.1 and Python 3, from the repository root:

```sh
(cd research/proofs/014-snapshot-control && zig build test --summary all)
(cd research/proofs/015-keyed-list && zig build test --summary all)
(cd research/proofs/016-handles && zig build test --summary all)
(cd research/proofs/016-handles && python3 faults.py)
(cd research/proofs/016-handles && python3 growth.py)
(cd research/proofs/016-handles && python3 author_cost.py)
(cd research/proofs/015-keyed-list && zig build time)
(cd research/proofs/016-handles && zig build time)
```

`growth.py` needs Zig's LLVM backend and GNU `size`. The timing runs take a
few minutes and need about 2 GB of memory for the million-item case.

## 10. Glossary

- **State.** The application's data that the screen shows.
- **View.** One small piece of UI that shows something computed from state.
  In these tests, a function that returns a number. The runtime remembers
  which values each view read.
- **Event.** One thing happening, such as a click. A handler runs, then the
  views that need it are re-run.
- **Handler.** The author's code that runs for an event and changes state.
- **Helper.** A function a handler calls to do part of its work.
- **Flush.** Re-running every view that was told its data changed.
- **Live.** State inside the store, which views watch.
- **Draft.** A plain local copy that nothing watches.
- **Handle.** A small ticket naming one value. Writing through it tells the
  store what changed.
- **Key.** A number the author gives each list item so that views can follow
  the item wherever it moves.
- **Compare-after.** Running plain code, then comparing the whole state with
  a kept copy to find out what changed.
- **Each block.** The part of a template that shows one row per list item.
- **Pass line.** A result written down before an experiment that will count
  as success.
- **Planted fault.** A deliberate breakage, to check that the tests notice.
- **Oracle.** The trusted version that a new version is compared against.
  Here, plain Zig.
- **Token cache.** A local library of other projects' source code, pinned at
  recorded commits, used to check how existing projects solve a problem.
- **Renderer.** The part that turns "create a button here" into a real
  button on one platform.
