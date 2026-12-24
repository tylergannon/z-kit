> **Independent draft by Claude.** Preserved for comparison. Read [Codex’s corrections](../codex-on-claude.md) and the [joint synthesis](../../leptos-port.md) before adopting its claims. Source paths are portable. Use the [checked file ledger](../../leptos-index/coverage.md) for exact ranges.

# Implementation order — vertical slices driven by Maps features

A sketch. Nothing here has been built. Each slice ends at a **human acceptance decision**; the port is not extended until the decision is recorded. Each slice ports the smallest part of the library that the feature genuinely needs, under upstream names, and lists what is consciously stubbed.

Rules for every slice:

* The app uses the library for the feature (inspection methods I1–I6 in `30-subsystems-graph.md`).
* The debug overlay (app-side display of the library's ledger counts plus app-side run counters) is present from slice 1; it is how a human sees what the screen cannot show.
* The upstream tests named for the slice are re-expressed as Zig tests under the same names before the decision (future work; not written here).
* No slice claims more than its walkthrough demonstrates.

## Slice 1 — "The map moves and the status bar tells the truth"

**Visible feature.** A window with a draggable, zoomable raster map and a status bar (cursor coordinates, zoom, scale bar, coordinates toggle). Tile fetching and drawing are plain app code.

**Library portion.** S1 complete. S4: `ArcRwSignal`, `RwSignal`, `ArcTrigger`, `Trigger`, guards, the trait mixins for read/write. S2/S3 minimal: `Owner` new/with/cleanup/`on_cleanup`, arena, `ArenaItem`, `SyncStorage` only. S6: `RenderEffect` and the channel. The executor seam with the built-in queue executor.

**Stubbed.** Context, pause, deferred cleanup, memos, plain `Effect`, threads.

**Why this first.** It forces the three hardest foundations — weak type-erased edges, guard release, effects-as-tasks — while the app is tiny. It is on screen within one slice.

**Walkthroughs.** S1 and S4 dossiers.

**Human decision.** (a) Is the explicit guard-release discipline (D1) tolerable to write, having seen real app code? (b) Is driving effects from the frame loop through the executor seam acceptable? (c) Go / adjust / stop.

## Slice 2 — "Only redraw tiles when the tile set changes"

**Visible feature.** Visible-tile memo, fetch-list memo, "N visible, M loading" readout (diamond).

**Library portion.** S5: `MemoInner` in full, `ArcMemo`, `Memo`. Per-node owner and `with_cleanup` (C5).

**Walkthrough.** S5 dossier (without selector).

**Human decision.** Do counters prove equality cut-off and single-run diamonds? Is the payload equality/destructor convention (D9) acceptable?

## Slice 3 — "Panes and panels come and go cleanly"

**Visible feature.** Split panes, per-pane units via context, place-details panel shell, pins with copyable handles, minimise pauses.

**Library portion.** S2 complete (context, pause/resume, pruning, deferred cleanup). S3 complete (`StoredValue`, `ArcStoredValue`, `LocalStorage`).

**Walkthrough.** S2 and S3 dossiers.

**Human decision.** Ledger returns to baseline after closing everything — accepted as the leak criterion? Is the runtime-object deviation (D5) acceptable?

## Slice 4 — "The layer panel edits one document"

**Visible feature.** Document store; layer panel with per-row isolation; summary line; Reset.

**Library portion.** S10 complete; S14 accessor generation for structs; `AtIndex` and unkeyed iteration from S11; `Len`.

**Walkthrough.** S10 and S14 dossiers.

**Human decision.** Is `field(.name)` (D3) an acceptable shape for all later app code? This is the widest API deviation and the right moment to reject it cheaply.

## Slice 5 — "Waypoints keep their identity; Revert only touches what changed"

**Visible feature.** Route waypoint editor (reorder/insert/remove), optional selected place, tool-mode enum with measuring HUD, session revert and external file sync.

**Library portion.** S11 complete (keyed, option, deref, enum variants). S12 complete. S14 patch generation and enum support.

**Walkthrough.** S11 and S12 dossiers. The upstream integration test names RST-01…RST-12 are the checklist.

**Human decision.** Do all seven S11 walkthrough steps pass with counters? This slice has the highest density of "looks right, is wrong" cases; a human should spot-check one keyed case by inspection (I6), not by screen.

## Slice 6 — "Remember where I was; fit the route; title follows"

**Visible feature.** Session persistence (coalesced), fit-to-route via watch, synchronous window title, bookmark jump in a batch.

**Library portion.** S6 complete: `Effect`, `watch`, `ImmediateEffect`, `batch`, `stop`.

**Walkthrough.** S6 dossier.

**Human decision.** First-run timing and coalescing match upstream as shown by the overlay?

## Slice 7 — "Search for a place"

**Visible feature.** Geocoding search with stale-response discard, place details behind one suspense boundary, routing-profile transition. A deterministic latency setting for walkthroughs.

**Library portion.** S7 complete; `spawn*` helpers; `ToStream`/`FromStream` if wanted.

**Walkthrough.** S7 dossier.

**Human decision.** Is the poll-object model (D6) acceptable for app authors after writing a real network operation with it? If not, this is where an adapter to the toolchain's own concurrency is commissioned — before actions build on it.

## Slice 8 — "Calculate a route; download regions"

**Visible feature.** Route action with pending/value/version; offline region multi-action with cancel.

**Library portion.** S8 complete.

**Walkthrough.** S8 dossier.

**Human decision.** Ownership rules for inputs and results accepted?

## Slice 9 — "One widget, many sources"

**Visible feature.** Shared coordinate label, optional captions, zoom slider setter, result-select callback, POI selection highlight, shared layer-row widget over erased fields.

**Library portion.** S9 complete; `Selector`, slices (rest of S5); S13 complete.

**Walkthrough.** S9, S13 dossiers and the selector step of S5.

**Human decision.** Are explicit constructors (D8) acceptable, or is a convenience layer wanted (to be designed against the second app, not Maps)?

## Slice 10 — "Tiles decode on worker threads"

**Visible feature.** Tile decoding and route calculation on a thread pool writing into reactive state; no visible change except smoothness.

**Library portion.** Multi-threaded mode switched on; `SyncStorage` semantics exercised; RGT-12, RGT-04 `threaded_chaos_effect`, RGT-11 re-expressed.

**Human decision.** Mostly not a screen decision: accept on test evidence and a soak run with the ledger at baseline. Flagged as the slice where human visual acceptance is weakest.

## The second application

After slice 5 at the earliest (the store API is then exercised) and before any API is declared stable, a second, deliberately different application challenges the public surface. Recommended contrast: **a terminal-based build/log monitor with no frame loop** — many worker threads feeding a store, a blocking executor instead of per-frame ticks, effects whose output is text, heavy use of keyed maps (not vectors), actions with long-running cancellation, and no owner tree deeper than two. It stresses exactly what Maps does not: D5 (runtime object) with several runtimes in one process, D6 with a different executor, D7 from the start, map-keyed fields (RS-13 L491–677), and whether the debug ledger is useful without a GUI.

Room left for it: no slice above freezes an API; deviations D3, D6, D8 are explicitly marked reviewable; the mixin layer (§ 4.1 of the proposal) means convenience changes land in one file.

## Order rationale in one view

| Slice | First visible on screen | New hard risk retired |
|---|---|---|
| 1 | map + status bar | weak edges, guard release, task effects |
| 2 | tile-change-only redraw | memo state machine |
| 3 | panes/panels | teardown ordering, context |
| 4 | layer panel | path triggers, comptime accessors |
| 5 | waypoints, revert | keyed slots, patch ownership |
| 6 | persistence, fit, title | scheduling semantics |
| 7 | search | async scope and cancellation |
| 8 | routing, downloads | action ownership |
| 9 | shared widgets | erasure |
| 10 | worker threads | concurrency |

Stores arrive at slice 4, before the full effect family and before async, because the store API is the largest forced deviation and deserves the earliest human veto that still has a real feature behind it.
