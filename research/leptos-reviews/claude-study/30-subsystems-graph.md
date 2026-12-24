> **Independent draft by Claude.** Preserved for comparison. Read [Codex’s corrections](../codex-on-claude.md) and the [joint synthesis](../../leptos-port.md) before adopting its claims. Source paths are portable. Use the [checked file ledger](../../leptos-index/coverage.md) for exact ranges.

# Subsystem dossiers — reactive graph (S1–S9)

All of this is **future acceptance work**. The application ("Maps") is a hypothetical OpenStreetMap desktop client written in ordinary Zig: slippy-map viewport with raster tiles, status bar, layer panel, place search (geocoding), route planner with waypoints, bookmarks, offline region download, measuring tool, multiple map panes. Nothing below exists; walkthroughs are instructions for a later independent agent or human.

## Inspection methods used by every dossier

Screen behaviour alone never proves the library did the work. Each dossier names which of these a reviewer applies.

* **I1 Import audit.** App files that hold reactive state import only the reactive library's public modules. The library tree imports nothing from the app, from ZUI or from Z-Kit.
* **I2 Shortcut search.** Search the app for hand-made substitutes: "needs redraw" booleans set next to a write; a refresh function called directly after a set; per-frame comparison against a remembered previous value; app-owned listener lists; app-owned caches keyed on inputs.
* **I3 Pixel-to-library trace.** Start from the on-screen element that changed. Find the function that draws it. Confirm it is entered from a closure registered with a library effect, and that the value it draws arrives through a library read (not a global the writer also updates).
* **I4 Run counters.** The app shows, in a debug overlay, counters incremented inside memo and effect bodies. Counters observe; they are not a reimplementation. The reviewer checks that the counter increment is the only extra statement in the body.
* **I5 Single-call dependence.** Name the one library call whose absence would stop the feature. If none can be named, the app is duplicating the library.
* **I6 Mechanism read.** Open the library file that mirrors the upstream file and confirm the upstream mechanism is present under the upstream name (state enum, ordered sets, weak edges…), using the cited Rust lines as the reference.

---

## S1 — Graph core (node states, sets, observer)

**Upstream:** RG-06, RG-07, RG-08, RG-09; routes A1, B1–B3, C2.

**Maps feature — live status bar.** The status bar shows cursor latitude/longitude, zoom level and a scale bar. Cursor position, viewport centre and zoom are signals. The scale bar depends on zoom and on centre latitude; the coordinate readout depends on cursor and viewport. A "coordinates" toggle hides the readout.

**Walkthrough.** Launch; move the pointer over the map without pressing: readout changes, scale bar does not. Scroll to zoom: both change. Turn the coordinates toggle off, move the pointer: nothing in the status bar changes. Turn it back on: readout reappears with the current position at once.

**Reviewer must see.** With the debug overlay on, the readout's run counter rises with pointer motion and the scale bar's does not. With the toggle off, the readout counter stays frozen during pointer motion (the effect no longer depends on the cursor signal — dynamic dependencies, B3). After many toggles the counters still advance by exactly one per change.

**Failure that exposes a wrong implementation.** Readout counter keeps rising while hidden → sources not cleared on rerun. Counter rises by two per change after toggling → duplicate subscription (set identity not by pointer, or no de-duplication). Scale bar counter rises on pointer motion → tracking is global rather than per observer.

**Ruling out shortcuts.** I3 on the readout; I2 for a per-frame "did cursor change" comparison; I6: the node state enum and the two ordered sets exist, edges are weak, identity is the node address (RG-08 L52–64).

**Hard Zig risks.**
1. *Weak type-erased edges.* Rust uses `Weak<dyn Source>` plus an address as identity (RG-08 L26–31). Zig needs a hand-built control block (strong/weak counts, vtable pointer). An address reused after free must not compare equal to a dead entry: identity must be the control block that stays allocated while weak references exist, not the payload address.
2. *Observer restore without `Drop`.* `SetObserverOnDrop` (RG-09 L25–31) restores the previous observer on every exit path including panic. Zig needs `defer` at every call site that swaps the observer; one missing `defer` on an error path silently mis-attributes later reads to the wrong effect.
3. *Ordered set with stable removal.* Removal must preserve insertion order (RG-07 L84–93); a swap-remove hash set changes notification order and breaks nested-effect ordering.

