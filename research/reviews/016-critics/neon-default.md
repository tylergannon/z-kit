# Critique of the Handle Design and Native-Widget Direction

## 1. Verdict

**Change direction before writing more reactive-core code.** Stop tuning nanosecond benchmarks on toy views and stop assuming a Svelte-like renderer can drive real native widgets across macOS, iOS, and Linux from Zig. The handle store (`016-handles`) has concrete safety bugs (stale handles silently read other items' data), cannot hold basic types like floats or tagged unions, and already forces authors to rewrite over half their handler code. Even if the store were fixed, the biggest risk is not reactivity—it is trying to wrap AppKit, UIKit, and GTK behind one document-shaped interface from Zig. Build one ugly, real vertical slice (text input, button, and a 10,000-row list on AppKit and GTK) before designing a template compiler or freezing any API.

---

## 2. What is most likely wrong, in order of how much it matters

### 1. Driving real native widgets from Zig through a Svelte-like renderer is a well-known trap

The voice call pivoted the project from "framework draws the UI" to "templates compile to a small renderer interface that creates real AppKit, UIKit, and GTK widgets from Zig." This is the hardest possible architecture to pull off.

- **Native widgets are not DOM nodes.** Svelte's custom renderer assumes a document tree with text nodes, comment anchors, and uniform attributes. Real toolkits (AppKit, UIKit, GTK4) do not work that way. Text inputs own their own cursor, selection, undo stack, and input-method (IME) state. When the framework and the OS widget both think they own a text field's value, cursors jump and keystrokes drop.
- **Lists work backwards.** `NSTableView`, `UITableView`, and `GtkListView` recycle a handful of visible row widgets and ask your app for data by row index. A Svelte-style keyed `each` block mounts a view per item. For a spreadsheet or a 100,000-row list, mounting a native widget per item will stall or crash the OS toolkit.
- **No Swift means no SwiftUI.** Calling Apple's UI from Zig via `zig-objc` only reaches Objective-C toolkits (AppKit and UIKit). Apple puts its newest native controls and behaviors in SwiftUI first. You also have to hand-wire Objective-C delegates, blocks, reference counting, and main-thread rules in Zig, where `zig-objc` itself warns it lacks 100% coverage.
- **Hyprland has no native toolkit.** Hyprland is a Wayland window manager, not a widget library. Picking GTK4 is an arbitrary choice that looks foreign to Qt/KDE users and does not match macOS conventions (menu bars, window life cycles, shortcuts).
- **Incompatible targets.** The owner asked for both "completely native" desktop/mobile apps and games like Asteroids or Super Mario World. Native widgets cannot draw Asteroids; a game canvas cannot feel like native macOS.

**Evidence:**
- **Read:** `research/sessions/2026-12-19-from-013-to-handles.md` (sections 2, 6.4–6.8, 7.12–7.21).
- **Unchecked:** Industry history of React Native, Xamarin.Forms/MAUI, and wxWidgets struggling with native-widget state synchronization and platform divergence, and Flutter choosing to draw its own widgets to avoid this exact wall.

**Cheapest test:** Before writing a renderer spec or template compiler, build one real screen directly in Zig on both AppKit (`zig-objc`) and GTK4: a two-way bound text field (where typing and programmatic edits preserve cursor position), a button, and a 10,000-row scrollable list. Count the lines of platform glue and the bugs you hit.

---

### 2. The handle store (`016-handles/store.zig`) has real safety bugs and cannot hold basic app data

The session record presents `016-handles` as "close, for the reactive core" with only tuning left. Reading and testing `store.zig` shows it is much further from usable than the summary suggests:

- **Stale handles silently read a different item's data.** The charter requires a stale handle (a handle to a removed item) to "fail safely and visibly." `Handle.set()` refuses stale writes, but `Handle.get()` and `Handle.borrow()` still dereference `h.ptr.*` after checking the generation number. Once the removed item's slot is recycled for a new item, `h_old.get()` and `h_old.borrow()` silently return the *new* item's data.
- **"One helper serves live and draft" breaks on `swap`.** `Handle.swap(a, b)` has `std.debug.assert((a.rec == null) == (b.rec == null))` for any type containing text (`store.zig:363`). Swapping a live item's text with a local draft panics in debug builds and corrupts memory in release builds.
- **Basic types are rejected at compile time.** `checkValue` (`store.zig:178-185`) only allows `bool`, `int`, `enum`, `struct`, `[]const u8`, and non-text optionals. It refuses floats (`f32`/`f64`), tagged unions (`union(enum)`), fixed arrays (`[N]T`), slices (`[]T`), optional strings (`?[]const u8`), and any string outside the single list (`store.zig:408`). You cannot build a spreadsheet, a game, or a normal Svelte app without these.
- **No derived state (`$derived`) or glitch-free updates.** `Core` only runs flat views that return a `u16`. It has no computed values that other views depend on, no topological sort (order of evaluation), and `set()` asserts no view is currently running. Real Svelte apps rely heavily on `$derived` chains.
- **Memory never shrinks.** Every list item is heap-allocated as a `Slot` and kept in `s.made` / `s.free` until `Store.deinit()`. Clearing a 1,000-item list frees zero slots. `Core.spare` links also never shrink.

**Evidence:**
- **Read:** `research/proofs/016-handles/store.zig` (lines 147–185, 335–395, 408, 541–564).
- **Ran:** `zig test research/proofs/016-handles/critic_breaks.zig` (all 3 tests passed, proving the stale `get()` data leak, the stale `borrow()` data leak, and 1,000 retained slots after `clear()` + `flush()`).

**Cheapest test:** Add `f64`, a tagged union, a root-level string, and a `$derived` value to `store.zig`, and make `Handle.get()` return an error or optional on stale handles. Check whether the handle API is still ergonomic.

---

### 3. The author cost and cache-miss slowdown are played down

- **Half to two-thirds of handler code changes.** Running `author_cost.py` shows 42 of 83 lines changed in `013`'s handlers and 71 of 104 lines in `015`'s list/text handlers. Authors must write `f.child("done").set(true)` with string field names, `try` on any struct containing text, and remember four unenforced rules (one of which—holding a string slice across a write—causes use-after-free crashes).
- **The read side is still hand-written.** No compiler exists for views. If views also require handles, authors are writing a verbose library DSL in Zig, not "Svelte in Zig."
- **The failed 2x timing line is a data-layout bug, not just "memory latency."** Editing a random item slowed down 17.5x between 1,000 and 100,000 items (41 ns to 716 ns), failing the charter's 2x pass line. Because `Store` allocates every `Slot` separately on the heap (`a.create(Slot)`), each random edit chases pointers across scattered heap pages. Waving this away as "memory latency" hides the cost of per-item heap allocation.

**Evidence:**
- **Ran:** `(cd research/proofs/016-handles && python3 author_cost.py)` -> 42/83 lines changed (013), 71/104 lines changed (015).
- **Read:** `research/proofs/016-handles/README.md` (lines 68–105), `research/proofs/016-handles/TRIAL.md` (lines 88–108), `research/proofs/016-handles/store.zig` (lines 546–551).

**Cheapest test:** Have someone who did not write `store.zig` build a small real app (e.g., a filterable task list with form validation and undo) using handles and record every friction point and bug.

---

### 4. Sixteen proofs have optimized micro-benchmarks while the architecture drifted

The repository has spent 16 experiments tuning sub-microsecond state updates on `u16` toy views without drawing a single pixel or mounting a single real widget. Meanwhile, `AGENTS.md` and `docs/` still specify a completely different architecture (framework-drawn UI, batched C-ABI draw commands, `.zvelte` compiler, `SignalStore`). Optimizing the reactive engine before proving the rendering and authoring model risks building a very fast engine for the wrong car.

**Evidence:**
- **Read:** `AGENTS.md` (sections 2–3), `research/sessions/2026-12-19-from-013-to-handles.md` (sections 1, 6, 7.20).

**Cheapest test:** Freeze all reactive-core experiments until one end-to-end prototype renders real UI on macOS and Linux.

---

## 3. Assumptions the record does not list

1. **That a single-threaded, synchronous `flush()` is enough.** Native UIs have async events: network fetches, background worker threads, animations, and OS callbacks that fire *while* a view is updating (re-entrancy). `store.zig` asserts `active == null` on every write and has no thread-safety or async story.
2. **That `u32` keys and flat structs cover real app state.** Real apps have string keys, composite keys, trees (file browsers, nested comments), and graphs (shared objects referenced by two views).
3. **That Zig 0.17.1's ecosystem can sustain native Apple/Linux UI bindings.** `zig-objc` is maintained for Ghostty's specific needs, not as a general-purpose AppKit/UIKit framework. Keeping up with macOS/iOS SDK changes in Zig without Apple's tooling is a major ongoing maintenance tax.
4. **That "compiled code instead of JavaScript" solves React Native's problems.** React Native's biggest pain points are native-bridge layout/state mismatches, platform differences, and debugging across two worlds—not JavaScript execution speed. Replacing JS with Zig does not remove those problems.
5. **That one AI session's self-written tests catch architectural blind spots.** Writing 20 planted faults tests whether the code matches the author's mental model; it does not test whether the mental model matches real apps (as shown by `critic_breaks.zig` breaking stale `get()`/`borrow()` on the first try).

---

## 4. What I ran

All commands were run on Linux with Zig `0.17.1` in this working copy. No timing benchmarks were relied on (other critics were running concurrently on this machine).

1. **Existing test suites (014, 015, 016):**
   - Command: `zig version && (cd research/proofs/014-snapshot-control && zig build test) && (cd research/proofs/015-keyed-list && zig build test) && (cd research/proofs/016-handles && zig build test)`
   - Result: Zig `0.17.1`. All three suites exited 0 (passed).
2. **Author cost script:**
   - Command: `(cd research/proofs/016-handles && python3 author_cost.py)`
   - Result:
     - `013 handlers: plain 89 lines, handles 83 lines, unchanged 41, changed or added 42, of which function signatures 10`
     - `015 list commands and text: plain 103 lines, handles 104 lines, unchanged 33, changed or added 71, of which function signatures 26`
3. **New break tests (`research/proofs/016-handles/critic_breaks.zig`):**
   - Command: `zig test research/proofs/016-handles/critic_breaks.zig`
   - Result: `All 3 tests passed.`
     - Confirmed `h_old.get()` on a stale handle returns the new item's value (`222`) and title (`"second"`) after slot reuse.
     - Confirmed `h_old.borrow()` on a stale handle passes the new item's value (`999`) to foreign code.
     - Confirmed `clear()` + `flush()` after 1,000 appends retains all 1,000 `Slot` allocations in `s.made`.

---

## 5. What I did not check

- I did not run `zig build time`, `growth.py`, or `faults.py` (concurrent critics on this machine make timings noisy, and `growth.py` / `faults.py` were not needed to establish the bugs above).
- I did not open the token-cache repositories (`svelte`, `dioxus`, `floem`, `leptos`) to verify the session record's claims about what was borrowed vs. invented.
- I did not read proofs `001` through `013` or `docs/` beyond `AGENTS.md`.
- I did not test `zig-objc` or GTK4 on this machine.
