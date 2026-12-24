> **Independent draft by Claude.** Preserved for comparison. Read [Codex’s corrections](../codex-on-claude.md) and the [joint synthesis](../../leptos-port.md) before adopting its claims. Source paths are portable. Use the [checked file ledger](../../leptos-index/coverage.md) for exact ranges.

# Subsystem dossiers — reactive stores and derives (S10–S14)

Future acceptance work, same hypothetical "Maps" application and the same inspection methods **I1–I6** defined at the top of `30-subsystems-graph.md`.

The Maps document model used below (described, not coded): a *document* with a *viewport*; a list of *layers* (each with id, name, visibility, opacity, and a source description); an optional *selected place*; a *route* holding an ordered list of *waypoints* (each with stable id, label, position) and an optional result; a *tool mode* that is one of: pan, measure (with a list of points and a unit), or draw-area (with a list of vertices); and a non-reactive tile-cache handle that is excluded from reactivity.

---

## S10 — Store core: `ArcStore`/`Store`, paths, triggers, `StoreField`, `Subfield`

**Upstream:** RS-04, RS-05, RS-06, RS-07; routes A6, B6, B7, C9.

**Maps feature — layer panel bound to the document store.** The layer panel shows each layer's visibility checkbox and opacity slider; the map draws layers from the same store; a document title bar shows "N layers, K visible"; a "Reset layers" button replaces the whole layer list.

**Walkthrough.** Drag layer 2's opacity: only layer 2's map draw and layer 2's slider label rerun; layer 1's row, the viewport readout and the route panel do not. Toggle layer 2's visibility: title bar summary updates (it reads the list as a whole, so child writes reach it). Press Reset: every row and the summary update. Pan the map: nothing in the layer panel reruns.

**Reviewer must see** (overlay counters per row and per panel): sibling isolation; child → ancestor notification; ancestor → descendant notification; unrelated branch silence. These are exactly RS-04 tests L1014, L1045, L1074, L1255, L1345.

**Failure signatures.** All rows rerun on one slider → one signal for the whole store. Summary does not update on a row toggle → writers do not notify ancestors' `children`. Rows do not update on Reset → readers do not track ancestors' `this`. Route panel reruns on a layer change → notification walks too far (whole-tree notify).

**Ruling out shortcuts.** I2 for per-field signals in app state (the model must be a plain struct inside one store); I6: the library has one trigger map keyed by path, each entry holding the `this`/`children` pair (RS-04 L294–309), and the asymmetric track/notify rules of RS-05 L51–112; I5: the row's dependence is the single accessor chain from the store.

**Hard Zig risks.**
1. *Lens chain under one lock.* A subfield reader takes the root lock and then applies a chain of projection functions to reach the field (RS-07 L92–157), returning a mapped guard. In Zig the resulting pointer is unchecked: writing through one subfield while a read pointer from another is live is undetected aliasing.
2. *Untracked parent write, tracked leaf notify.* The writer must suppress the root's own notification and fire only path triggers on release (RS-07 L141; RS-04 L669–701). Two guard layers, each with a different release action, with no destructor to sequence them.
3. *Trigger map growth and path hashing.* Triggers are created lazily under a lock (RS-05 L151–176) and paths are heap sequences used as keys. Allocation happens on the *read* path; in Zig the allocator and failure mode for a read must be decided (upstream cannot fail here).

**Screen evidence cannot distinguish:** lazily created versus pre-created triggers; root-first ordering when readers are independent; whether a sibling was "diffed and found equal" (wrong — RS-03 L10–12 says no diffing) or never notified.

---

## S11 — Collection and shape fields: keyed, indexed, option, deref, enum variants, len

**Upstream:** RS-08, RS-09, RS-10, RS-11, RS-12, RS-16; RM-04 L446–650; routes A7, B8, C9.

**Maps feature — route waypoint editor and tool modes.** Waypoints are a keyed list (key = waypoint id). Rows can be dragged to reorder, removed, and inserted between others; each row edits its label. The selected place is optional and its panel reaches through the option into nested fields. The tool mode is an enum; the measuring HUD reads the measure variant's point list and unit. The header shows "N waypoints" via length.