**Screen evidence cannot distinguish:** weak versus strong edges (a leak looks fine for hours); pruning of dead subscribers (RG-07 L71–82); whether ordering of notification matches upstream when effects are independent.

---

## S2 — Owner tree, cleanup, context

**Upstream:** RG-11, RG-14; routes A3, C3–C5, C8.

**Maps feature — map panes and the place-details panel.** The window can split into two map panes. Each pane has its own viewport and its own overlays; a "units" setting (metric/imperial) is provided as context at window level and may be overridden per pane. Clicking a place opens a details panel inside the pane; closing the panel, or closing the pane, must stop everything created for it. Minimising the window pauses work.

**Walkthrough.** Open a second pane. Set pane B to imperial; pane A's scale bar stays metric. Open place details in pane B; note the overlay's "live effects" count. Close the panel: the count drops by the panel's number. Close pane B: count drops to pane A's alone; a log line printed by the pane's cleanup ("pane B released N tile textures") appears once. Change a global setting: only pane A reacts. Minimise, change the setting through a keyboard shortcut, restore: pane A updates once on restore.

**Reviewer must see.** Context lookup resolves to the nearest provider. Cleanup lines appear exactly once and in child-before-parent order (panel before pane). No effect belonging to a closed pane runs afterwards. Paused effects do not run while minimised and run once on resume.

**Failure signatures.** Closed pane's counters still rise → nodes not removed from arena or effects not cancelled. Cleanup line printed twice or never. Pane A turns imperial → context stored globally rather than on the owner chain. Crash when cleanup reads a value of the pane being closed → wrong order (arena nodes freed before cleanup functions; upstream order is RG-11 L706–751).

**Ruling out shortcuts.** I2 for app-maintained lists of "things to destroy when the pane closes"; I5: the pane's teardown in the app should be the single act of dropping/cleaning its owner. I6: owner holds parent and children weakly, and prunes.

**Hard Zig risks.**
1. *Teardown re-entrancy.* A cleanup function may dispose other owners, read arena values, or drop the last reference to its own parent (context test RG-14 L406–460 is a deadlock regression). Without Rust's borrow rules, the port must take locks for the shortest span and move the lists out before running user code, exactly as upstream does, or it will deadlock or iterate a list being mutated.
2. *Type-keyed context.* Upstream keys context by `TypeId` and stores `Box<dyn Any>`. Zig needs a comptime-derived unique type key and manual type-erased storage with a stored destructor function; a wrong key scheme gives silent wrong-type reads (undefined behaviour, not a panic).
3. *Owner restore on every exit path.* `RestoreOwner` (RG-11 L551–578) is tested against panics. Zig error returns need `defer`; Zig panics do not unwind, so "restore after panic" has no equivalent and must be documented as a deviation.

**Screen evidence cannot distinguish:** amortised pruning of dead children (RG-11 tests "do_not_leak"); weak versus strong parent links; `with_deferred_cleanup` ordering.

---

## S3 — Arena, storage, stored values

**Upstream:** RG-12, RG-13, RG-15, RG-16, RG-17; routes A3, C1, C10.

**Maps feature — pins and a shared tile-cache handle.** Each dropped pin carries a small handle (copyable, no ownership) to its reactive state; the pin list, the map overlay and an open "edit pin" popover all hold copies. The tile cache configuration (server URL template, cache directory) is a non-reactive stored value shared by handle.

**Walkthrough.** Drop three pins. Open the edit popover for pin 2. Delete pin 2 from the list while the popover is open. The popover shows "this pin no longer exists" and its Save button is inert; no crash. Change the tile server in settings: nothing redraws by itself (stored value is non-reactive); pressing "Reload tiles" picks up the new URL.

