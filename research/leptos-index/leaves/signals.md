# Signals, guards and triggers

Start at the writer for a missed map update. Follow its subscriber identity, the lifetime of its write guard, then the readers that actually tracked it. The proposed walks require inspecting the application’s wiring as well as operating it.

## Shared source, split capabilities and reunion

An Arc signal shares two allocations, one for the value and one for subscribers. Splitting clones both references. Reunion checks subscriber identity, even for equal values. The arena variant stores the two handles in separate entries. The shared, arena and local factories therefore have different lifetime costs. See `reactive_graph/src/signal.rs:L69-L71`, `reactive_graph/src/signal.rs:L115-L132`, `reactive_graph/src/signal/arc_rw.rs:L155-L209` and `reactive_graph/src/signal/rw.rs:L173-L249`.

- [ ] **Maps review** Open two maps at identical zoom. Link a miniature overview to the first, zoom both independently, then transfer control from toolbar to keyboard. Only the linked overview follows the first. Inspect the binding that reunites the toolbar writer and overview reader. It must reject the second map’s writer even at the same zoom. Check that the overview only receives a reader and neither command knows the overview exists.
- **Zig risks** Separate handle identity from underlying source identity. Unwind a partially allocated pair without losing the shared value. Prevent reuse of an address from reviving an old pair.

## Taking a value and retiring one side

The read half can take the payload when its value reference is unique. Arena extraction consumes the arena entry before attempting that take. The writer has its own lifetime. Dropping the shared writer or disposing the arena writer lets the remaining reader take the value. See `reactive_graph/src/signal/arc_read.rs:L131-L155`, `reactive_graph/src/signal/arc_write.rs:L119-L147`, `reactive_graph/src/signal/read.rs:L125-L161`, `reactive_graph/src/signal/write.rs:L148-L192` and `reactive_graph/tests/signal.rs:L112-L142`.

- [ ] **Maps review** Finish a recorded trail while a second window still previews it. Inspect the handoff into the archive. Give the preview its own shared reader. A consuming take on another shared reader fails while the preview stays readable. Repeat with two copies of one arena reader and a live writer. The failed take removes the entry, so both copies must fail on subsequent access. Contrast a separately obtained reader with its own entry, which survives. See `reactive_graph/src/owner/arena_item.rs:L138-L145`, `reactive_graph/src/owner/storage.rs:L111-L119` and `reactive_graph/src/signal/rw.rs:L170-L184`. Start a fresh recording with the preview closed and recorder writer retired. Confirm transfer of the original points into the archive and refusal of further writes through the old recorder. A copy on every finish would mask the ownership path.
- **Zig risks** A failed take can still consume a handle. A live guard can prevent unique ownership. Never free a shared coordinate buffer twice.

## Observation, sampling and guarded reads

Ordinary reads register the current observer before attempting the underlying read unless a custom read overrides the path. A scoped read borrows through a guard. Getting a value clones it. Untracked access bypasses that subscription. The plain guard attempts a read while its async counterpart uses a blocking read. See `reactive_graph/src/traits.rs:L206-L223`, `reactive_graph/src/traits.rs:L298-L341`, `reactive_graph/src/traits.rs:L399-L408` and `reactive_graph/src/signal/guards.rs:L93-L110`, `reactive_graph/src/signal/guards.rs:L150-L157`.

- [ ] **Maps review** Pin a snapshot of a trail beside a live elevation profile. Append points and rename the trail, then reopen the pinned snapshot. The profile updates while the snapshot keeps its original data. Inspect the live reader borrowing points and the snapshot command sampling without adding a subscriber. Verify the saved bytes remain valid after replacing the original.
- **Zig risks** A copied slice still aliases the original bytes. Returning a pointer from a scoped callback can defeat the guard. Distinguish contention from disposal before deciding how to retry.

## Write completion and selective notification

