# reactive_stores

Single-threaded, by-value stores for Zig 0.17.1. The package imports only
`std` and the sibling `reactive_graph` package. Run `zig build test` and
`zig build test -Doptimize=ReleaseSafe` here. Import the `reactive_stores`
module and use the same target and optimize options for both dependencies.

## Editing a record

```zig
const Stop = struct {
    id: u32,
    place: u32,
    note: s.Vec(u8, 96) = .{},
    arrival: ?u32 = null,
};
const Trip = struct {
    stops: s.Vec(Stop, 32) = .{},
    preview: bool = false,
    pub const store_options = .{
        .stops = .{ .key = .id },
        .preview = .{ .skip = true },
    };
};

var initial: Trip = .{};
try initial.stops.append(.{ .id = 10, .place = 3 });
try initial.stops.append(.{ .id = 20, .place = 3 });
const trip = try s.Store(Trip).new(owner, initial);
const stops = trip.field(.stops);
const editor = try stops.atKey(20).attached();
const note = try editor.field(.note).erase(editor_owner);
var revised = initial;
const first = try revised.stops.orderedRemove(0);
try revised.stops.append(first);
try trip.patch(revised);
var text: s.Vec(u8, 96) = .{};
try text.append('A');
try note.set(text); // writes visit 20 at its new position
```

- Store handles and typed projections are copyable. The owning graph scope
  retires a Store. Calling deinit explicitly on a Store or a derived typed
  projection disposes the underlying handle. Stale copies return error.Disposed.
- An editor accepting `Field(V)` can use `try source.erase(editor_owner)`
  with a standalone Store(V) or a nested projection. An arena source and
  the editor owner must both remain live in the same Runtime. Erasing a
  shared source into an arena retains it until the editor is disposed.
- `ArcStore(T).new(&rt, initial)` and `try source.eraseArc()` return strong
  handles. Assignment and typed projection borrow. Call clone to retain,
  deinit once per owned handle, and release the Runtime last.
- Values are shallow copies. Use copyable data and keep any pointees
  alive externally. The store never takes ownership of strings, imported
  resources, or pointers. A Vec owns its fixed buffer inline. Use slice
  for the live prefix, items for mutable access, and try append, insert
  and orderedRemove to change length. Arrays use all their elements.
- `get` and `read` track. `getUntracked` and `readUntracked` sample.
  Absent projections report error.Absent. `tryGet` tracks even an absent
  key and returns null for absence. Use `.unwrap().tryGet()` to read an
  optional payload and `.is(.driving)` to track a union tag. A captured
  `.variantField(.driving, .avoid_tolls)` rechecks the tag on every use.
- A read or write guard pins the store. Keep it in one variable and defer
  deinit. Interior pointers expire at commit or deinit. A conflicting borrow
  returns error.Borrowed. A write guard publishes even on early return
  unless untrack was called. Explicitly `try guard.commit()` to report
  errors, or check `rt.checkImmediate()` after a deferred release.

## Collections and identity

Use immutable, unique integer or enum keys of up to 64 bits. Change
membership through the collection or its ancestors. Imported keyed diffs
reject duplicate IDs, including in nested lists copied wholesale during
patching. Raw writes and initial data must uphold uniqueness.
`atIndex(i)` follows a position. `atKey(id)` follows a key across moves,
absence and return. `try row.attached()` binds to a present incarnation and
expires at its first committed absence, including an untracked removal.
An attachment also checks the resolved path. If an indexed parent in a
keyed list moves to a different key, the editor reports error.Absent even
when both parents contain the same local row ID. Use atKey on each parent
to follow the original row through a reorder. Unkeyed collections have
only positional identity. Rebinding a widget or
switching a model still requires invalidating queued UI events from the
previous binding. Scope erased fields to the editor lifetime.

For a persistent inspector, call `try stops.trackMembership()` before
`try stops.atKey(id).tryGet()`. A structural patch wakes membership readers
but can leave a removed row's readers quiet. Removal and restoration can
also happen before the inspector runs again. Before reusing an editor with
the same ID, check `try editor.note.isPresentUntracked()` on its attached
field. Rebind if false. This check adds no subscription, copies no value,
and propagates borrow and disposal errors. An optional field holding null
is present, while its unwrapped payload is absent.

For ordered rendering, track membership and sample the collection with
`readUntracked`. Use separate field reads for each row. `try stops.len()`
tracks the whole collection.
Use patch to reconcile reorderings quietly. Direct set or write intentionally
wakes descendants, even on equal values.

## Patching and failure boundaries

The reference is [Leptos reactive_stores at 5385e26](https://github.com/leptos-rs/leptos/tree/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src).
The field schema in `schema.zig` supplies declaration ordinals for access
and patching. A skipped field has no accessor and retains its value during
recursive merge. A policy `.patch = normalize` accepts a pure function
`fn (*V, V) void`. Unequal input invokes it and publishes even when the
result normalizes to the old value. Compare text slices by content and
float scalars by bits. Use a single policy per field.

Known keys merge recursively in incoming order. A row without a reserved
segment takes its incoming value wholesale, including local fields, and
counts as a structure change even if equal. This follows the upstream cold
Vec branch. Warm slots persist for removed keys. Cached positions are
validated before access and repaired without discarding identity. Reads
outside an observer may allocate paths and key slots. Graph triggers are
created only when an observer subscribes. Paths, slots and their triggers
remain until the store dies, so memory grows with the distinct keys visited
over a session. Scope a store to the lifetime of its document. Merge a
revision into that same store to preserve open editors and local fields.

A patch stages a copy, the diff, and notifications before publishing. Errors
during staging leave the model unchanged. Once the borrow ends, collection
structure publishes first, then collection ancestors, then changed values
from root to leaf. Immediate observers may run repeatedly. A direct keyed
patch refreshes positions after publication. Direct keyed writes release,
publish the inner guard, refresh, then explicitly notify the collection.
A reentrant edit can supersede refresh. Future lookups still validate keys.
An observer or post-commit refresh can fail **after mutation**. Read back
the current value before deciding whether to retry.