**Reviewer must see.** Graceful handling of a disposed handle through the `try_` family; a deliberate debug action that uses the non-`try` accessor produces the library's disposed-value panic message naming the creation site.

**Failure signatures.** Popover shows another pin's data → slot reuse without generation check. Crash with a memory fault instead of a controlled panic → dangling pointer. Changing the tile server redraws the map by itself → stored value implemented as a signal.

**Ruling out shortcuts.** I2 for an app-side "is deleted" flag consulted by the popover; I6: handles are (index, generation) pairs into the library arena.

**Hard Zig risks.**
1. *Type-erased slots.* The arena stores `Box<dyn Any + Send + Sync>` and downcasts on access (RG-12 L22–116). Zig must store pointer + type key + destructor and verify the key on access; skipping verification in release builds turns an API misuse into memory corruption.
2. *Access during mutation.* `with`/`with_mut` hold the arena lock while running a closure; upstream is careful about what runs under it. Removing a value whose destructor re-enters the arena (owner held in arena, tests in RG-11) must happen outside the lock.
3. *Local versus sync storage.* The thread-affinity check (RG-15 L125–197) is a runtime check in Rust too, but `Send`/`Sync` bounds are compile-time. Zig can only do the runtime half; cross-thread misuse of sync storage with non-thread-safe payloads becomes undetectable.

**Screen evidence cannot distinguish:** whether slot removal happens at owner cleanup or leaks; thread-affinity enforcement.

---

## S4 — Traits, signals, triggers, guards

**Upstream:** RG-10, RG-18…RG-29; routes A1, B1, C6.

**Maps feature — the viewport itself.** One `RwSignal` holds the viewport (centre, zoom, rotation). Dragging updates it through `update`; the minimap holds only the read half and its own click-to-jump uses the write half obtained from a `split`. A "Refresh tiles" button fires a `Trigger`. Kinetic panning writes untracked during the fling and notifies once per frame.

**Walkthrough.** Drag the map: map and minimap follow together. Click the minimap: main map jumps. Press Refresh: tile layer redraws though the viewport is unchanged. Use the arrow key with the map already at the northern clamp: nothing redraws (the update reports "no change" via `try_maybe_update`, RG-10 L511–522). Fling: overlay shows one tile-layer run per frame, not one per physics sub-step.

**Reviewer must see.** Read-only half cannot write (inspection, not screen). Counters: zero runs on a clamped no-op key press; one run per Refresh press.

**Failure signatures.** No-op key press increments counters → notify on every write regardless of the closure's report. Hang on drag → notification fired while the write lock is still held and a subscriber reads synchronously (the release-then-notify order of RG-27 L355–368 was not kept). Minimap lags one event → notification before the value is stored.

**Ruling out shortcuts.** I3 on the minimap; I2 for a direct "minimap.redraw()" call in the drag handler; I6: the trait layering exists as composition (Track + ReadUntracked → Read → With → Get; Write → Update → Set) rather than each type hand-implementing every operation.

