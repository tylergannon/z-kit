# A badge can stay wrong after a successful edit

## Verdict

**Ran** — I inserted a task. One view saw it and a second view asking the same question still said it was missing.

**Unchecked · recommendation** — Change the plan. Keep typed handles, but settle what views can read, who owns them and when they run before freezing the interface. Test an editable, scrolling list on two real toolkits before building the template compiler.

Short file names below refer to [proof 016](../../proofs/016-handles/). Store line numbers refer to [store.zig](../../proofs/016-handles/store.zig). Project names followed by # and a number identify the exact repository and commit on that line of [inventory.tsv](../../cache-review/inventory.tsv). Each path starts at that commit. **Unchecked** marks my deductions, predicted symptoms and proposed checks.

## Risks in order

### 1. A view that calls `has` can miss an insertion

**Ran** — In [review_test.zig](tests/astra_review_test.zig), both views started at 0. After appending key 7 and running pending views, `item(7) != null` returned 1. The displayed result of `has(7)` stayed 0. The test expects 1 for both.

**Read** — Store 122–165, 335–359, 505–539, 608–632. Each run drops its old subscriptions and records fresh ones, even if the answer stays equal. A field read tracks its smallest values, called leaves. A whole record read tracks every leaf. A write wakes readers of changed leaves. During a view, `item` also tracks whether the key exists, even before it arrives. Insert and removal wake that subscription. Moving the item leaves it alone. `has` only looks in the table.

**Unchecked** — An “Add” button guarded by `has` can stay enabled indefinitely. Worse, a guard that returns early never reaches the tracked read. Make public `has` use `item` and reserve untracked lookup for internal code. Rerun the failing test. Then switch between two equal-valued items, edit each in turn and require only the new one to wake the view.

### 2. The store gives one row two identities

**Read** — `TRIAL.md` 46–49 names the author's ID as the key. Store 313–326, 413–435, 616–632 accepts a separate key and writable payload. `domain.zig` 9–14 includes a writable ID. `list.h.zig` 96–108, 136–141 selects by key, restores by ID and manually preserves ID on replacement. The test checks equality (`tests_list.zig` 114–126). The interface never requires it.

**Unchecked** — A whole-task edit can leave the inspector following key 7 while the task says 8. Undo can then restore a different identity. Store the key once, outside editable fields. Make changing identity an explicit operation. Try replacing 7 with a payload labelled 8. Require rejection or one documented change of identity, including selection and undo.

**Read** — Store 608–613, 762–812 increments a version on removal but matches surviving views by key alone.

**Unchecked** — Removing and restoring the same key before one screen update can preserve the row. Separate updates drop and recreate it. Decide whether an unfinished edit survives undo. Give the logical task, its current lifetime and the reusable widget separate identities. Replay both timings with a half-typed title and check the draft against that policy.

### 3. The queue only works for independent views

**Read** — `screen.zig` 36–39 first matches rows by key. Store 79–165, 749–812 cancels queued work for dropped rows, schedules new rows and reuses surviving rows. Newly queued views go to the front. A second wake leaves an already queued view in place. The view stays queued until its run returns. No parent or computed value gets priority. Unmounting during a view trips a debug assertion. Each store has its own active view.

**Unchecked** — Order is harmless for pure views reading final state through tracked calls in one store. The first changed input on the previous execution path wakes the view, which then discovers the new path. Even here, writing A → B → A still runs readers. Equality suppresses the display update only. The argument fails for `has`, reads from another store and reads of another view's cached answer. A total could combine new prices with an old discount. A field could request focus just as its parent hides it.

**Read** — Svelte #3 `packages/svelte/src/internal/client/reactivity/deriveds.js` 449–485, 502–519 checks for recursive computation in development and rechecks stale inputs. Vue #19 `packages/runtime-core/src/scheduler.ts` 80–89 orders parents first. Its `packages/reactivity/src/effectScope.ts` 162–195 stops child work and runs cleanup. [Z-Kit's architecture](../../../docs/ARCHITECTURE.md#L98-L106) already proposes both lazy computation and grouped cleanup.

**Unchecked** — Keep ordinary calculations inside views. Shared cached calculations need their own readers, a stale flag, refresh on demand and a cycle check. Give each branch a group that owns its children and cleanup. Resolve parents before children, apply widget changes together, then run effects such as focus or saving. Queue writes from effects for the next event. Test one price feeding two calculations that rejoin in a total. Reverse registration order. Require one correct total and zero child actions when hiding the branch in that event.

### 4. A widget can outlive the task it displays

