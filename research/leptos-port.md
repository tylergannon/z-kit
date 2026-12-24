# A Leptos port for Zig, proved one map feature at a time

**Start with a map you can pan, a coordinate readout you can hide and a second view you can close.** Move the pointer while the readout is hidden. The map must still work, the hidden computation must stop, and the closed view must release its work even if the user never moves the pointer again. Put the first implementation down if it takes a special case in the mouse handler to achieve that.

That small interaction is my proposed first decision point. It forces a choice about subscription identity, the lifetime of a borrow, when changes become visible and who stops a sleeping task. It needs neither a routing engine nor the rest of Z-Kit. One city is enough for the first review.

**Recommendation.** Translate the pinned Leptos graph and stores into a standalone Zig library. Keep upstream module boundaries, vocabulary, read and write capabilities, invalidation rules, timing and odd corners recognizable. Give the first app ordinary Zig and a public library import. Postpone ergonomic redesign until there is a working translation and a second client to push back on it.

**Research status** — Both independent studies and reciprocal critiques are complete. There is no Zig port or Maps application in this change. The source inventory is complete at file level. All application reviews remain open.

[Short implementation plan](leptos-plan.md) · [Three GTK releases](#three-usable-gtk-releases) · [Build sequence](#the-build-sequence) · [Manual evidence](#what-counts-as-proof) · [Subsystem map](#the-subsystem-map) · [Zig decisions](#translation-decisions) · [Cleanup obligations](#the-twelve-places-where-leaving-a-scope-does-work) · [Disagreements](#what-changed-after-reciprocal-review) · [Source material](#evidence-and-limits)

## What we are buying from Leptos

The project already has unusually good evidence of a problem worth solving. In the [two-reader experiment](reviews/025-composition/README.md), two separately optimized plans saw the same task. Updating one produced **zero completed tasks, one urgent completed task**. Replaying an assignment for the other plan did not fix it. Replaying a toggle undid the command. Both original plans were built for a single reduction. The defect arose in composing them beyond that contract.

The [full recomputation control](proofs/028-binding-baseline/README.md) gives the right public answer. I also ran a separate Rust probe against the pinned Leptos graph. Completing an ordinary task left the urgent count at zero, yet that computation began observing the task’s urgency. Marking it urgent then updated the count. Reopening it removed the dependency. Both read orders agreed. An observer of the urgent count alone skipped the equal output. This establishes lazy pull behavior in that experiment. It says nothing about a native scheduler.

Maps has an everyday version of the same problem. A traveler switches the start point from GPS to a pin at exactly the same location. The distance stays the same. The application must nevertheless stop using GPS as the start. If the next GPS fix changes the route, a correct-looking first frame concealed a broken graph.

The other crucial experiment is [the persistent inspector](proofs/012-leptos/README.md). Removing a row through a parent patch left a row-only memo showing its old value while a direct lookup returned absence. Removal through a list write woke the memo. [Upstream explicitly checks for the quiet reader](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/tests/parent_patch_removal.rs#L84-L115). Preserve that distinction. Give the inspector an explicit dependency on membership, since its lifetime exceeds the row's.

## What counts as proof

One interaction can have several correct implementations. A screenshot cannot establish a dependency graph. Pair every observed result with a **mechanism check** and a **negative control**. A reviewer should be able to explain what would break if the relevant operation were missing.

1. **Choose an observable difference.** Use two sources that can agree, two owners that can die separately, or two operations that can complete in reverse order. Give them names or distinctive values. Let the event loop settle between steps unless overlap is the point.
2. **Work backward from the screen.** Find the displayed value, the public library reader that supplies it, the owner of that reader and the underlying write. Inspect actual call sites. Add a second consumer without changing the writer. An event handler that knows which widgets to refresh disqualifies that example.
3. **Observe work separately from output.** For ambiguous cases, use existing debugger hit counts, application logs or small, passive counts inside the actual computation and consumer. Identify which view and request they belong to. Keep observations out of tracked state. Distinguish input events, recomputations, publications, host draws and resource releases. A single draw can hide many runs.
4. **Try the plausible impostor.** A tile cache is legitimate. A parallel dependency registry that decides when to run the tile reader defeats the proof. A widget registry can move an editor. A private model copy that repairs a broken field projection defeats the proof. Compare a neighboring field, an old key, a late result or a closed peer that should be unaffected.
5. **Record one decision.** Capture the application and upstream revisions, feature configuration, setup, gestures, direct observations, inspected call sites and strongest competing explanation. Mark *witnessed*, *contradicted*, *unproved* or *deliberate difference*. A difference needs its reason, consequences and upstream citation. A reviewer who cannot distinguish two explanations leaves that behavior open.

A debugger can inspect internals without making them public. A single stepped run cannot prove thread safety. For concurrency use existing tracing and repeated naturally overlapping work as corroboration, along with source review. For cleanup, inspect resources after all pending work has drained. Distinguish capacity held for reuse from live objects. No debug dashboard, special test runner, new library API or per-release machinery is a prerequisite for these walks.

## Three usable GTK releases

**Ship the café browser before porting stores.** The graph can run without the store crate. The first piece that has to work together is a tracked read, a guarded write, subscription and invalidation, an effect that can run again, and an owner that can stop it. Add memoization as soon as the list depends on the camera. A GTK event-loop adapter must service deferred graph work from the beginning. Background searches can wait.

Keep one handwritten Zig application through all three phases. GTK owns widgets, gestures and presentation. The standalone library owns dependencies. Use the same public interface a second client could import. The numbered steps below break each phase into smaller reviews. Show the two-way interaction as soon as steps 1 and 2 work, before expanding to comparison windows or autosave.

### Phase 1 · Browse a neighborhood

**Steps 1–4.** Start with one local, attributed OpenStreetMap extract, a street map and real cafés. Give each place a stable identity shared by the marker and the row. Missing hours or Wi-Fi stay unknown. Begin with two readers and one camera. Add a list derived from viewport bounds, then a selected place independent of those bounds. Clicking a marker selects it. Choosing a row selects it and requests a single camera move. Panning changes bounds without issuing another request. Keep details pinned when the selected café leaves the list. Provide a way to return to it.

This grows the graph from signals, ownership, tracking and render effects into lazy memos, equality, dynamic dependencies and independent scopes. Add context, watches and batching when comparing panes and saving bookmarks. A fixed catalog needs no editable store.

**Stop and inspect.** Pan between areas with equal café counts and different names. The rows must change. Pan away from a selection without snapping back, return from the detail pane, then close the overview while idle. Inspect the last wake and release. A gesture handler may record intent. It must never rebuild the other pane. Check that a normal GTK feedback event cannot start another camera move.

### Phase 2 · Make a trip and edit it

**Steps 5–7.** Save cafés into a trip, annotate one, reorder the stops, delete one while its inspector stays open, then reopen and merge a saved trip. Keep the source catalog separate from editable trip stops. Two visits to the same café need different stop identities.

Introduce stores through a single field, then nested projections, keyed and positional access, optional values and patches. Preserve the upstream distinction between a field changing and membership changing. Give the long-lived inspector a membership dependency.

**Stop and inspect.** Visit the same café twice. Move the second visit to the top while editing it. Only its note should change. Remove it through an import, then restore its key. Check that no old keystroke lands on the restored stop. Reject rebuilding the entire trip or reseating every editor to hide an identity bug.

### Phase 3 · Use the trip while work is in flight

**Steps 8–12.** Search twice, download regions independently, change a destination mid-route, compare partially loaded panes and record a trail. Start with repeatable delayed responses. Add actual worker overlap before claiming thread safety.

Introduce single and multiple actions, async derivations, pending-task boundaries, streams and shared access in that order. Keep the GTK wake mechanism from phase one. Each operation now has its own rules for supersession, cancellation and release.

**Stop and inspect.** Finish an old search last. The newer result must stand. Repeat after aborting the newer search and verify that the old one stays superseded. In contrast, two successful independent downloads must both survive. Close one preview mid-load and check that shared work continues for its remaining user. Inspect what the library publishes before any display filtering.

### Two independent reviews at every phase

Use the [short plan](leptos-plan.md) for acceptance. Alongside the two reviews below, assign each relevant risk to a separate investigating agent. Reopen prior risks as the application grows. Unit tests support individual changes. Independent agents decide whether each feature is complete and correct.

- [ ] **Use the app.** Give a computer-use reviewer an errand with a destination and no prescribed clicks. Record the outcome, surprises and any help required. First establish that the reviewer can actually drag, zoom and select in GTK. If using GTK Broadway for browser access, record that limitation and check native input and rendering separately.
- [ ] **Trace the app.** Give a separate reviewer the same errand. Trace each input through public writes, tracked reads, effects and cleanup. Identify a reader that should stay quiet and verify it did. Reject direct cross-pane refreshes, duplicate application state used to repair missed notifications and access to graph internals.

Repeat both reviews with fresh evidence after a failure. Keep the previous release usable throughout. These gates assess the features delivered so far. Unused capabilities, browser hydration and a later spreadsheet client remain separate checks.

## The build sequence

Use one small attributed OpenStreetMap region locally, a real native map surface, conventional controls, a handful of saved places, a multi-day trip, alternate route data and recorded GPS fixes. Begin with local data so reviewers can repeat the interaction. Introduce genuinely asynchronous providers when completion order matters. An existing renderer or a modest local raster display is enough. For the first review use two adjacent tile columns, a named starting point and a saved pin at those same coordinates. Keep the data revision and viewport size fixed. One recorded GPS fix should move the start far enough to change a rounded distance. Defer global coverage, live service integration and elaborate cartography. Do not spend the first milestone building another UI framework.

The sequence below supersedes both independent sketches. Each step starts with a usable feature. A failed decision stops expansion of the affected mechanism. The links under each decision assign all 63 [review notes](leptos-index/topics.md) to a primary review point, including one explicit desktop exclusion. A first encounter with a mechanism does not require every variant. Carry any unexercised variant forward visibly.

### 1. Pan, zoom and hide the readout

Show cursor coordinates, a zoom indicator and an independently closable overview. Use the smallest useful owner, arena and shared signal paths, split read and write handles, guards, active observer, two-way edges, a render effect and its wake channel. The initial render must be possible immediately. Subsequent renders need an executor that can wake a sleeping task and run it later. Drive that executor from a neutral event-loop turn. Keep it independent of the map API.

**Review.** Move the pointer without moving the camera. Coordinates change, the scale reader stays quiet. Hide the readout, let its branch settle, move again and show it. It displays the current position. Inspect that the hidden branch actually stopped reading the pointer. Open the overview without changing input handlers. Close it while idle and let the executor drain. The old task must release its captures. Try mounting a second reader under memory pressure and inspect both the failed mount and the original reader.

Check the same readout in a diagnostic build. Is a tracked read outside an observer distinguishable from an intentional untracked sample? Keep accidental warning suppression visible after the sample ends.

**Decision.** Can ordinary Zig express the ownership and release obligations, and can the host drive deferred wakes without putting a direct callback or whole-screen recomputation into each write? If either answer is unclear, stay here.

**Review notes** — [Shared source, split capabilities and reunion](leptos-index/leaves/signals.md#shared-source-split-capabilities-and-reunion) · [Observation, sampling and guarded reads](leptos-index/leaves/signals.md#observation-sampling-and-guarded-reads) · [Write completion and selective notification](leptos-index/leaves/signals.md#write-completion-and-selective-notification) · [Subscriber identity and fan-out](leptos-index/leaves/signals.md#subscriber-identity-and-fan-out) · [Entering and leaving a scope](leptos-index/leaves/ownership.md#entering-and-leaving-a-scope) · [Sources, subscribers and ordered edges](leptos-index/leaves/propagation.md#sources-subscribers-and-ordered-edges) · [Coalescing notifications and final wake](leptos-index/leaves/effects.md#coalescing-notifications-and-final-wake) · [Public surface and feature selection](leptos-index/leaves/values.md#public-surface-and-feature-selection) · [Diagnostics and intentional sampling](leptos-index/leaves/values.md#diagnostics-and-intentional-sampling)

### 2. Load tiles only when the visible set changes

Pan within a tile boundary, then cross it. Keep the window size and cache contents fixed. The image moves both times. The visible-set memo may recalculate both times. Only a changed set should invalidate the dependent fetch list. Inspect tile identities, since the count can stay constant across a boundary. A summary derived from the visible and missing sets must agree with the same camera revision. Leave a separate elevation memo genuinely unread.

Add the equal GPS-to-pin switch described above. Move the two inputs separately and inspect the surviving read set. Change only bearing through a camera projection and compare a mapped signal with a memoized slice. Try an ordinary same-value write and a conditional suppressed update. Direct notification, memo equality and output suppression are distinct.

Refresh a local map pack twice at a fixed camera. A payload-free trigger should wake the layer on both occasions. Confirm the pack replacement issues no camera mutation.

**Decision.** Can the implementation replace dependencies on an equal result, avoid stale combinations in converging paths and skip unused computations without special knowledge of tiles?

**Review notes** — [Mapped signals and projected guards](leptos-index/leaves/signals.md#mapped-signals-and-projected-guards) · [Value-free triggers](leptos-index/leaves/signals.md#value-free-triggers) · [Observer switching and untracked reads](leptos-index/leaves/propagation.md#observer-switching-and-untracked-reads) · [Push, check and lazy pull](leptos-index/leaves/propagation.md#push-check-and-lazy-pull) · [Arena memos, shared memos and output equality](leptos-index/leaves/propagation.md#arena-memos-shared-memos-and-output-equality) · [Projection getters and setters](leptos-index/leaves/propagation.md#projection-getters-and-setters)

### 3. Compare two places and close either pane

Split the map, override units locally, edit a shared bookmark and close one pane. Inspect the nearest context provider, independent viewer scopes and shared model. Replace a selected editor while retaining focus. Check that the prior view remains valid for the rebuild and retires once. Pause a pane, let a change be consumed while paused and resume without another write. No automatic replay is owed. Change the source again.

**Decision.** Can the model outlive either view? Can the old view release children and captures without freeing the new editor’s inputs? Review a local value on its creating thread and a shared value across panes separately.

**Review notes** — [Immediate cleanup and deferred replacement](leptos-index/leaves/ownership.md#immediate-cleanup-and-deferred-replacement) · [Pause, resume and descendants](leptos-index/leaves/ownership.md#pause-resume-and-descendants) · [Arena registration, typed access and reuse](leptos-index/leaves/ownership.md#arena-registration-typed-access-and-reuse) · [Nonreactive stored values and typed context](leptos-index/leaves/ownership.md#nonreactive-stored-values-and-typed-context) · [Retained render effects and deferred cleanup](leptos-index/leaves/effects.md#retained-render-effects-and-deferred-cleanup)

### 4. Link cameras, jump to a bookmark and autosave

Link two cameras. Inspect the immediate model reaction before the setter returns. Restore center and zoom in nested batches. Check immediate work at the outer boundary, scheduled work at the next opportunity and actual presentation separately. Include two windows because the pinned immediate batch is process-wide. Add an autosave watch on itinerary revision. Change export format, then move a stop. Only the move should save and it should use the new format. Check the owner and observer at handler entry.

**Decision.** Can the same app use immediate, scheduled, render and watch behavior without one global refresh policy? The host can combine draws. It cannot silently change the semantics of these four operations.

**Review notes** — [Scheduled effects and previous results](leptos-index/leaves/effects.md#scheduled-effects-and-previous-results) · [Watches and handler isolation](leptos-index/leaves/effects.md#watches-and-handler-isolation) · [Immediate effects, recursion and explicit batching](leptos-index/leaves/effects.md#immediate-effects-recursion-and-explicit-batching)

### 5. Edit one trip document

Give the layer panel visibility and opacity controls. Reuse a single input widget over a standalone place and a nested itinerary field. Compare a static caption, a computed label, an optional arrival estimate and a mapped setter. Rename a stop and inspect the costly route reader. Replace its parent record and inspect the same reader again. Change a genuinely unused field in a review build to check whether projection and patch numbering come from the same schema.

Add a position-based preview of the first layer. Insert a layer at the front and watch the preview follow the position. This establishes a control for the keyed editor in the next increment.

**Decision.** Can a user add a field without entering a second list of reactive paths? This is the first veto point for the store accessor design. Do not expand to collections while the API needs hand-maintained lenses.

**Review notes** — [Value wrappers and input conversion](leptos-index/leaves/values.md#value-wrappers-and-input-conversion) · [Optional input versus failed access](leptos-index/leaves/values.md#optional-input-versus-failed-access) · [Setters, callbacks and identity](leptos-index/leaves/values.md#setters-callbacks-and-identity) · [Store lifetime and identity](leptos-index/leaves/fields.md#store-lifetime-and-identity) · [Paths, ancestors and siblings](leptos-index/leaves/fields.md#paths-ancestors-and-siblings) · [Projected guards and untracked access](leptos-index/leaves/fields.md#projected-guards-and-untracked-access) · [Erased fields and common inputs](leptos-index/leaves/fields.md#erased-fields-and-common-inputs) · [Positional fields and length](leptos-index/leaves/collections.md#positional-fields-and-length) · [Field derivation and schema agreement](leptos-index/leaves/patch.md#field-derivation-and-schema-agreement)

### 6. Reorder stops without moving an edit to the wrong place

Compare the first stop by position with a selected stop by key. Reorder, insert and edit through the still-open field. Change selection among many pins. Inspect keys examined separately from highlights notified. Delete the selected stop while a separate inspector remains open, then restore its key with different values. Compare a reordered surviving record, replacement under the same key, a detached reusable editor and an actually destroyed editor.

**Decision.** Can a retained projection legitimately resolve a restored value while a queued keystroke captured for a previous incarnation is rejected? Require evidence for both. A key answers which place is meant. The view attachment and record incarnation answer whether an old event still belongs there.

**Review notes** — [Selection by key](leptos-index/leaves/propagation.md#selection-by-key) · [Key extraction, iteration and collection writes](leptos-index/leaves/collections.md#key-extraction-iteration-and-collection-writes) · [Stable segments and absent keys](leptos-index/leaves/collections.md#stable-segments-and-absent-keys) · [Stale lookup after a parent edit](leptos-index/leaves/collections.md#stale-lookup-after-a-parent-edit)

### 7. Switch travel modes, reopen and merge an itinerary

Try an optional address and a driving-only setting. Switch to walking, deliver an old edit and return to driving. Reopen a saved trip in a second window. Import a revision that moves an existing stop, removes another, edits a survivor and leaves local preview state intact. Repeat on a trip no one has expanded yet. Compare direct list mutation with a parent patch. Inspect the collection, its ancestors and the value readers in publication order. Check both skipped and custom fields.

**Decision.** Can a single library patch update a warm and a cold trip correctly? Verify identity, presence, no-op changes and ownership of discarded incoming values. Split the mode switch and import into separate review sessions if either changes the public field API.

**Review notes** — [Serialization and reconstruction](leptos-index/leaves/values.md#serialization-and-reconstruction) · [Optional and indirect data](leptos-index/leaves/fields.md#optional-and-indirect-data) · [Store serialization](leptos-index/leaves/fields.md#store-serialization) · [Nested key maps and previously unread rows](leptos-index/leaves/collections.md#nested-key-maps-and-previously-unread-rows) · [Structural removal and notification order](leptos-index/leaves/collections.md#structural-removal-and-notification-order) · [Value changes, structure changes and publication](leptos-index/leaves/patch.md#value-changes-structure-changes-and-publication) · [Primitive values and floating point](leptos-index/leaves/patch.md#primitive-values-and-floating-point) · [Option, tuple and positional sequence patches](leptos-index/leaves/patch.md#option-tuple-and-positional-sequence-patches) · [Keyed reconciliation of imported data](leptos-index/leaves/patch.md#keyed-reconciliation-of-imported-data) · [Skipped fields and custom patch policies](leptos-index/leaves/patch.md#skipped-fields-and-custom-patch-policies) · [Enum variants and payload lifetimes](leptos-index/leaves/patch.md#enum-variants-and-payload-lifetimes)

### 8. Search twice and download several regions

Run two explicit searches with controllable completion order. Finish the newer first. Its result appears while the older one is still pending. The old completion cannot replace it. Then start two fresh searches, abort the newer before either finishes and let the older finish. The older result remains superseded. Clear a different in-flight search’s displayed result and observe that clearing alone need not cancel it.

Queue three offline regions. Cancel the middle submission, finish out of order and inspect individual inputs, results, pending flags and the aggregate version. A canceled submission may finish without publishing its payload. The aggregate version can still advance.

**Decision.** Does each command use the proper library operation? A universal latest-request filter would hide bad single-action semantics and discard valid independent downloads. Inspect before UI filtering.

**Review notes** — [Single actions, abort and dispatch order](leptos-index/leaves/async.md#single-actions-abort-and-dispatch-order) · [Multi-actions and individual submissions](leptos-index/leaves/async.md#multi-actions-and-individual-submissions)

### 9. Recalculate a route while inputs change

Use an input-driven route computation. Hold it after its initial poll. Change the destination, release the provider and follow the queued work. Mark a previous route as belonging to the old destination until the new one arrives. Separately override a pending address result with a manual label. Inspect the computation version at completion. Try a cycling preference first read after suspension and compare an explicit-dependency offline loader.

**Decision.** Does the library preserve tracking across suspension and distinguish a dependency change from a manual override? Is a normal Zig provider practical to write without embedding window scheduling in the graph?

**Review notes** — [Task spawning, context and cancellation](leptos-index/leaves/values.md#task-spawning-context-and-cancellation) · [Eager derivation, fallback and reload](leptos-index/leaves/async.md#eager-derivation-fallback-and-reload) · [Poll context and manual dependencies](leptos-index/leaves/async.md#poll-context-and-manual-dependencies) · [Readiness, copied values and guarded reads](leptos-index/leaves/async.md#readiness-copied-values-and-guarded-reads) · [Owner cancellation and manual override](leptos-index/leaves/async.md#owner-cancellation-and-manual-override)

### 10. Compare two regions during loading

Open details with cached directions, delayed elevation and delayed imagery. Finish one, cancel or replace another and watch who releases the last waiting task. Switch two windows to new regions at overlapping times. Let one finish first. Observe which transition completes. Close a preview during a poll while the trip’s shared download continues. Verify the correct arena, owner and observer on resumption.

**Decision.** Can the progress boundary settle independently in each pane? Keeping an old route on screen is a design choice. It cannot substitute for showing that the library accounted for each pending operation exactly once.

**Review notes** — [Sandboxed arenas during asynchronous work](leptos-index/leaves/ownership.md#sandboxed-arenas-during-asynchronous-work) · [Suspense task accounting](leptos-index/leaves/async.md#suspense-task-accounting) · [Independent transitions](leptos-index/leaves/async.md#independent-transitions)

### 11. Record, export and archive a trail

Feed a recorded GPS track through the public stream conversion. Start a live export under its own owner. Drop only its receiver in one run. In another, clean up the owner and drain the receiver. Check which producer is still active. Use a distinct event history for a lossless recording if needed. An effect observing a latest-value signal may coalesce samples.

Attempt to transfer the trail to the archive while a preview still shares the value. A separate shared reader survives a failed take. Two copies of one arena reader can both become invalid when the entry is consumed, even on failure. Repeat with a genuinely separate reader entry. Open the saved file and inspect that it contains only values and excludes process-local handles.

**Decision.** Can the app explain who owns the bytes in every branch, including a failed transfer? Reconsider the public guard and extraction contracts if ordinary callers must guess.

**Review notes** — [Taking a value and retiring one side](leptos-index/leaves/signals.md#taking-a-value-and-retiring-one-side) · [Streams into and out of signals](leptos-index/leaves/values.md#streams-into-and-out-of-signals)

### 12. Decode tiles and refresh traffic under real overlap

Run work on a worker while a second pane changes the route. Observe a write during memo validation, during computation and during disposal. Reuse a slot while an old completion is outstanding. Compare an intentionally local stored value to a shared one. Distinguish worker-produced messages delivered serially on the UI thread from concurrent access to the graph itself.

If live marker data uses a slot map, replace one marker in a reused slot. An old handle must fail. If the app uses only vectors, leave the optional slot map adapter open.

**Decision.** Which thread and isolation claims can be supported by evidence? Keep worker-safe graph parity open if the port only has a UI-thread implementation. Smooth scrolling alone proves no memory or ordering property.

**Review notes** — [Local storage and thread affinity](leptos-index/leaves/ownership.md#local-storage-and-thread-affinity) · [Changes during validation and computation](leptos-index/leaves/propagation.md#changes-during-validation-and-computation) · [Map containers and optional slot maps](leptos-index/leaves/collections.md#map-containers-and-optional-slot-maps)

**Separate compatibility question** — [Hydration context boundary](leptos-index/leaves/ownership.md#hydration-context-boundary). This requires a suitable hydration client. A local file import cannot establish it.

## The subsystem map

The 14 rows below follow Claude’s major divisions. They lead to 63 narrower reviews from the Codex source pass. Each linked note pairs behavior with a manual Maps exercise and one to three concrete Zig risks. A mechanism may appear at several stops in the sequence. The first encounter is intentionally smaller than full compatibility.

| Responsibility | First compelling evidence in Maps | Hardest thing to preserve | Review |
|---|---|---|---|
| Graph nodes, ordered sets and observer | 1–2 · A hidden readout drops its cursor edge. An equal origin switch redirects a route. | Weak identity, iteration during reentry and restoring the enclosing observer | [Propagation](leptos-index/leaves/propagation.md) |
| Owner tree, context and cleanup | 1, 3, 10 · Close one pane while a sibling or earlier view survives. | Child cleanup, previous-run overlap and ambient restoration | [Ownership](leptos-index/leaves/ownership.md) |
| Arena, storage and nonreactive values | 1, 3, 11–12 · Recycle an editor and transfer a trail with shared readers. | Generations, type identity and thread affinity | [Storage](leptos-index/leaves/ownership.md) |
| Signals, traits, guards and triggers | 1–2, 11 · Read and write independently. Reload a pack with no camera change. | Releasing before notification and preserving ownership on a refused operation | [Signals](leptos-index/leaves/signals.md) |
| Memos, selectors and slices | 2, 6, 12 · A changed tile set propagates while a sub-tile pan stays quiet. | Changing dependencies on equality and invalidation during evaluation | [Computed values](leptos-index/leaves/propagation.md) |
| Channel, effects, watches and batching | 1, 3–4 · Dismiss an idle overview. Jump linked cameras together. | Final wake, nested immediate effects and deferred render cleanup | [Effects](leptos-index/leaves/effects.md) |
| Async derived values, suspension and transitions | 9–10 · Profile dependencies change after a wait. Two panes finish independently. | Scoped polling, manual overrides and releasing waiters exactly once | [Async work](leptos-index/leaves/async.md) |
| Actions and multiple submissions | 8 · Cancel the newest query while older work is still pending. | Owning inputs, version ordering and independent cancellation | [Commands](leptos-index/leaves/async.md) |
| Wrappers, callbacks, streams and diagnostics | 1, 5, 9, 11 · Reuse one caption control, warn on accidental sampling and export a trail. | Borrowed versus owned results, handler context and channel lifetime | [Value APIs](leptos-index/leaves/values.md) |
| Store, path and field triggers | 5 · A title change leaves coordinates alone. Parent replacement reaches both. | First-read allocation and the direction of direct versus descendant notifications | [Fields](leptos-index/leaves/fields.md) |
| Indexed, keyed, optional and variant access | 6–7 · A selected place follows its key. A missing payload refuses access. | Cached positions, absent keys and stale field addresses | [Collections](leptos-index/leaves/collections.md) · [Fields](leptos-index/leaves/fields.md) |
| Patch and reconciliation | 7 · A single remote revision changes order and content. | Publication order, discarded values and reentrant key refresh | [Patch](leptos-index/leaves/patch.md) |
| Erased fields | 5–7 · The same editor works at different model depths. | Keeping the projection context alive and forwarding untracked writes | [Field adaptation](leptos-index/leaves/fields.md) |
| Derived store and patch accessors | 5, 7 · Add a setting and preserve sibling isolation and skipped local state. | Shared field ordinals, variant checks and custom policies | [Generation](leptos-index/leaves/patch.md) |

For the opposite direction, start from [a symptom or gesture](leptos-index/themes.md). For a porting concern such as a borrow spanning a callback, start from [the risk routes](leptos-index/topics.md). For an upstream patch, use the [file ledger](leptos-index/coverage.md).

## Translation decisions

### Keep the shape until it causes a demonstrated problem

Preserve the upstream graph and store package split. Follow the [proposed file correspondence](leptos-reviews/claude-study/40-zig-port-proposal.md) for the initial translation, including distinct graph, owner, signal, computed, effect, action, store-field, collection and patch modules. Give the companion derive logic its own identifiable boundary even if Zig packages it with stores. Keep the relationship between each shared type and its arena counterpart visible. A single new generic handle that merges both would hide differences that matter on extraction and teardown.

Keep upstream names where the language allows. A reader should be able to start with a change to the Rust keyed guard and locate the corresponding Zig release path directly. Keep usable upstream examples and tests as evidence even where their implementation cannot translate literally. Separate support for Rust syntax from support for the behavior underneath it.

| Question | Initial direction | Reconsider when |
|---|---|---|
| Who supplies memory? | Give the root an explicit allocator and give independently owned objects an explicit allocation path. Keep ambient owner and observer scoped and restorable. Preserve shared arena behavior and make sandbox isolation separately selectable. | A second workspace or ownerless use silently changes scope or breaks identity. |
| How do values stay alive? | Preserve strong ownership and weak observation as distinct contracts. Give shared objects stable logical identity. Check typed arena entries on access. Keep local storage local. | The last shared reader cannot keep a value alive or a recycled entry accepts a stale handle. |
| How are Rust closures and traits represented? | Prefer ordinary functions with explicit owned or borrowed context and a known end of life. Share the layered read, write and conversion behavior. Use explicit constructors for conversions Zig cannot infer. | A simple caption needs several widget implementations, or a callback can outlive its context. |
| What replaces automatic destruction? | Prefer scoped operations for ordinary access. Keep advanced guards explicitly releasable. Assign one release authority per resource, including cancellation and error exits. | The first Maps caller can forget a release during a normal edit or must duplicate cleanup across handlers. |
| Who schedules effects? | Use an executor adapter that can run local tasks later and wake a sleeping loop, including on last release. Ordinary effects first run on a later turn. Conventional render effects initialize synchronously, then use the task path. Immediate effects can execute inline. | The app polls continuously, holds a graph lock across a callback or depends on the map’s redraw cadence. |
| Where does a batch live? | Preserve the pin’s shared immediate-effect batch. Keep UI presentation policy separate. Review any proposal to scope this per window as a behavioral deviation. | Cross-window interference makes strict compatibility unsuitable. Demonstrate it first. |
| How are fields derived? | Start with one compile-time schema shared by accessors and patching. Try a typed field selector. Compare external generation if named accessors matter. Keep key, skip and custom patch policies distinct. | A field addition requires manual path edits, or the call site loses useful type diagnostics. |
| What is a future? | Preserve pending, ready, wake, context restoration and cancellation. Decide the concrete Zig provider API against an actual delayed operation. A small poll adapter is a candidate. | Every app provider has to recreate scheduling or manually manage the graph’s observers. |
| What remains optional? | Exercise value serialization in the trip client. Record unsupported container variants, sandboxing, tracing, debug reload and hydration individually. Keep browser hydration outside the desktop acceptance claim. | A native-only feature is advertised as evidence for a path the app never entered. |

### Allocation failure is a port decision

First reads can allocate a subscriber entry or a new field trigger. A write can require a subscriber snapshot or a queue entry. A patch can require keys and notifications after a mutation has started. Passing an allocator to constructors does not settle these cases.

My starting policy is fallible setup and growth, with enough capacity secured before a visible change when practical. An incomplete dependency replacement should leave a previously usable computation retryable or retire the failing scope cleanly. If an operation cannot recover after mutation, end the affected operation or session explicitly. Never return success with a silently missing subscriber. This is a proposed Zig failure contract. The pin clears old sources before re-evaluating a memo and does not supply a Zig allocation-error protocol.

The first pressure test is a second viewer whose first subscription cannot be installed. Keep the first viewer working, inspect that the partial second reader is gone, then open it successfully. Repeat at later changes in the design, especially first field access, collection growth and pending work. Ordinary batching provides no rollback guarantee. Record any decision to make allocation failure fatal as a deliberate deviation with a reason and a defined boundary.

### Do not optimize away the comparison

The pinned selector scans registered keys and can still wake only two highlights. The store keeps absent-key segments so a watcher can observe a return. In the [keyed reference experiment](proofs/012-leptos/trace.rs#L108-L152), a warm lookup in 10,000 rows needed one key extraction. The first read after a parent swap used 10,001. Two consecutive absent reads each used 9,999. Those are key extractions, not timings. Preserve the behavior and measure these costs separately. Any future index optimization must keep the same observable identity and notification rules.

## The twelve places where leaving a scope does work

A source scan found twelve explicit destructor implementations in the pinned graph and stores. This is a finite review list for the first translation. It excludes implicit drops of fields, closures, collections, futures and reference-counted handles. Those need separate review at each ownership transfer. A Zig allocation argument alone cannot replace any of these transitions.

| Rust exit | What must happen | Maps check a reviewer can make |
|---|---|---|
| [Observer restoration](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/graph/subscriber.rs#L24-L31) | Reinstate the prior collector, including absence. | After a nested distance computation, change display units. The outer caption still reacts. |
| [Owner restoration](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/owner.rs#L574-L578) | Leave the caller’s owner installed. | Open a detail pane, then register a sibling. Closing the first must leave the sibling alive. |
| [Arena restoration](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/owner/arena.rs#L158-L168) | Restore the prior sandbox on exit from an installed scope. | Alternate delayed work in two workspaces with colliding slot numbers. Inspect which workspace receives the next allocation. |
| [Previous view restoration](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/owner.rs#L589-L614) | Restore the outer previous run before finally releasing the replaced one. Release outside the temporary borrow. | Rebuild a selected stop inside a panel rebuild. Inspect use of old text and cleanup reentry. |
| [Final owner release](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/owner.rs#L668-L704) | Clean descendants, run callbacks, unlink nodes and release their payloads outside the arena borrow. | Close a trip with a live child editor. Inspect cleanup reading its input and releasing a nested owner. |
| [Write guard](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/signal/guards.rs#L354-L368) | Release the mutable borrow before notifying, unless notification was suppressed. | An immediate observer reads both coordinates on drop of a pin. No borrowed coordinate escapes. |
| [Keyed write guard](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/keyed.rs#L373-L398) | Drop the inner guard, refresh keys, then issue the explicit collection notification if tracked. The inner drop can itself have effects. | Reorder stops, read by key from the notification, then repeat through a silent edit. Inspect the map of keys in both cases. |
| [Immediate batch](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/effect/immediate.rs#L156-L183) | Take pending work out of the batch before executing it. Only the outer exit drains it. | Restore a linked bookmark with a nested zoom adjustment. Count model reactions before paint. |
| [Last sender](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/channel.rs#L23-L40) | Wake the waiting task so an expired weak receiver can terminate and free captures. | Close an idle overview, allow the executor to drain and inspect its retained objects without moving the map. |
| [Suspense handle](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/computed/async_derived/mod.rs#L179-L206) | Remove a task. Wake empty-state waiters when the last task leaves. | Cancel one of two pending layers. The remaining layer still keeps the barrier pending. |
| [Transition restoration](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/transition.rs#L93-L121) | Restore the previous transition on every return from polling, including suspension. | Alternate two region changes. Work registered in one window cannot keep the other window waiting. |
| [Diagnostic zone](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/diagnostics.rs#L49-L53) | Restore the previous warning suppression flag. | After an intentional snapshot, the next accidental untracked use still produces its diagnostic in a diagnostic build. |

For every exit ask who owns the resource on success, on a refused allocation, on cancellation, and when a callback closes the view during cleanup. Synchronous scoped release can follow Zig’s ordinary structured cleanup. A task spanning several event-loop turns needs a persistent owner and one terminal release. A debug assertion about disposal is no substitute for keeping the borrowed storage alive.

## What changed after reciprocal review

Both studies used the [same written brief](leptos-index/brief.md) and the same source pin. Claude produced a separate file map and ten proposed slices. Codex used three parallel source readers and assembled an eight-increment plan. Both drafts existed before the exchange. The [Codex critique of Claude](leptos-reviews/codex-on-claude.md) and [Claude critique of Codex](leptos-reviews/claude-on-codex.md) are retained. This section records the decisions I took after checking the disputed passages.

| Disagreement | Resolution and consequence |
|---|---|
| Does the first map need an executor? | Yes. Claude caught the missing decision in my first sketch. Initial rendering and later wakes have visibly different timing. An immediate effect is the exception to the claim that every effect is a task. See [render effect](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/effect/render_effect.rs#L218-L243) and [immediate effect](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/effect/immediate.rs#L72-L95). |
| Does a paused view automatically catch up on resume? | No. [Owner pause and resume](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/owner.rs#L505-L544) explicitly reject replay. Test the next change. Distinguish an owner constructed while another is current from an explicitly created child inheriting pause. Test the precise constructor and effect flavor. |
| Can we prove behavior without private APIs? | Use the real library’s public behavior, passive application counts and source inspection together. Debugger inspection can supply corroboration. No mandatory runtime ledger or inference from a screenshot. |
| Is the watch handler untracked in all circumstances? | The [watch implementation](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/effect/effect.rs#L340-L362) wraps the dependency function, then calls the handler outside those wrappers. There is no unconditional untracking guard there. Treat an accidentally inherited observer during a nested executor turn as a hypothesis to investigate. |
| Does closing a stream viewer end its producer? | [Outgoing streams](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/traits.rs#L585-L605) register channel closure on owner cleanup. Losing a receiver alone does not establish producer teardown. The revised export walk distinguishes the two. |
| Does a preview survive a failed consuming read? | A shared clone can survive. An arena entry can be removed before extraction fails. Copies of that entry become invalid. A separately acquired [read handle](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/signal/rw.rs#L170-L184) has its own entry. The revised archive walk exercises all three. |
| Who rejects a stale result? | [Single actions](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/actions/action.rs#L265-L308) compare dispatch identity. Aborting the newest command does not make an earlier one latest again. [Async derivation](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/computed/async_derived/arc_async_derived.rs#L369-L438) can await the current run before handling a queued dependency change. Inspect the app’s viewport policy separately. |
| Is a canceled download still pending a bug? | [Multiple submissions](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/actions/multi_action.rs#L492-L519) can continue work, suppress the result and advance the aggregate version at completion. Observe all three. |
| Should key refresh always precede notification? | No. Compare [direct keyed guard release](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/keyed.rs#L373-L398) and [direct keyed patch](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/patch.rs#L97-L103). A structural patch can keep individual row readers quiet. A persistent inspector needs membership. |
| How much belongs in one increment? | Keep the first real scheduler. Separate pane ownership from effect modes, field editing from list identity, and list changes from patching. Put selectors, diagnostics, streams and projections on the schedule. Give true concurrency a separate verdict. |

## When to call the port useful

**The first useful subset** finishes at step 2. A person can navigate, measure and switch origins. The graph has demonstrated a changing set of readers and a lazy result whose dependencies change even on equality. If it needs direct widget refreshes or loses an update, stop adding features and fix that first.

**The first credible store client** finishes at step 7. A person can plan a trip, move stops without losing the editor, save, reopen and import changes. A second reviewer should be able to add an inspector without editing the writer or the library. A reviewer who witnesses only a rebuild of the entire trip cannot sign off.

**The full Maps challenge** finishes only after the team can name which of the 63 behaviors it witnessed, which it contradicted, which differ by design and which remain outside the chosen configuration. Do not require every optional platform feature to ship in a map. Do not count an unused feature as passing. For any claim of parity, an unexplained mismatch or an unobserved required behavior remains open. Bring back the shortest interaction that exposes each discrepancy.

**A second application is the portability check.** I would provisionally choose a spreadsheet. Freeze the Maps-facing public surface for that trial. Import a real workbook or table, edit formulas across sheets, switch between equal references, sort, undo and close a sheet while a recalculation is in flight. Check totals by an independent recomputation. Formula parsing and circular-reference handling belong to the spreadsheet. Dependency tracking should use the public graph. Any need to reach into Maps or port internals is a design finding. Claude’s terminal build monitor is the stronger alternative if the main unanswered question is executor coupling. This study does not commit to building either.

**Future upgrades.** At each upstream minor release, compare the source ledger against the new pin. Identify renamed modules and changed assertions. Play the relevant manual scenarios against the old reference, new reference and Zig behavior. Separate an upstream fix from an intentional local difference. Change the baseline only after documenting the observable consequence. Preserve the first faithful version as the control for later ergonomic or performance work.

## Evidence and limits

- **Scope.** The [pinned Leptos source](https://github.com/leptos-rs/leptos/tree/5385e265e6affb527d3bffe77d8fe6f24803195d) contains 73 files in the graph crate, 30 in stores and four in the store macro. The two runtime source directories account for 71 files and 24,598 physical lines of Rust. Their separate test directories add 25 files and 4,844 lines. Metadata, the build script and the derive companion complete the inventory. The renderer, external executor and other dependencies are outside this census.
- **Depth.** The [checked source ledger](leptos-index/coverage.md) gives every file at least one precise bookmark. This is a subsystem-level evidence map. Treat portions outside the cited passages as unverified until read. The [independent Claude study](leptos-reviews/claude-study/README.md) distinguishes full, partial and outline reads and lists [its gaps](leptos-reviews/claude-study/60-coverage-and-gaps.md). The original claim of 108 files and several end-of-file ranges there are corrected by the checked ledger.
- **What ran.** Existing Zig proofs and the Rust observations above supplied reference evidence. The source study checked citation ranges and routes. The [index audit](leptos-index/audit.md) describes the retrieval helper’s limits. No automated Maps acceptance checks were created. No claim about desktop usability, frame time, memory safety or full parity follows from this research.
- **What remains a design choice.** Allocator-error behavior, executor integration with the actual Zig toolchain, callback ownership, field access ergonomics and permission to make performance changes still need evidence from a working feature. No third-party service is required for the first two increments.