**Hard Zig risks.**
1. *Notify-on-guard-drop.* Rust's `WriteGuard` notifies in `Drop`. Zig requires an explicit `release()` (or closure-scoped `update`). A forgotten release both deadlocks the next access and loses the notification. This is the most frequently hit hazard in day-to-day use; see `40-…` § 3 for the proposed discipline.
2. *Guard projection lifetimes.* `Mapped`/`MappedMut` return references into a locked value with compiler-checked lifetimes. Zig pointers obtained from a guard remain usable after release; use-after-release is silent.
3. *Blanket trait composition.* Dozens of types gain ~20 methods through blanket impls. Zig has no traits; a comptime mixin must reproduce the layering without diverging per type. The risk is semantic drift between types (e.g. one type's `get` forgetting to track).

**Screen evidence cannot distinguish:** tracked versus untracked reads when the reader also depends on another source that changes at the same time; lock release order when no subscriber reads synchronously.

---

## S5 — Memo, selector, slices

**Upstream:** RG-30…RG-34; routes A2, B2, C5.

**Maps feature — visible tile set and selection highlight.** A memo derives the set of visible tile coordinates from viewport and window size; the tile layer depends on the memo. A second memo derives "tiles to fetch" from the visible set and the cache index; the status bar shows "tiles: N visible, M loading" from both (a diamond). A `Selector` drives highlighting of the selected item among several hundred POI markers.

**Walkthrough.** Drag the map by a few pixels: the map image shifts, but the visible-tile memo's *output* is unchanged and the tile layer's "tile set changed" counter does not move. Drag across a tile boundary: counter rises by one. Zoom one step: status bar count updates once, never flickering through an inconsistent pair (old N with new M). Click POI markers in turn: overlay shows exactly two marker effects running per click (old and new selection), not hundreds.

**Reviewer must see.** Memo compute counter rises on each viewport change (it must recompute) while downstream counter rises only when the output differs. Diamond consumer runs once per change. A memo nobody reads does not compute (open the app with the layer hidden: compute counter stays zero until shown — laziness, RG-31 L79–94; and RGT-02 L540 for late reads).

**Failure signatures.** Downstream runs on every pixel of drag → no equality cut-off. Status bar runs twice or shows a mixed pair → eager propagation without the Check state. All markers rerun on selection → selector implemented as a plain signal. Memo computes while hidden → eager memo.

**Ruling out shortcuts.** I2 for an app-side "last tile set" comparison in the tile layer; I4 counters on memo body and consumer; I6: memo state machine has the upstream variants and the `needs_update` source walk (RG-31 L151–184).

**Hard Zig risks.**
1. *Re-entrancy and lock order.* `MemoInner` documents a lock order (RG-31 L18) and has extra states for "marked while running" (L28–45). Zig has no borrow checker to catch a reader re-entering a memo mid-computation; the state machine must be ported exactly, including single-threaded builds.
2. *Value comparison and ownership of the old value.* The memo owns its previous value, compares, then drops or keeps it. In Zig the user's value type may own memory; the library needs a declared equality and a declared destructor, and must not double-free when "unchanged" keeps the old value and discards the new.
3. *Self-referential construction.* `new_owning` uses cyclic construction (RG-32 L154) so the memo can hand its own weak reference to itself as subscriber. In Zig this is two-phase initialisation of a heap object; the object must not move after edges are created.

**Screen evidence cannot distinguish:** Check-state pull versus a topological sort that happens to give the same counts; correct handling of "source changed while computing" (RGT-12) on a single thread.

---

## S6 — Effects, watch, batch, channel

**Upstream:** RG-40…RG-46; routes A1, B1, B2, B4, C5, C7, C8.

**Maps feature — three distinct effect uses.**
* `RenderEffect`: the tile layer draws synchronously on creation (first frame is not blank) and redraws on change.
* `Effect`: persist last viewport and layer settings to the session file; runs after the current tick, coalescing a burst of writes into one save.
* `watch`: when the active route changes, fit the viewport to the route's bounding box — the callback reads and writes the viewport but must not depend on it.
* `ImmediateEffect` + `batch`: the window title "Maps — <place>, z<zoom>" updates synchronously; a "go to bookmark" action sets place and zoom inside a batch.

**Walkthrough.** Cold start: tiles appear in the first presented frame. Drag for two seconds: the overlay's "session saves" counter rises far more slowly than the number of drag events (one per tick at most). Compute a route: map fits it once. Now drag the map: it must *not* snap back to the route. Jump to a bookmark: window title changes once, never showing the new place with the old zoom.

**Reviewer must see.** First-run timing difference between render effect (same tick) and plain effect (next tick) — visible in overlay as "ran before first present: yes/no". Coalescing. Watch isolation. Batch atomicity.

**Failure signatures.** Blank first frame → render effect deferred. Save counter equals event count → effects run synchronously in notify (direct callback implementation). Map snaps back after dragging → watch callback tracked. Title flashes intermediate text → batch not deferring. Effect body runs once more after its pane closed → task not cancelled.

**Ruling out shortcuts.** I2 for timers/debouncers in the app's save path (coalescing must come from the library's wake channel, RG-46); I3 from the title string; I5: the app's frame loop makes exactly one "run pending reactive tasks" call into the library's executor seam and no other scheduling.