**Walkthrough.**
* Reorder: drag row C above row A. Row counters for A, B, C do not rise (their content is unchanged); the list container's counter rises once; the route line redraws.
* Remove B while B's label editor has focus: B's row disappears without B's own reader running again and without A's or C's running (RST-05 L34, L85; RST-10).
* Insert a new waypoint D, remove it, add a different new waypoint E: E does not inherit D's row state (RST-08 L111).
* Edit C's label after the reorder: the text lands in C, not in whichever row now sits at C's old index (RST-06 L92, L109).
* Clear the selected place while its panel is open: panel shows empty, no crash (RS-10 test L579).
* Switch tool from measure to pan while the HUD is visible: HUD hides; a queued "change unit" key press that arrives after the switch does nothing and wakes nothing (RST-03 L34). Switch back to measure: HUD returns.
* While measuring, change the unit: the point-list reader does not rerun (RST-02 L36).

**Reviewer must see.** Row identity follows the key. Structural changes wake the container, not unchanged rows. Out-of-range and absent-variant access read as "none".

**Failure signatures.** Label edit lands in the wrong row after reorder → index paths used for keyed rows. All rows rerun on reorder → rows subscribe to the list. Removed row's reader runs once more (often a crash or a flash of stale data) → notification not root-first, or keys refreshed after notify (RS-08 L383–398 order). E shows D's state → slot reuse. Panic "accessed an enum field that is no longer matched" → presence predicate not consulted.

**Ruling out shortcuts.** I2 for an app-side id→row map or an app-side "row version" field; I3 from a row's label back to an `AtKeyed`-equivalent accessor; I6: key table per keyed field with stable slots (RS-04 L329–446) and the staleness check on index resolution (RS-08 L594–638).

**Hard Zig risks.**
1. *Three-step release with no destructor.* Keyed write guard: release inner guard → refresh keys → notify (RS-08 L383–398). Any other order produces removed-row reruns or stale indices; in Zig the order lives in one explicit release function that every write path must call.
2. *Key table concurrency and re-entrancy.* `with_field_keys` deliberately initialises outside the write lock (RS-04 L505–545) and there is a first-iteration deadlock regression test (RS-08 L1442). Zig offers no help detecting lock re-entry on nested keyed fields.
3. *Generic key functions and containers.* Keyed fields are generic over container (vector, hash map, ordered map, optional slot map) via `KeyedIterable`/`KeyedAccess` (RS-08 L29–133). Zig comptime duck typing can express it, but error messages and the set of supported standard containers must be decided explicitly; key types need declared hashing and equality.

**Screen evidence cannot distinguish:** stable slots from "indices that happened not to move"; whether a row that did not rerun was *not notified* or was notified and filtered; correct refusal of writes through a stale variant handle (nothing happens in both right and wrong-but-lucky cases).

---

## S12 — Patch

**Upstream:** RS-13; RM-04 L705–932; routes A8, B9.

**Maps feature — session reload and file sync.** "Revert to saved" loads the session file into a fresh document value and patches the live store with it. A file watcher does the same when the session file changes on disk. An imported route (GPX) patches only the route branch.

**Walkthrough.** Change one layer's opacity and one waypoint label; press Revert. Only that layer row and that waypoint row rerun; viewport, other rows and tool HUD stay silent. Edit the session file externally to remove a waypoint and rename another: container reruns once (structure), the renamed row reruns, the others do not, the removed one does not (RST-05 L137; RST-07 L88). Revert with nothing changed: zero counters move. Revert when the saved tool mode is a different variant: HUD switches (whole enum notified, RM-04 L898–904). The tile-cache handle is untouched by any patch (RST-11).

**Reviewer must see.** Notification count proportional to differences, not to model size. Structural and value changes separated.

**Failure signatures.** Everything reruns on Revert → patch implemented as `set`. No-op revert moves counters. Keyed rows never read before the patch show stale values afterwards (RST-07 L73). A row that left and returned shows its old value (RST-08 L49–98).

