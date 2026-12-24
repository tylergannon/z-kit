# Propagation and computed values

Follow a route edit from the graph interfaces through a lazy computation to its downstream readers. Each proposed review pairs an interaction with a source or debugger check. Identical pixels alone cannot prove dependency changes.

## Sources, subscribers and ordered edges

The graph exports node, source and subscriber roles, keeping the sets private. A memo plays both roles. Erased handles compare by identity and forward through weak references. An expired target cannot report a change. The sets use ordered hash sets despite the introductory comment about vectors. Removal preserves order, and subscribing at capacity prunes dead entries.

`reactive_graph/src/graph.rs:L4-L12` · `reactive_graph/src/graph/source.rs:L12-L31` · `reactive_graph/src/graph/source.rs:L99-L118` · `reactive_graph/src/graph/subscriber.rs:L151-L181` · `reactive_graph/src/graph/sets.rs:L13-L44` · `reactive_graph/src/graph/sets.rs:L63-L93`

- [ ] **Maps review** Open a pin in a bubble and an inspector. Close the bubble, then delete the pin. The inspector must show absence without running a child formatter on a dead pin. Inspect the shared source’s subscribers before and after closing. Verify duplicate reads register once and the ordered set preserves insertion order among survivors. A parent-first display alone cannot establish graph ordering.
- **Zig risks** Slot reuse can impersonate a dead weak handle. Growing either half of an edge can fail. Unordered removal can reverse parent and child notification.

## Observer switching and untracked reads

A thread-local observer defines the active reader. Scoped replacement saves the enclosing subscriber. Untracking suspends collection for a call. A memo can replace all sources during recomputation even when its output compares equal.

`reactive_graph/src/graph/subscriber.rs:L7-L54` · `reactive_graph/src/graph/subscriber.rs:L129-L143` · `reactive_graph/src/graph/subscriber.rs:L212-L234` · `reactive_graph/src/computed/inner.rs:L186-L211` · `reactive_graph/tests/memo.rs:L208-L285`

- [ ] **Maps review** Switch a distance badge from GPS to a pinned start at the same coordinates. It should keep the same text. Move GPS, then move the pin. Only the latter should recalculate distance. Inspect the changed source set. An untracked zoom sample for diagnostics must add no dependency, and a units read after the nested computation must still belong to the badge.
- **Zig risks** Restore the previous observer on errors and nested exits. Avoid publishing half-collected edges if a read needs allocation. Keep borrowed samples within the synchronous call.

## Push, check and lazy pull

Dirty means a definite change, check means a possible change. Memos propagate checks downstream, validate upstream on demand and avoid downgrading dirty to check. A changed value marks subscribers dirty while exempting the observer already pulling it. The diamond fixture joins two paths from one input.

`reactive_graph/src/graph/node.rs:L1-L27` · `reactive_graph/src/computed/inner.rs:L101-L139` · `reactive_graph/src/computed/inner.rs:L149-L184` · `reactive_graph/src/computed/inner.rs:L221-L249` · `reactive_graph/tests/memo.rs:L168-L205`

- [ ] **Maps review** Drag one stop so both walking distance and travel time change. A single summary must show the new pair together. Inspect its evaluations for one settled edit and verify both branches read the same itinerary revision. Leave an elevation calculation unobserved during the edit. It should first run when the profile opens.
- **Zig risks** Never hold a relocatable slot address across upstream evaluation. Reentrant notification can schedule the current reader twice. A failed calculation must leave a retry path.

## Arena memos, shared memos and output equality

The arena memo wraps a shared memo and can be explicitly disposed. Untracked reads still refresh stale values. The shared constructor can compare borrowed values or transfer the previous value to a computation that returns a change flag. A custom comparator returns true for a change.

`reactive_graph/src/computed/memo.rs:L108-L143` · `reactive_graph/src/computed/memo.rs:L290-L330` · `reactive_graph/src/computed/arc_memo.rs:L113-L169` · `reactive_graph/src/computed/arc_memo.rs:L322-L337` · `reactive_graph/tests/memo.rs:L290-L334`

- [ ] **Maps review** Open two windows sharing a route profile and give each its own rounded distance caption. Move a stop within the rounding interval, then across it. Inspect that the shared profile refreshed once per demanded change, the caption consumer skipped the equal result and the surviving window still works after its peer closes. Confirm the shared computation can reuse its owned profile buffer.
- **Zig risks** Reusing a buffer while a reader borrows it can corrupt an older view. Distinguish releasing an arena handle from releasing the last shared owner. Clarify who frees the previous value on failure.

## Projection getters and setters

A read slice is a memo over one signal. A write slice updates that signal through a caller-supplied setter. Unrelated getters can run again, while equal projected outputs suppress downstream changes.

`reactive_graph/src/computed.rs:L87-L129`

- [ ] **Maps review** Edit zoom through a camera control. The compass should retain its bearing. Inspect the zoom setter mutating a shared camera record and the bearing projection comparing equal. Independent camera fields wired to separate signals would bypass this feature.
- **Zig risks** A projection into a replaceable record can dangle. A setter that mutates siblings invalidates the claimed field boundary.

## Selection by key

The selector tracks per-key signals. When the source differs it scans registered keys and notifies matches of either the old or new value. The matching function can be custom. Removal and clearing control retained entries.

`reactive_graph/src/computed/selector.rs:L75-L149`

- [ ] **Maps review** Select successive search results in a long list. Only the old and new highlights should need updates for equality matching. Inspect the selector loop and distinguish keys examined from rows notified. Clear results and verify the app releases registrations it no longer needs.
- **Zig risks** Retained string keys require owned bytes. Removing a registration still shared by another row can silence a live reader. Custom matching can select several keys.

## Changes during validation and computation

Memo states distinguish checking, running and pending marks during a run. Dirty wins over check. The threaded fixtures allow an in-flight read to finish with the earlier snapshot and require the next read to observe the change.

`reactive_graph/src/computed/inner.rs:L26-L55` · `reactive_graph/src/computed/inner.rs:L168-L182` · `reactive_graph/src/computed/inner.rs:L226-L231` · `reactive_graph/tests/memo_threads.rs:L64-L90` · `reactive_graph/tests/memo_threads.rs:L344-L383`

- [ ] **Maps review** Pause a route cost calculation after it reads traffic. Change traffic directly and update a toll estimate that still rounds to the same value. Resume and demand the cost again without another gesture. Inspect both arrival orders for the pending dirty mark. If all writes wait for the UI thread, record concurrent parity as unproven.
- **Zig risks** Lock order matters when validating dependencies. Clearing a mark on completion can lose a concurrent update. A worker must retain its inputs through disposal.