**Hard Zig risks.**
1. *Effects are tasks.* Upstream effect = spawned future looping on a wake stream (RG-41 L168–208). Zig has no language coroutines to lean on in this plan; the loop must be re-expressed as an explicit resumable step object scheduled by an executor seam. Getting first-run timing, coalescing and cancellation identical is subtle.
2. *Previous value threading.* Effects pass the previous return value into the next run and drop it at disposal (RG-41, RG-45 L320–328). In Zig the value's storage and destruction are manual; `take_value` semantics and deferred cleanup (C5) interact.
3. *Immediate-effect recursion.* Run ids, thread-id guard and the global batch list (RG-44 L205–387) guard against re-entrancy and cross-thread runs. A simplified port will pass every single-threaded visual check and still be wrong under `recursive` (RGT-04 L97).

**Screen evidence cannot distinguish:** an effect that reruns with an unchanged result; cancellation of a task that would never have been woken again; cleanup of the previous run's children (C5) unless the children have visible side effects.

---

## S7 — Async derived, scoped futures, suspense, transition

**Upstream:** RG-03, RG-04, RG-35…RG-39; routes A4, B5, C4, C7.

**Maps feature — place search and place details.** The search box text is a signal; an async derived value geocodes it (network request) and yields results. While loading, the previous results stay with a spinner. The details panel combines two async values (place metadata and an elevation lookup) behind one suspense boundary. Switching routing profile (car → bicycle) runs as a transition: the old route stays drawn until the new one is ready.

**Walkthrough.** With the network throttled (a debug setting adds latency per request): type "ber", then quickly "berlin". Results for "ber" never appear after "berlin" was typed, even if the first response arrives later. Clear the box before the response arrives and close the search panel: no late update, and the overlay's "in-flight derived" count returns to zero. Open place details: one placeholder for the whole panel until both parts are ready. Switch profile: old route remains, a progress hint shows, then the new route replaces it in one step.

**Reviewer must see.** Loading indicator state transitions; stale responses discarded; cancellation on owner disposal; suspense counts tasks from both resources; transition isolates overlapping switches (RGT-07 L54).

**Failure signatures.** "ber" results flash after "berlin" → no version check on completion. Late update or crash after closing the panel → task not cancelled or it wrote to a disposed node. Details panel shows half-ready → suspense handles not counted. A dependency read *after* the first suspension point inside the async body is not tracked → observer not restored across polls (`ScopedFuture`, RG-35 L20–91).