**Ruling out shortcuts.** I2 for app-side diffing before calling `set` on individual fields (the diff must be the library's); I5: the feature is the single patch call on the store.

**Hard Zig risks.**
1. *Consuming the new value.* Rust patch takes `new` by value and moves unchanged or changed parts in; leftovers are dropped automatically. In Zig, each field of the new value is either moved into the store (old one must be freed) or discarded (new one must be freed). A single wrong branch leaks or double-frees, only on particular diffs.
2. *Path arithmetic must match the accessors.* Patch numbering (`push(0)`, `replace_last(idx+1)`, variant-local indices; RM-04 L801–805, L832–881) must equal accessor numbering (RM-04 L427–436, L511–513) including across skipped fields. Both are comptime-generated in Zig from the same reflection; they must share one numbering function.
3. *Key table preconditions.* Patch must consult only existing key tables and never create an empty one (RM-04 L763–778). An "obvious" get-or-create helper reintroduces the bug the upstream comment describes.

**Screen evidence cannot distinguish:** a correct patch from "set + every reader filtered by a memo" unless counters sit directly on readers; memory correctness of moved/discarded parts.

---

## S13 — Type-erased fields: `Field`, `ArcField`

**Upstream:** RS-14, RS-15; RST-12; route A9.

**Maps feature — one layer-row widget, many parents.** The same row widget edits a layer that lives in the document's keyed layer list, a layer inside an optional "preview layer" field, and a layer reached through an indexed (unkeyed) list of base maps. The widget takes an erased field of layer.

**Walkthrough.** Show the three rows together. Edit each: only its own backing location changes and only its consumers rerun. Replace the whole base-map list: the row bound into it follows (RST-12 L90, L102). Delete the store's pane while a detached row editor window is open: the editor reports the field as disposed (RS-15 test L376).

**Reviewer must see.** One widget type. Notifications and untracked writes behave as with the concrete field (RS-15 test L450).

**Failure signatures.** Three widget variants. Erased row misses ancestor updates. Write through erased field notifies the whole store.

**Ruling out shortcuts.** I1: widget parameter is the library's erased field; I6: erasure forwards every `StoreField` operation rather than snapshotting a path at creation.

**Hard Zig risks.**
1. *Ten captured closures* (RS-15 L26–44) become one vtable + one reference-counted context holding the concrete field by value; the concrete field itself holds its parent by value, so erasing deep chains copies and counts references at every level.
2. *Erased guards.* Reader and writer guards are erased too (RS-15 L58–74); the release discipline of S4/S10 must survive erasure — the erased guard must carry its own release function.

**Screen evidence cannot distinguish:** forwarding from snapshotting until an ancestor is replaced.

---

## S14 — Derive-generated behaviour

**Upstream:** RM-04 (full); routes A6–A8.

**Maps feature — the document model itself.** Every accessor used in S10–S13 is generated from the model definition, not written by hand. A later change adds a field ("attribution text") to the layer type.

**Walkthrough (inspection-led).** An agent adds the new field to the model and binds it in the layer row without writing any lens or path code; the row shows and edits it; sibling isolation holds for the new field immediately. The agent marks a field as skipped and confirms no accessor exists for it and patch leaves it alone. The agent attempts to declare two modes on one field and gets a compile-time diagnostic.

**Reviewer must see.** No hand-written accessor, lens or path constant anywhere in the app. Path segments derived from declaration position, shared by accessor and patch.

**Failure signatures.** App contains per-field lens functions or literal path numbers. Adding a field in the middle of the struct breaks patch notifications for later fields (accessor and patch numbering disagree).

**Ruling out shortcuts.** I2 for literal segment numbers and hand-written field getters; I6: one comptime generator in the library serving both `Store`- and `Patch`-equivalents.

**Hard Zig risks.**
1. *Zig cannot generate named methods.* Rust emits a trait with one method per field. Zig comptime can build types and select on field names but cannot add declarations. The accessor shape must change (see `40-…` § 4.3: `field(.name)`), an unavoidable API deviation that touches every call site.
2. *No attributes.* `#[store(key…)]`, `#[store(skip)]`, `#[patch(…)]` need a home: a conventionally named declaration inside the model type. Misspelt option names must be compile errors, or options will be silently ignored.
3. *Enum payload lenses.* Rust pattern-matches the variant and panics on mismatch (RM-04 L535–548). Zig tagged-union payload access on the wrong tag is safety-checked only in safe build modes; in fast release builds it is undefined behaviour, so the presence check must be unconditional.

**Screen evidence cannot distinguish:** generated from hand-written accessors (inspection only).