**Read** — Svelte #3 `documentation/docs/07-misc/08-custom-renderers.md` 362–392 supports moving nodes, invisible markers and tree queries. Removal assumes listeners disappear with the element. [GTK](https://docs.gtk.org/gtk4/class.SignalListItemFactory.html) explicitly repeats binding and unbinding on one row. Apple's [AppKit](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/TableView/PopulatingView-TablesProgrammatically/PopulatingView-TablesProgrammatically.html) and [UIKit](https://developer.apple.com/library/archive/documentation/UserExperience/Conceptual/TableView_iPhone/TableViewCells/TableViewCells.html) guides both reuse cells. [React Native's text input](https://raw.githubusercontent.com/facebook/react-native/main/packages/react-native/Libraries/Components/TextInput/TextInput.js) 154–224 coordinates selection, text and event numbers.

**Unchecked** — A late edit for A can land on B after scrolling. Echoing every keystroke back can interrupt composition, the temporary text a user edits before accepting a character. Keep structural markers inside Zig. Give hosts typed controls, layout intent, list changes and a way to request rows. On each binding issue a fresh number. Disconnect on unbind and ignore late events with old numbers. Let the widget own selection and composition. Apply external edits against a known text version.

**Unchecked · cheapest check** — Make the recording host reuse one field for A then B and deliver A's delayed edit. Require B unchanged. Repeat in AppKit and GTK on Hyprland with sorting, keyboard focus, composed input and a screen reader. Let toolkits size controls. Measure input to paint and count live bindings while scrolling. Require those counts to level off as the list grows.

### 5. A small event can still walk the whole list

**Ran** — 128 changes to one field with 64 readers visited **8,192 links** for 64 runs. At 100,000 items a swap ran two views per event. A reverse took 5.92 ms before drawing.

**Read** — Store 95–165, 178–284, 324–395, 487–519, 541–715, 762–812 and `tests_list.zig` 226–245. Only the last list change is saved. Waiting keys are scanned after any view runs or a key is parked. The list test allows at most one waiting key (425–427). `README.md` 63–66 reports 109 and 31 extra runs against the two controls.

**Unchecked · cost model** — Assume average table lookups and fixed-size scalar values. N counts items. A link connects a view to one input. Add the costs below for one event.

| Work | What grows |
|---|---|
| Idle or equal scalar write | Constant with no pending cleanup. Building a handle takes one step per level before compiler optimizations. |
| Record read, replacement, field swap or foreign edit | Visit the covered fields. Add bytes compared or copied for text. A whole-record reader adds one link per leaf. |
| Changed writes | Sum the reader counts on **every** changed write. K writes to V readers can cost K × V. Each queued view then drops old links, runs its code and tracks new reads. One total scanning all N tasks still costs N. |
| Watching absent keys | Even an unrelated edit that runs one view checks all W waiting slots. Checking a slot without a presence reader can inspect every leaf. |
| Any list change | Wake all length and position readers, even for a swap elsewhere. K swaps repeat that walk K times. Add readers of keys entering or leaving. Add the work of creating or dropping each affected row's views and links. |
| One end edit or swap | Usually constant extra placement work for fixed views per row. Growing arrays can copy N entries. Middle and front edits shift the suffix in two arrays. Removing by key searches positions too. |
| Two appends before showing | Scan and copy the old rows even with an unchanged prefix. A single nonfinal `swapRemove` also takes the general path. K front edits can shift roughly K × N entries. |
| Clear, filter, reverse, rotate, sort | Full walks for substantial changes. Sorting arbitrary distinct values by comparison can require N log N comparisons **before** matching rows. Already sorted input still needs a check. |

**Ran** — The test measured a 120-byte task slot, 16-byte entry, 72-byte view, 40-byte link and 32-byte three-view row.

**Unchecked** — Three views each reading presence and one field cost at least **656 bytes per item** including both row copies, or 656 MB per million, before spare arrays, table overhead, allocator costs, title bytes or widgets. Store 71–76, 111–119, 541–564, 795–811 retains spare links, slots and row capacity. A large import can slow later typing and leave memory high.

**Unchecked** — Mark each changed field once per batch. A view that reads every task needs links to all of them. V such views can consume memory proportional to V × N. Reclaim absent keys when the last reader leaves. Split length from changed positions and keep a short list of edits. Compare one and two appends, vary waiting keys independently, then grow and shrink the list. Count links visited, rows copied and retained bytes alongside slow-frame times.

### 6. The checks cannot tell whether a real screen is right

**Read** — `views.zig` 18–48 reduces titles to 65,535 possible numbers and casts length to 16 bits. Store 23 uses 65,535 for missing, also a valid points value. `bench.zig` 46–84, 160–165 checks rows after timed rounds, skips global views and goes to one million. `tests_list.zig` 391–418 compares state after each command and views after each batch.

**Unchecked** — The count cannot represent 100,000. Distinct titles can appear equal. Timing a successful run says nothing about those outputs. Use full-sized counts, explicit absence and exact text in a separately computed expected screen. Check 65,535 and 65,536 rows, a selected task worth 65,535 and every global after each batch.

### 7. Authors still carry the lifetime rules

