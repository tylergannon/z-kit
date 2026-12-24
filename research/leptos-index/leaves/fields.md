# Nested stores and field access

Start here for one shared trip edited in multiple windows. A store retains a nested value and attaches reactive triggers to paths into it. The checkboxes below ask a future reviewer to follow actual application calls as well as inspect the display.

**Scope.** The crate extends the graph with nested field access. Serialization and slot map support are opt-in. The build file delegates to the workspace. See `reactive_stores/README.md:L5-L15`, `reactive_stores/Cargo.toml:L12-L28`, `reactive_stores/Makefile.toml:L1-L1` and the public module surface in `reactive_stores/src/lib.rs:L265-L292`.

## Store lifetime and identity

ArcStore clones share the value, trigger table and key map. Store wraps that shared form in an arena item. Copies compare by arena identity and disposal invalidates the item. The local constructor permits thread-bound values. See `reactive_stores/src/lib.rs:L588-L606`, `reactive_stores/src/lib.rs:L626-L636`, `reactive_stores/src/lib.rs:L712-L754` and `reactive_stores/src/lib.rs:L786-L837`.

- [ ] **Maps review** — Open one trip in two windows and an identical copy as a third trip. Rename in the first, close it and continue editing in the second. Only the shared pair should agree. Verify that both use one underlying store, the independent copy has its own identity and a closed window’s local draft handle refuses access even after reopening.
- **Zig risks** — Copying a handle must not silently copy ownership. Preserve the shared model until the last legitimate owner releases it. Reject off-thread use of local payloads.

## Paths, ancestors and siblings

A path is a sequence of numeric segments. The trigger map lazily supplies a direct and a descendant trigger per path. Reading subscribes to both at the leaf and only the direct trigger at each ancestor. A guarded leaf write wakes ancestor descendant triggers in root-first order, then the leaf’s descendant and direct triggers. See `reactive_stores/src/path.rs:L40-L70`, `reactive_stores/src/lib.rs:L294-L320`, `reactive_stores/src/store_field.rs:L48-L66` and `reactive_stores/src/store_field.rs:L85-L111`.

- [ ] **Maps review** — Edit only the destination name. Its pin caption and a summary that reads the entire destination should reevaluate. A route calculation reading coordinates alone must stay idle. Then replace the whole destination, changing its coordinates. Verify in a debugger that the same route reader now runs via the ancestor subscription. A full redraw with equal output fails to show this distinction.
- **Zig risks** — Own path keys beyond temporary traversal. A first read may allocate triggers and edges. Keep a failed registration from leaving a half-connected reader.

## Projected guards and untracked access

Subfield appends a segment, maps a parent guard and suppresses that guard’s broad notification before selecting narrower triggers. The untracked writer suppresses its own notifications too. See `reactive_stores/src/subfield.rs:L101-L151`, `reactive_stores/src/subfield.rs:L229-L240` and `reactive_stores/src/lib.rs:L1483-L1517`.

- [ ] **Maps review** — In a route draft, restore a coordinate pair silently during import, then publish the completed draft through its parent. Inspect the stored coordinates before publication and confirm no intermediate route request. Next drag the pin normally. Verify an observer can read both coordinates after release of the write guard and sees no half-edited pair. Inspect the two paths to rule out a timer masking extra writes.
- **Zig risks** — A mutable projection cannot survive parent movement. Release the borrow before waking readers and on every error exit. Avoid double notification from nested guards.

## Optional and indirect data

Optional access adds a segment and rechecks presence under the current guard. Mapping can subscribe to presence or sample it untracked. Dereferencing a boxed value preserves the parent path. See `reactive_stores/src/option.rs:L53-L81`, `reactive_stores/src/option.rs:L98-L126`, `reactive_stores/src/option.rs:L268-L288`, `reactive_stores/src/deref.rs:L76-L95` and `reactive_stores/tests/track_ancestors.rs:L47-L82`.

- [ ] **Maps review** — Keep a details pane open on a waypoint’s optional detour. Clear the detour in a second window and then add a different one. Confirm the absence display and subsequent new details. Inspect the previously captured field while absent for refused reads and writes, then for access to the new payload. Replace the containing waypoint and verify its boxed instructions update. Changing only its label must leave the instructions reader idle.
- **Zig risks** — A pointer captured while present may dangle on removal. Keep the tag and payload stable during projection. A live path can resolve again, so a delayed edit needs separate target validation.

## Erased fields and common inputs

ArcField hides the concrete accessor chain behind operations for paths, triggers, guards, key lookup and disposal. Field places this adapter in an arena. Its disposal check concerns that arena item. A live adapter still needs fallible access to the underlying store. SignalOrFn lets reactive inputs delegate to tracked reads. See `reactive_stores/src/arc_field.rs:L155-L195`, `reactive_stores/src/field.rs:L22-L33`, `reactive_stores/src/field.rs:L267-L299`, `reactive_stores/src/signal_or_fn.rs:L14-L40`, `reactive_stores/src/signal_or_fn.rs:L97-L129` and `reactive_stores/tests/track_ancestors.rs:L89-L111`.

- [ ] **Maps review** — Use one rename control for a trip title and a nested stop title. Open a read-only preview that accepts either a direct field or a computed label. Replace the parent trip, edit through the still-open control, then close the source trip. Confirm that the control follows replacement and loses access on disposal. Trace both field types through the same adapter and the preview through tracked input reads. A copied string with a manual refresh is insufficient.
- **Zig risks** — Erased function contexts and guards need explicit ownership. Preserve type and thread affinity. Avoid cycles between stored callbacks and the object being edited.

## Store serialization

The optional serializer reads the value through a tracked access. Deserialization constructs a fresh synchronous or local store. Runtime subscribers, paths and ownership identities are outside the serialized value. See `reactive_stores/src/serde.rs:L8-L40`.

- [ ] **Maps review** — Save a trip, leave the original window open and load a second copy. Compare stop order and notes, then edit the copy. The original must stay unchanged. Inspect the saved data and the load path to confirm the store adapter writes only the model and constructs a fresh store. Direct export of an unrelated model copy cannot establish adapter coverage.
- **Zig risks** — Loaded slices must outlive the input buffer. Discard a partially decoded store on error. Keep one-shot exports outside accidental tracking scopes.