**Ruling out shortcuts.** I2 for request-id comparisons or cancellation flags in app code (must be the library's version counter); I3 from the results list; I1 that the network client knows nothing about reactivity and the reactive library knows nothing about networking.

**Hard Zig risks.**
1. *No language async assumed.* `spawn_derived!` is a ~200-line async block with select-like behaviour (RG-36 L264–458). The port needs a library-defined poll/waker interface and hand-written state machines. Whether Zig 0.17.1's standard I/O interface can carry this must be verified against the actual toolchain before design is frozen; I could not verify it from the cache and do not assume it.
2. *Ambient scope across suspension.* Owner and observer are thread-locals re-installed on each poll. With hand-written state machines every resume point must re-install and restore; one missed point yields silently untracked dependencies.
3. *Cancellation during own poll.* Cleanup can run while the task is being polled (`POLLING`, RG-36 L224–258). In Zig, freeing the task's state from inside its own step is a use-after-free unless the same deferral is reproduced.

**Screen evidence cannot distinguish:** discard-by-version from "newer response merely arrived later"; correct waker deregistration; whether blocking read paths (`BlockingLock`, RG-36 L125–186) are honoured. Throttling must be deterministic for the walkthrough to mean anything.

---

## S8 — Actions and multi-actions

**Upstream:** RG-48, RG-49, RG-50; routes A5, C7.

**Maps feature — "Calculate route" and offline region downloads.** Route calculation is an action: input is the waypoint list and profile; the button shows pending; the result panel shows value; a small "calculation #n" label shows version. Offline download is a multi-action: each chosen region is a submission with its own pending/complete/cancelled row.

**Walkthrough.** Press Calculate twice quickly with different profiles under throttling arranged so the first response is slower: the panel ends on the second request's route and never shows the first after the second. Pending turns off only when no dispatch is in flight. Queue three region downloads; cancel the middle one: its row shows cancelled, the others complete, the submissions count in the header matches.

**Reviewer must see.** `pending`, `input`, `value`, `version` each visible; stale-result guard (RGT-10); per-submission state.

**Failure signatures.** Older result overwrites newer. Pending turns off after the first of two completes. Version counts dispatches instead of completions (or the reverse of upstream — confirm against RG-49 L265–309 during the port). Cancelled submission later flips to complete.

**Ruling out shortcuts.** I2 for an app-side "latest request id"; I3 from the pending indicator to `Action.pending`.

**Hard Zig risks.**
1. *Captured futures and ownership of input.* The action stores the input while pending and hands it to the future; in Zig who frees the input on abort, on completion and on supersession must be specified three times and tested three times.
2. *Abort handle.* `ActionAbortHandle` (RG-49 L243–256) cancels a specific dispatch; with manual task state this is a second cancellation path beside owner cleanup.
3. *Sync versus local dispatch.* `dispatch`/`dispatch_local`/`new_unsync` encode thread affinity in types; Zig can only document and assert.

**Screen evidence cannot distinguish:** the in-flight counter from a boolean when dispatches do not overlap; freeing of superseded inputs.

---

## S9 — Wrappers, callbacks, conversions, ancillary

**Upstream:** RG-51…RG-58, RG-47; route A9.

**Maps feature — reusable widgets.** A single "coordinate label" widget accepts `Signal<LatLon>`: it is fed a constant (bookmark row), a signal (cursor), a memo (viewport centre) and a derived function (midpoint of the measuring tool). An optional caption uses `MaybeProp`. A zoom slider takes a `SignalSetter`. A results list takes a `Callback` for "on select".

**Walkthrough.** Show all four labels at once; move the cursor, pan, and stretch the measuring line: each label follows only its own source; the bookmark label never reruns. Leave one caption unset: it renders nothing and has no effect counter. Drag the zoom slider: map zooms. Select a search result: map recentres.

**Reviewer must see.** One widget implementation, four source kinds. Constant-backed label has zero reruns.

**Failure signatures.** Four separate widget variants in the app (the wrapper did not unify). Constant label allocates a signal and subscribes. Derived-function label does not track through the function.

**Ruling out shortcuts.** I1/I2: the widget's parameter type is the library wrapper, not an app-defined union; I6: wrapper holds the upstream variants (stored / signal / memo / derived function — RG-51 L28–40).

**Hard Zig risks.**
1. *Closure erasure.* Derived signals and callbacks are boxed closures. Zig needs context pointer + function pointer + destructor, allocated and reference counted by the library; captured state lifetime is the user's burden unless the API takes ownership explicitly.
2. *Conversion sugar.* `From` impls (RG-51 L719–1115) and marker-trait dispatch (RG-53) give Rust call sites implicit conversion. Zig has none; either explicit constructors (awkward, faithful) or `anytype` dispatch (convenient, opaque errors). `signal_fn.rs` (RG-54) has no Zig counterpart at all.
3. *`custom_try_read` backdoor* (RG-10 L179; RG-51 L376–421) lets wrappers return guards of differing concrete types. Zig needs a tagged guard union; adding a variant later is an API break.

**Screen evidence cannot distinguish:** whether a constant wrapper allocates; arena-stored versus reference-counted variants.
