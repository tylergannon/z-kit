# Codex · Three ways the GTK port could fail

Ordered by potential damage, how often ordinary use exposes it and how difficult it would be to spot. These are prospective Zig failures. The source describes the Rust behavior we need to preserve. All bookmarks refer to the [pinned source](../leptos-index/coverage.md).

## 1. A closed pane leaks or its replacement receives an old callback

**Why first.** Every pane will face this on day one. A job waiting for the next map update still holds data. When the last sender disappears, the job needs a chance to learn that it should quit. Free the data while a callback can still reach it and the same mistake becomes an invalid memory access. Reuse the slot and a late callback can find a completely different pane.

The [render loop](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/effect/render_effect.rs#L222-L246) retains captures across waits. The [last sender wakes its weak receiver](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/channel.rs#L23-L74). [Graph subscriptions use weak references](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/graph/subscriber.rs#L160-L176). [Final owner release](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/owner.rs#L668-L704) separates child cleanup, callbacks and removal from destruction of values.

**Phase 1 contract.** Stop admitting UI events on detach. Identify queued targets by generation and acquire a live reference for the entire use, with disposal serialized against acquisition. A one-time validity check before a thread switch is insufficient. Give a sleeping job a guaranteed shutdown path. Release its captures exactly once, including a failed mount. Preserve the separate lifetime of the shared model.

**Catch it.** Close an idle overview repeatedly without touching the map. Separately, close after a pan but before the queued draw runs, then reopen immediately. Let the loop drain. Inspect live effects, retained payloads, listeners and task stacks against a warmed baseline. An old job may finish releasing its own resources. It must never draw into the replacement. Process memory alone can reflect reusable caches.

## 2. An edit reaches the wrong visit or freezes the app

**Why second.** An editor can persist a perfectly valid note on the wrong record. Even a single UI thread can reenter an observer before a mutation is safe to read. Reordering a growing array can invalidate an address held by an earlier callback.

Rust [releases the mutable guard before notification](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/signal/guards.rs#L354-L368). The [keyed writer resolves before borrowing](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/keyed.rs#L724-L746) and the [collection guard refreshes keys after inner release](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/keyed.rs#L383-L398). The inner release can itself notify. A [parent patch can leave a row-only reader quiet](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/tests/parent_patch_removal.rs#L84-L115).

**Phase 1 contract, phase 2 proof.** End mutable access before observers run. Keep no borrowed row address over a callback or suspension. Resolve a stable visit key again under safe access. Check the editor attachment and record lifetime before committing. An inspector that outlives a row must also observe membership. If key refresh can fail, reserve before mutation or make stale indices unusable until recovered.

**Catch it.** Edit the second of two visits to one café. Reorder, grow the list, delete by import and restore the same key before delivering the delayed edit. Check both the live and reopened trip. A legitimate edit follows a move. An edit from a destroyed visit reaches neither record. Inspect the first synchronous reader and its borrow state.

## 3. Work in progress erases a newer change

**Why third.** A race can leave the screen plausible forever. Two readers begin computing against an old map revision, a write arrives and both finish. If either unconditionally marks the result clean, every later reader may trust stale data. The risk increases sharply once shared workers arrive.

The [memo states](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/computed/inner.rs#L27-L45) preserve changes [during validation](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/computed/inner.rs#L168-L183) and [at publication](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/computed/inner.rs#L213-L248). [Two racing reads may both return old values](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/tests/memo_threads.rs#L237-L305). The next read must recover. A separate [single-action dispatch counter](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/actions/action.rs#L265-L305) addresses out-of-order searches.

**Phase 1 contract, phase 3 proof.** Preserve pending invalidations through a run. Keep UI state confined to the UI loop initially. Transfer owned results from workers and serialize acceptance with publication. A search needs a current dispatch identity. Downloads have individual identities. Neither policy replaces the memo state machine.

**Catch it.** First switch between two areas with identical counts and different cafés. Later, pause two actual shared-graph readers after capturing an old revision and change the source. Release them in both orders and inspect the next read without another gesture. Compare against current source data. Separately reverse search completions and finish two independent downloads. Record library publications before any UI filtering. A serialized UI queue cannot prove shared-memory correctness.
