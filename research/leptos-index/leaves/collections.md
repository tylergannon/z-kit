# Collection positions, keys and membership

Three consumers can share an itinerary. The first-stop preview follows position, an editor follows a particular stop and a persistent inspector also needs to know whether that stop still belongs to the trip. Review each separately.

## Positional fields and length

The unkeyed iterator tracks the field and snapshots its length. Forward and reverse traversal return live index projections. A projection checks current bounds while holding its guard. Length is a collection operation, not a dedicated reactive counter. See `reactive_stores/src/len.rs:L6-L25`, `reactive_stores/src/iter.rs:L98-L130`, `reactive_stores/src/iter.rs:L246-L259`, `reactive_stores/src/iter.rs:L279-L304` and `reactive_stores/tests/iter_unkeyed_whole_set.rs:L18-L45`.

- [ ] **Maps review** — Show first and last maneuver previews, reverse their directions list, then replace the route with a shorter one and finally an empty one. A retained first-position reader follows the new first instruction. An out-of-bounds projection returns absence. Verify iteration subscribes to the route’s instructions, even after root replacement, and edits to a separate favorites list leave the preview reader idle.
- **Zig risks** — A saved length cannot authorize later access. Never retain an address across a resize. Avoid unsigned underflow when forward and backward cursors meet.

## Key extraction, iteration and collection writes

Keyed traversal refreshes the key map, tracks the collection and captures a double-ended queue of keys. Each returned item resolves by key later. A list write releases its inner guard before rebuilding the keys, including on the untracked path. A tracked write also notifies the collection. See `reactive_stores/src/keyed.rs:L904-L922`, `reactive_stores/src/keyed.rs:L940-L961`, `reactive_stores/src/keyed.rs:L383-L398` and `reactive_stores/src/keyed.rs:L487-L505`.

- [ ] **Maps review** — Put two visits to the same café on a trip with different arrival times. Reverse the trip and edit the earlier visit from its still-open editor. Check both pin details and list positions. Follow the retained handle through the library’s key extraction and lookup. Distinct visit keys must survive the move even when the place name and coordinates match. Whole-list writes may wake other rows.
- **Zig risks** — Own variable-length keys. Keep key equality and hashing consistent. A key refresh can allocate after mutation, so decide how to recover from a failed rebuild.

## Stable segments and absent keys

FieldKeys separates the trigger segment from the changing index. Removed keys keep a reserved segment and a lookup can create a segment for a missing key. Addition can then wake its waiting reader. The segment is local to the containing path. See `reactive_stores/src/lib.rs:L374-L395`, `reactive_stores/src/lib.rs:L398-L435`, `reactive_stores/src/keyed.rs:L665-L696` and `reactive_stores/tests/patch_keyed_added.rs:L87-L139`.

- [ ] **Maps review** — Open a shared link to a stop before the itinerary arrives. Patch in unrelated stops, then the requested one. Confirm the waiting reader wakes on arrival and shows the requested stop. Remove it, add a different stop, then restore the original key with a changed name. Follow the original subscription’s segment across these operations. Another key must never inherit that segment.
- **Zig risks** — Reserved keys can grow without bound. Recycling must preserve outstanding readers. A stable field path alone cannot authorize an old UI event against a replacement.

## Stale lookup after a parent edit

Replacing an ancestor can leave an index stale. Lookup checks whether the collection still has the expected key at that position and scans to confirm a miss. A mismatch rebuilds keys and retries. Writers resolve before taking the mutable guard because resolution itself reads. See `reactive_stores/src/keyed.rs:L583-L637`, `reactive_stores/src/keyed.rs:L724-L745` and `reactive_stores/tests/parent_write_keyed.rs:L109-L155`.

- [ ] **Maps review** — Pin an inspector on the second stop of day two. Collapse the itinerary and replace the trip in one operation, removing day one and the first stop of day two. Edit from the inspector before reopening the list. Inspect the call sequence to ensure no intervening list traversal repaired the cache. Only the surviving stop should change. Remove it through the parent and inspect failed direct reads and writes.
- **Zig risks** — Resolve and borrow against the same model revision. Keep lookup free of conflicting locks or reentrant mutable access. Repeated missing lookups may traverse every stop.

## Nested key maps and previously unread rows

The key map records segments per field path and also maps positions back to segments. Initializing a nested map may resolve its parent, so initialization occurs outside the exclusive map lock. Patching an unread row still has to update the actual value. See `reactive_stores/src/lib.rs:L505-L545`, `reactive_stores/src/store_field.rs:L151-L176`, `reactive_stores/tests/patch_keyed_key_map.rs:L128-L156` and `reactive_stores/tests/patch_keyed.rs:L73-L105`.

- [ ] **Maps review** — Start with two days whose stops reuse the same local keys. Import changed notes while one day has never been expanded. Expand it, move it to the front and import a second change to one stop. Both imports must be visible at the right times. Verify the first lookup can initialize both levels, the moved day retains a segment different from its index, and the other day’s stop reader stays idle on the second patch.
- **Zig risks** — Reentrant initialization can invalidate borrowed hash table entries. Key type erasure must retain type checks. Keep both lookup directions consistent through allocation failure.

## Map containers and optional slot maps

Vectors use the resolved index. Hash and ordered maps look up the actual key. The optional slot map adapters cover primary, dense, hop and secondary maps. See `reactive_stores/src/keyed.rs:L78-L100`, `reactive_stores/src/keyed.rs:L119-L136`, `reactive_stores/src/slotmap.rs:L4-L43`, `reactive_stores/src/slotmap.rs:L193-L226` and `reactive_stores/tests/parent_write_keyed.rs:L227-L255`.

- [ ] **Maps review** — Keep a saved-place editor open while a bulk import changes map iteration order. Rename the place and confirm the exact stored key changed. For a slot-backed live marker layer, remove a marker and insert another in reused storage. Inspect the old handle and verify it cannot edit the new marker. Record the actual container used. A vector-only demonstration leaves these adapters unproven.
- **Zig risks** — Rehashing can invalidate value pointers. Distinguish a slot’s current generation from its integer index. A secondary map must remain associated with the right primary keys.

## Structural removal and notification order

A structural patch can leave a removed row’s own reader quiet while the collection reader reruns. Structural notifications precede ancestor and value notifications, allowing the list to dispose row effects before they run. An immediate iterator may refresh keys during notification. See `reactive_stores/tests/parent_patch_removal.rs:L84-L115`, `reactive_stores/tests/patch_keyed_order.rs:L62-L110`, `reactive_stores/tests/patch_keyed_order.rs:L113-L154` and `reactive_stores/tests/patch_keyed_order.rs:L156-L175`.

- [ ] **Maps review** — In one shared-trip patch remove a stop from each of two days, change the trip total and rename a surviving stop. Confirm both discarded row scopes retire before any queued reader tries to use missing data. The survivor’s label must update even if an immediate list reader refreshes keys. The persistent inspector should clear because it observes membership. Inspect that dependency separately. Repeat by deleting through a list write and compare wakeups. A blanket refresh can hide this difference.
- **Zig risks** — Snapshot notification targets before callbacks mutate key maps. Recheck owner liveness before queued work. Never infer presence from a cached payload alone.
