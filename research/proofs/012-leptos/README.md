# Q012 · Can ordinary helper syntax hide tracked reads and writes?

**Demonstrated for two private helper signatures.** [The component](inspect.ui.zig#L32)
also compiles directly as Zig. The same source in the component build produces
a different function and call site. No author-written field wrapper or
subscription list is needed. This is isolated research.

| Author writes | Component build emits |
| --- | --- |
| `reopen(&model.tasks[i])` | `reopen(model.row(i))` |
| `fn reopen(item: *domain.Task) void` | `fn reopen(item: Store.TaskProxy) void` |
| `item.present = true` | `item.child("present").set(true)` |
| `titleOf(model.tasks[i])` | `titleOf(model.row(i))` |
| `fn titleOf(task: domain.Task) u16` | `fn titleOf(task: Store.TaskProxy) u16` |
| `return task.title` | `return task.child("title").get()` |

The [compiler](../011-observed-writes/lower.zig#L98) collects definitions
before rewriting calls. It recognizes private helpers in the same input
module. The proxy is a typed reference into the existing store. The
ordinary renderer sees only values. The grammar prevents the read helper
from writing. Both helpers receive the same proxy type. The host and
generated code are trusted.

## The difference between a value and a reference

An immediate row passed to a read-only helper can be read through a proxy
here because its execution cannot mutate the row or observe identity.
A [saved value](inspect.ui.zig#L49) must still have the original title
after another call edits the live task. Scoring the saved value gives 3.
Reading through a live alias would give 4. Passing that saved value to an
ordinary external value helper works. The compiler currently rejects a
saved value passed to the specialized reader. It could emit a second,
ordinary variant in a future experiment.

[The tests](tests.zig#L120) also capture a target, change selection, then
mutate through the captured target. We compared the generated and plain
model, selection and inspector after 4,096 seeded batches. Reading the
title through a helper skipped changes to membership. [Negative cases](../011-observed-writes/lower.zig#L257)
reject leaking references, returning a pointer, writing in a reader and
silently treating a saved value as a live reference. They cover specific
syntax. Unknown mutators, arbitrary signatures, recursive object graphs,
foreign calls and generic type inference are outside this result.

## What Leptos contributed

I ran [a Rust program](trace.rs) against the local Leptos checkout with
`reactive_stores` 0.5.0-rc2 and `reactive_graph` 0.3.0-rc2. These results
apply to that pin. No browser or renderer was involved.

- [Syntax](trace.rs#L51). Deriving Store generates field accessors. I tried
  `.set(true)`, `.update(toggle)` and `*done.write() = true`. The helper
  itself takes an ordinary mutable reference. The [negative Rust control](retain.rs)
  failed with E0505 when a borrow was used after the guard was dropped.
  Zig's deferred cleanup alone cannot enforce this lifetime.
- [Precision](trace.rs#L63). Editing one flag via a guard reran only its
  memo. Dropping a guard without editing also reran that memo. Passing
  the whole task to a helper that changed one flag reran both flag memos.
  The downstream text memo skipped both redundant calculations. These are
  counts after polling the lazy memos. The size of the borrowed region
  determines how much work the runtime can rule out.
- [Identity](trace.rs#L108). On 10,000 tasks, a warm keyed read and a
  nested write each invoked the key function once. Moving the row via a
  parent write cost 10,001 key calls on the next read. After deletion,
  each missing lookup called it 9,999 times. This measures key extraction
  on a vector, excluding other work. A previously captured optional field
  refused to read and write during absence, then resolved to the new value
  when restored.
- [Counterexample](trace.rs#L155). Removing a row via parent `.patch()`
  updated list membership. A retained memo reading only the row kept the
  old flag while a direct lookup returned None. Removal through the list's
  write guard updated both. The pinned upstream tests explicitly expect a
  removed row's reader to stay quiet on a structural patch. That behavior
  is consequential for an inspector which outlives its row. Subscribing to
  the collection as well fixed the Rust case at the cost of collecting IDs.

In [Zig](inspect.ui.zig#L7), tracking the selected ID's presence separately
from its payload handled removal, restoration and edits while absent.
Inserting 9,999 other IDs traversed zero inspector subscriptions. This
used preallocated positions as IDs and retained removed data. It leaves
compact storage, reclamation, and stale callback rejection open. The
[two-history test](tests.zig#L60) shows a selection round trip and a
remove/restore can yield identical model values and view counters. If a
deletion must retire a callback, record it during the edit.

## Reproduce

Verified by Codex on Linux x86_64 with Zig 0.17.1 and rustc 1.99.0-nightly.
Keep sibling proof 011. Rust is optional for the Zig tests. The Python
runner copies the upstream lockfile into a temporary Cargo package, uses
local path dependencies and fetches missing registry dependencies unless
`--offline` is set. Supply the project cache root or its pointer file.

```sh
zig build test --summary all
zig build
cat zig-out/inspect.zig
python3 reference.py /path/to/z-kit/.agents/token-cache.local.json
```

## Primary sources

The project cache prefix is
`repos/a71be8edcfd66b91eb9624f4/5385e265e6affb527d3bffe77d8fe6f24803195d/`.
Paths below are relative to that exact snapshot.

- `reactive_graph/src/signal/guards.rs:L355-L368` releases the write guard before notification.
- `reactive_stores/src/store_field.rs:L48-L66` and `reactive_stores/src/subfield.rs:L134-L151` explain ancestor and sibling notifications.
- `reactive_stores/src/keyed.rs:L583-L636` validates cached indices and negative lookups. `reactive_stores/src/lib.rs:L398-L435` preserves removed key slots.
- `reactive_stores/tests/parent_patch_removal.rs:L84-L115` separates list notifications from removed row readers.
- `reactive_stores/src/option.rs:L98-L126` and `reactive_stores/src/option.rs:L578-L609` reject an absent payload on access.
- `reactive_graph/src/owner.rs:L710-L745` cleans up descendants before callbacks and arena entries. The Zig trials have no equivalent owner tree.

Further context in the [store documentation](https://docs.rs/reactive_stores/latest/reactive_stores/),
[reactive graph chapter](https://book.leptos.dev/appendix_reactive_graph.html),
[ownership chapter](https://book.leptos.dev/appendix_life_cycle.html) and
[optional field report](https://github.com/leptos-rs/leptos/issues/3704).