Ordinary updates elect to notify even for equal results. A conditional update returning false removes notification from its guard. An untracked write can also change data quietly. Release precedes notification so a subscriber can immediately read the value. The disposed-value return of a fallible set is narrower than a guarantee that a write succeeded. See `reactive_graph/src/traits.rs:L475-L521`, `reactive_graph/src/traits.rs:L547-L570`, `reactive_graph/src/signal/guards.rs:L282-L290`, `reactive_graph/src/signal/guards.rs:L354-L368` and `reactive_graph/src/signal/arc_rw.rs:L265-L278`.

- [ ] **Maps review** Drag a route endpoint to a snapped intersection. The first observer must be able to read both final coordinates. Repeat a normal placement at the same point, then try a drag below the movement threshold. Inspect the direct observer before downstream equality filtering. The ordinary placement wakes it, the conditional rejection stays quiet. Look for a silent draft edit followed by an explicit publication if the editor stages changes.
- **Zig risks** Every exit must release a guard exactly once, before reentry. Quiet mutation is still a mutation. Avoid a blocking write on the same thread while a reader is held.

## Mapped signals and projected guards

A mapped signal projects a shared parent through read and write functions. Tracking and notifications still address the parent. A mutable projection keeps the underlying guard alive and can suppress notification. The arena wrapper resolves the shared projection at use. See `reactive_graph/src/signal/mapped.rs:L60-L106`, `reactive_graph/src/signal/mapped.rs:L158-L175`, `reactive_graph/src/signal/mapped.rs:L302-L345` and `reactive_graph/src/signal/guards.rs:L562-L605`.

- [ ] **Maps review** Edit only the bearing through a compass bound to the camera record. Pan without changing bearing. Inspect both the compass reader and its displayed value. The parent invalidation reaches the mapped reader even when the displayed bearing stays equal. Replace the camera record and turn the compass again. The new record receives the edit. Separate copied bearing state would hide this distinction from store fields.
- **Zig risks** Reacquire projections after replacement. A projected pointer must never outlive its parent guard. Preserve untracking through erased guard wrappers.

## Subscriber identity and fan-out

The signal path snapshots subscribers before marking them dirty. The bare subscriber-set implementation takes its list instead. A source reports no further change when checked because direct invalidation already marked its readers. Erased sources carry weak identity. Dead subscribers can be pruned on growth. See `reactive_graph/src/signal/subscriber_traits.rs:L49-L93`, `reactive_graph/src/signal/subscriber_traits.rs:L96-L137` and `reactive_graph/src/signal/arc_rw.rs:L287-L304`.

- [ ] **Maps review** Open and close many live scale bars and overview panes, keeping the original map open. Zoom twice. Each surviving pane follows both changes. Inspect the writer for a single source mutation and observe the subscriber set during churn. Dead entries may linger briefly, but it must stop growing with historical pane count. A redraw of all windows proves little.
- **Zig risks** Iterating mutable storage across callbacks can invalidate the cursor. Snapshotting may allocate during notification. Weak edges must check liveness even after a slot is reused.

## Value-free triggers

An Arc trigger marks subscribers without storing a changed scalar. Groups track and notify each member. An arena trigger resolves its current inner value and quietly ignores notification after disposal. See `reactive_graph/src/signal/arc_trigger.rs:L72-L85`, `reactive_graph/src/signal/arc_trigger.rs:L102-L105`, `reactive_graph/src/signal/trigger.rs:L59-L80` and `reactive_graph/src/signal/trigger.rs:L97-L102`.

- [ ] **Maps review** Keep the camera fixed. Replace an offline map pack twice, allowing each refresh to finish. The visible layer reloads both times. A combined legend follows either of two packs. Close the layer and let a delayed refresh arrive. Inspect the trigger subscriptions and confirm no camera change, timestamp signal or direct repaint call explains the refresh.
- **Zig risks** Retain the source identity without a payload. A notification already in flight cannot claim a newly reused layer slot.
