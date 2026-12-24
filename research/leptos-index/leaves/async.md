# Async computations, actions and transitions

Trace a route lookup from the read that starts it through suspension, completion or retirement. Actions cover explicit commands. Each review assumes a local trip planner with controllable delays, so a reviewer can see which operation actually finished first. No live sharing service is required.

## Eager derivation, fallback and reload

Shared and arena forms expose worker-capable and thread-local constructors. Ordinary derivation polls immediately, uses a supplied fallback during a pending load and can retain the previous result during refresh. The inner loop decides whether to rerun, suppresses self-notification and restores pending dirty state after publishing. A change during a load can queue another run. Maps must separately prevent an older route from being labeled as the current destination.

`reactive_graph/src/computed/async_derived/async_derived.rs:L157-L186` · `reactive_graph/src/computed/async_derived/async_derived.rs:L204-L242` · `reactive_graph/src/computed/async_derived/arc_async_derived.rs:L308-L330` · `reactive_graph/src/computed/async_derived/arc_async_derived.rs:L356-L399` · `reactive_graph/src/computed/async_derived/inner.rs:L29-L87` · `reactive_graph/src/computed/async_derived/arc_async_derived.rs:L469-L515` · `reactive_graph/tests/async_derived.rs:L108-L139`

- [ ] **Maps review** Restore a cached trip while its detail pane is closed. Verify the first route refresh starts before the pane reads it. Open the pane and change the destination during loading. Inspect the prior route’s identity and the queued rerun. The final arrival time must follow the last destination without a second gesture. Check where the UI distinguishes cached from current data.
- **Zig risks** Preserve the previous result while readers borrow it. A completion can erase an intervening change. Thread-safe storage can still contain a thread-affine payload.

## Poll context and manual dependencies

A scoped future captures its owner and optionally its observer, reinstalling them on each poll. Automatic tracking rediscovers sources across suspension. Manual tracking binds an explicit source and runs the future untracked. With an available initial value that path can skip initial polling.

`reactive_graph/src/computed/async_derived/mod.rs:L25-L90` · `reactive_graph/src/computed/async_derived/arc_async_derived.rs:L288-L305` · `reactive_graph/src/computed/async_derived/arc_async_derived.rs:L563-L600` · `reactive_graph/tests/async_derived.rs:L353-L409`

- [ ] **Maps review** Let bicycle routing read hill preference only after elevation data arrives. Change that preference after loading, then switch to walking and change it again. Verify only cycling reacts. Compare an offline pack refreshed by an explicit revision whose loader samples the same preference. Inspect each resumed observer and show the offline pack waits for its revision.
- **Zig risks** A suspended continuation cannot hold stack references. Interleaved windows can inherit the wrong owner or observer. Error paths must restore the caller’s context.

## Readiness, copied values and guarded reads

Readiness alone, awaiting a cloned result and awaiting a borrowed result all wait for loading to clear. Tracking happens after that wait. The value and reference paths can still need to wait for a writer. Publishing pairs the loading flag with extraction of registered waiters.

`reactive_graph/src/computed/async_derived/future_impls.rs:L54-L74` · `reactive_graph/src/computed/async_derived/future_impls.rs:L122-L157` · `reactive_graph/src/computed/async_derived/future_impls.rs:L200-L230` · `reactive_graph/src/computed/async_derived/arc_async_derived.rs:L479-L509` · `reactive_graph/tests/async_derived.rs:L490-L524` · `reactive_graph/tests/async_derived.rs:L555-L614`

- [ ] **Maps review** Request export while the route is loading. Inspect the readiness indicator, a copied export snapshot and the profile viewer’s borrowed geometry. Let a writer finish and change the route again. Both consumers must wake, the saved snapshot must remain unchanged and the viewer must release the old guard before refresh. Confirm progress comes from registered waiters rather than a polling timer.
- **Zig risks** Registering a waiter after the last wake can hang the UI. Borrowing a polyline across replacement risks stale memory. A copied slice alone leaves the backing allocation shared.

## Owner cancellation and manual override

Owner cleanup aborts polling and accounts for cleanup during a poll. Sandboxed arenas bind the reload task to its originating arena. An explicit write increments the derived version and releases pending suspense handles so a conflicting earlier computation can be discarded.

`reactive_graph/src/computed/async_derived/arc_async_derived.rs:L229-L258` · `reactive_graph/src/computed/async_derived/arc_async_derived.rs:L414-L451` · `reactive_graph/src/computed/async_derived/arc_async_derived.rs:L738-L768` · `reactive_graph/tests/async_derived.rs:L142-L180` · `reactive_graph/tests/async_derived.rs:L184-L229`