**Read** — `README.md` 115–125 lists four rules. Avoid raw writes, never edit text bytes in place, never retain borrowed text across replacement and keep the store stationary. Store 455–458 points the root back into the store at initialization, even when empty. Store 347–395 guards `set` during views but lacks the same check on `swap` and `borrow`. Zig's zpool #8 `src/pool.zig` 317–353 offers checked access separately from assumed-live operations.

**Unchecked** — A label can stay stale or the app can crash. Allocate an opaque store at a stable address. Give views a read-only interface and handlers a writer. Keep raw storage behind functions. Resolve typed IDs through the owner and check their version on every use. Return owned text for retention or copy into a frame buffer. Give foreign helpers isolated drafts. Reject writes and starting another update while a view runs in debug builds. Start with compile checks that a view cannot call a writer or extract a live pointer.

## What to borrow and what to build

**Read** — The four “ours” entries in `README.md` 136–139 have precedents at different levels.

- [LLVM's ComputeLinearIndex](https://www.llvm.org/doxygen/CodeGen_2Analysis_8cpp_source.html) 30–69 counts preceding leaves to flatten a nested path. Its application here is reactive lookup.
- [VecDiff](https://docs.rs/futures-signals/latest/futures_signals/signal_vec/enum.VecDiff.html) describes insertions, removals and moves.
- MobX #71 `packages/mobx/src/types/observablemap.ts` 115–136, 191–195, 242–252 tracks even absent keys with a boolean and removes it when unobserved.
- C's [GLib g_set_str](https://docs.gtk.org/glib/func.set_str.html) compares, copies and frees replaced text.

**Read** — Dioxus #13 `packages/stores/src/store.rs` 24–38 and `packages/stores/src/subscriptions.rs` 148–157 use typed wrappers and paths of 16 or 32 steps. Floem #30 `crates/store/src/lib.rs` 91–105 reassigns identity on key edits and wakes only affected positions on swap. Proof 016 does neither. Svelte #3 `packages/svelte/src/internal/client/dom/blocks/each.js` 404–445 updates the index separately for surviving keys.

**Read** — Store 178–205, 407–449 uses 16-bit leaf counts, one list per store and one leaf for a whole optional value. It excludes floats, arrays, optional text and root text.

**Unchecked** — Keep flat numbering for fixed records. Floats need an equality policy. Arrays need a choice of whole-value or per-index tracking. Nested lists and shared items need collection identities, separate order and membership, and one shared subscription system.

**Read** — Capy #87 `src/backends/macos/components/Button.zig` 14–27 and `src/backends/gtk/TextField.zig` 14–43 already call native controls from Zig. Its `README.md` 10–13, 100–110 targets Zig 0.14.1 and lists macOS as planned. [SwiftCrossUI](https://github.com/moreSwift/swift-cross-ui#backends) offers all three requested toolkits. [Z-Kit Tier 1](../../../docs/ARCHITECTURE.md#L134-L141) already allows widget hosts.

**Read** — [Proof 004](../../proofs/004-list-identity/README.md#L63-L86) found rerunning everything faster at two visible positions and checking values faster at 64.

**Unchecked** — If native feel alone decides, try SwiftCrossUI with a Zig core first. If Zig authorship matters, compare the same editor against Capy's approach. Share behavior while allowing platform menus and navigation. Keep game drawing separate. Compare against simply refreshing the visible rows. Judge overhead per affected visible output and extra code per authored feature. A change visible everywhere must reach every affected control.

## Assumptions missing from the [session record](../../sessions/2026-12-19-from-013-to-handles.md#7-assumptions-to-attack)

**Unchecked** — Decide whether a rejected command commits, whether views can span stores, which thread owns updates, how late replies are ordered, and whether a field number survives a schema change. Test a delayed validation reply after undo and reload. Require the current edit to win.

**Read** — `tests_list.zig` 322–333 already displays an insertion after the handler reports rejection.

## What I ran

**Ran** — From the repository root with `export ZIG_GLOBAL_CACHE_DIR="$PWD/.cache/zig"`. `zig version` returned 0.17.1.

- `zig build test --summary all` passed 1/1 at root. Repeating in `research/proofs/014-snapshot-control`, `015-keyed-list` and `016-handles` passed 11/11, 7/7 and 25/25.
- `zig test review_test.zig` passed the batch test and failed the presence test. Both are standalone.
- In 016, `python3 growth.py` found one definition of `finish` in all 18 cases. At eight choices optimized code occupied 3,882–4,010 bytes.
- In 016, `zig build time` reported random edits of 42, 147, 746 and 1,078 ns at successive powers of ten from 1,000 items. Editing the same item took 37, 32, 37 and 35 ns. Title edits rose from 65 to 854 ns through 100,000. Both exceeded the original twofold limit.

**Unchecked** — These timings cannot isolate the cause of the slowdown. I did not measure cache misses, peak memory, native rendering, phone behavior or generated templates. I did not audit memory defects or establish novelty of the exact combination.
