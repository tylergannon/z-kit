# Q027 review

**Verdict: accept as a proof of the keyed-list slice, but do not treat it as a proof of Svelte's reactivity architecture.** I ran nothing; the code findings below come from reading.

**Strongest defensible claim:** Svelte's keyed `each` reconciliation and compiled-component shape port to Zig over an ID-based retained renderer. With them, an editor keeps its identity through moves and same-key replacement, with no imperative refresh in the component. Only `runtime.zig` is a port, though. `signals.zig` is a bespoke store shaped to this one component.

## Evidence

- **Read:** all supplied source, tests, fixture and upstream excerpts. I hand-traced fixture lines 2, 7, 55 and 127 through both `each.js:627-744` and `runtime.zig:139-223`, and they agree.
- **Author-reported:** every pass (debug and fast, GTK, keyboard, allocation-failure sweep), the `check.mjs` result and that `moves.txt` came from Svelte.
- **Unchecked:** Zig 0.17.1 API usage (for example `std.mem.print`, `editor.zig:70`), GTK internals and focus behaviour.

## Successes

1. **`reconcile` is a faithful port** (`runtime.zig:139-223`, `link` at 98, `move` at 128). The run-length and `seen`-flag substitution is sound here: the forward-move branch only runs while the stashed run is still contiguous. That holds only without outros, inert effects or non-branch siblings.
2. **The edit path is purely reactive.** `Row.edit` (`editor.zig:116`) only writes the model, and `Row.effect` (109) is the sole renderer writer. `setItem` runs before reconciliation (`runtime.zig:237`), mirroring `each.js:436`, which is what redirects the retained editor to the new record.
3. **Stale handles fail closed.** Signal ids carry generations (`signals.zig:67-94`), a retired node rejects events (`renderer.zig:351`), and `destroyTree`/`freeBranch` release listeners and sources.

## What the tests establish

- **Established (if the runs are as reported):** row-operation parity with Svelte for 131 updates of at most five keys; order and editor identity over 2,000 random updates; one edited key (20) through adjacent swaps and one replacement.
- **Row lookup is circular:** `expectRow` and `verify` find the row through the runtime's own `items` map.
- **Edits are narrow:** handlers for keys 10 and 30 are never invoked, and the random test never edits or checks values.
- **No widget state in the reference tests:** the in-memory renderer cannot see echo or caret errors. Only the single keyboard scenario covers those.
- **Never tested:** an edit and a structural write in the same flush, in either order.

## Shortcomings

I found no defect on the tested path; the first two below are declared limits with consequences, and the third is a declared Q020 debt.

1. **Single-reader signal store** (`signals.zig:29`, `:36`, assert at `:105`).
   - **Consequence:** a second consumer of a title (a summary label, a second view) panics in debug. In fast mode the assert is undefined behaviour, and the likely result is a view that silently stops updating.
   - **Test:** mount two lists on one `State`, edit through list A, flush both, and expect both labels to show the edit.
   - **Fails today:** yes.
   - **Repair:** port `sources.js` reaction lists and dependency tracking, plus an effect tree and dirty queue in place of the O(rows) scan (`runtime.zig:242`).

2. **Record lifetime lives in application code** (`editor.zig:49`, `:59-63`, `:74-76`). Titles are released at write time, before the flush updates item sources.
   - **Consequence:** an event arriving between `replace` or `select` and the flush returns `error.StaleTask` (`signals.zig:120`), which the GTK host treats as terminal (`gtk.zig:84-87`, `:127`). Svelte would write harmlessly to the orphaned object. The hand-written survivor loops are also manual reconciliation of lifetimes that a compiler would have to derive.
   - **Test:** `replace`, then `send(field, "late")`, then flush. Expect no error, and model and row both showing `New apples`.
   - **Fails today:** yes.
   - **Repair:** move ownership into the store and defer release until after the block effect runs (a retire queue or reference counts).

3. **Node IDs are never reused** (`renderer.zig:8`, `:323`; `gtk.c:96`, `:163`).
   - **Consequence:** memory grows with every row ever created, so a long session with churn grows without bound.
   - **Test:** 10,000 remove/restore cycles of key 20. Expect `r.nodes.items.len` to stay bounded and the old field to still return `UnknownTarget`.
   - **Fails today:** yes.
   - **Repair:** generational node ids, as `signals.zig` already uses, carried through `ZvOp`.

## Departures

- **Justified:**
  - Fresh nodes per instance are not a departure; Svelte does the same for custom renderers (`template.js:255-261`).
  - Explicit contexts and listener removal are needed because Zig has no closures or GC, and `events.js:134-148` registers no teardown for renderer elements.
  - The comment anchor avoids a stray native label.
  - The duplicate-key check before any mutation is sound.
  - `setValue` compares against the cached attribute, which matches `attributes.js:105`.
- **Deserve scrutiny:**
  - The single-reader store, the fixed two dependencies and the component-typed `Value` union are shortcuts, not Zig constraints.
  - The host-driven flush replaces Svelte's batch and effect ownership.
  - Effects are marked clean before fallible work (`runtime.zig:47`, `:228`).
  - Any error, including one allocation failure during a keystroke, ends the session.

## Next experiment

Hand-translate a second compiled component that breaks the specialisations: add a `$derived` summary reading every title and an `{#if}` inside the row. Port `sources.js` and `effects.js` for it, then rerun this suite with Svelte-recorded effect run counts as the reference. If that port stays close to upstream, the inheritance claim extends to reactivity. If it forces a redesign, only `each` has been inherited.
