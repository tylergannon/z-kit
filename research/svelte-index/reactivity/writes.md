# What observes a state write inside a helper?

Start with two operations. Reassigning a variable can call a setter directly. Changing a field through an alias relies on the object passed to the helper.

- A source stores its value, consumers, equality function and read/write versions. `state` also registers the new source with the current reaction. Mutable sources can select a different comparator that treats repeated object references as changes. See `packages/svelte/src/internal/client/reactivity/sources.js:L76-L130` and `packages/svelte/src/internal/client/reactivity/equality.js:L4-L22`.
- `set` checks mutation legality, then `unchecked_set` optionally wraps the new value. `internal_set` compares against both global state and any active batch override before capture. Equality against global state alone can miss a write. See `packages/svelte/src/internal/client/reactivity/sources.js:L153-L200` and `packages/svelte/src/internal/client/reactivity/sources.js:L225-L240`.
- `proxy` accepts ordinary objects and arrays. Array length gets a source immediately. A read can lazily create a source for a missing or writable property, recursively proxy its value and register the read through `get`. See `packages/svelte/src/internal/client/proxy.js:L69-L125` and `packages/svelte/src/internal/client/proxy.js:L223-L256`.
- Writing before the first read still creates a source. Truncation clears indexed sources, insertion can update length, and key enumeration subscribes to a separate structural version. Deletion uses an absence sentinel. See `packages/svelte/src/internal/client/proxy.js:L322-L403` and `packages/svelte/src/internal/client/proxy.js:L205-L220`.

**Zig comparison.** Pass the same collection through a helper and track membership before insertion, after insertion and after deletion or truncation. The expected false → true → false sequence in `packages/svelte/tests/signals/test.ts:L515-L553` catches implementations that subscribe only to fields already present.