- [ ] **Maps review** While reverse geocoding is pending, enter a custom stop label through the writable derived value. Release the delayed lookup and verify the label survives because the versions differ. Repeat in another window, close it and reuse its pane before completion. Inspect cancellation before any resumed access to old state. A hidden late repaint alone is insufficient.
- **Zig risks** Cancellation may race a running callback or originate inside it. Distinguish operation version from owner generation. Release canceled output buffers exactly once.

## Suspense task accounting

Reading under a suspense context associates the computation with pending task handles. Shared handles support one release through several paths. Removing the last task wakes registered empty-state waiters. A separate local-resource notifier delivers a one-shot indication. This layer provides accounting, leaving placeholder rendering to the view.

`reactive_graph/src/computed/async_derived/mod.rs:L110-L131` · `reactive_graph/src/computed/async_derived/mod.rs:L134-L176` · `reactive_graph/src/computed/async_derived/mod.rs:L181-L218` · `reactive_graph/src/computed/async_derived/arc_async_derived.rs:L691-L729`

- [ ] **Maps review** Open a route card with cached directions, delayed elevation and delayed photos. Release photos first. Inspect that the cached read leaves no outstanding task, the card stays pending for elevation and the final release wakes the waiting view. Repeat with a manual elevation override. Check both paths reach one empty transition through shared handles. A local-only provider should consume its one-shot notice at most once.
- **Zig risks** Multiple readers can double-release a task. Contention can masquerade as an empty list. A closed panel can leave a stale waiter.

## Independent transitions

A transition installs a registration context around each poll, restores the previous one and joins the registered receivers after the action finishes. An initially pending derived created inside the action can delay completion without being awaited directly. Keeping an old route visible is a separate Maps choice.

`reactive_graph/src/transition.rs:L40-L77` · `reactive_graph/src/transition.rs:L93-L121` · `reactive_graph/src/computed/async_derived/arc_async_derived.rs:L332-L342` · `reactive_graph/tests/transition.rs:L20-L48` · `reactive_graph/tests/transition.rs:L50-L102`

- [ ] **Maps review** Switch regions in two windows while both transitions overlap. Hold the first window’s newly created layer and release the second. Only the second window should report completion. Inspect that the layer registered in its own transition and the initiating action finished without explicitly awaiting it.
- **Zig risks** A process-wide current transition mixes windows. Captured registrations can outlive the initiating call. A canceled child must release its completion receiver.

## Single actions, abort and dispatch order

Single actions track input, in-flight count, latest dispatch, result and completion version. Local and worker dispatch check which request is newest before replacing the result. Pending reflects all outstanding work. Aborting stops local polling without guaranteeing reversal of external work. Clearing the result is a separate operation.

`reactive_graph/src/actions/mod.rs:L3-L6` · `reactive_graph/src/actions/action.rs:L233-L255` · `reactive_graph/src/actions/action.rs:L265-L308` · `reactive_graph/src/actions/action.rs:L320-L362` · `reactive_graph/src/actions/action.rs:L544-L547` · `reactive_graph/tests/action_dispatch_order.rs:L53-L82`

- [ ] **Maps review** Request two share previews for a trip and finish the newer one first. Its result must remain visible while the older request is pending and after it finishes. Inspect that only the accepted completion advanced the version. Input should clear after both settle. Hold a third preview pending, clear the displayed value, then release it. Clearing alone must allow the third result to arrive. Abort a fourth while still held, then release the provider and confirm no fourth result is accepted. Finally dispatch A and then B. Abort B while both are held, let the abort settle and finish A. The dispatch counter does not roll back. A remains superseded and the result version should stay unchanged. Inspect the action store before any UI filtering.
- **Zig risks** Dispatch input must outlive the call. Abort and completion must consume the pending count once. Suppressing a stale receipt cannot undo an external write.

## Multi-actions and individual submissions

Each dispatch appends a submission with its own input, pending, canceled and value signals. Cancel flags suppress late values but work may continue. Completion clears input and pending and increments the aggregate version even for a canceled submission. A synchronous submission takes an already-known result.

`reactive_graph/src/actions/multi_action.rs:L492-L519` · `reactive_graph/src/actions/multi_action.rs:L562-L573` · `reactive_graph/src/actions/multi_action.rs:L644-L692` · `reactive_graph/src/actions/multi_action.rs:L772-L806`

- [ ] **Maps review** Queue three offline region downloads, cancel the middle one and finish in reverse order. Add an immediately rejected invalid region. Inspect individual submission identities and completion counts. A canceled row can remain pending until completion and must receive no successful result. The other receipts stay associated with their original regions, including after the display is sorted.
- **Zig risks** A growing submissions list can invalidate references. Shared results can outlive the view. Cancellation must still free discarded bytes and complete bookkeeping.
