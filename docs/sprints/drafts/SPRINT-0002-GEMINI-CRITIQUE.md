# Sprint 0002 Peer Plan Critique

## Codex Draft

**Strengths**
Codex delivers a tight delivery contract grounded in exact file lines and Lightpanda/Svelte comparisons. It nails bubbling edge cases (path snapshot, single listener cutoff, per-callback `liveInput` and stamp rechecks, deferred cleanup, queued nested input), duplicate-ID preflight excluding moving subtrees, Undo successor fallback, and a thorough Definition of Done mirroring `docs/ZUI.md`.

**Actionable Gaps**
- **Architecture:** Omits infallible teardown (`discard`) in the native requirements for partially built detached snippets or failed mounts, risking leaks under `std.testing.allocator`. Leaves ABI v2 key/source layout unspecified and contradicts itself on empty batches (flushing empty writes means Add-field `onkeydown` inflates batch counts during normal typing).
- **Scope:** Retains section end markers without evaluating `null`-anchor insertion, and adds compile-time snippet ID rejection without reconciling it with dynamic duplicate checks.
- **Sequencing:** Lacks a Frontier-versus-Worker dependency graph, testable handoff gates, and an early GTK key-capture spike before freezing ABI v2.
- **Risk & Feasibility:** Provides no fallback if `GtkEntry` swallows keys before the controller and misses cache-path relative `@import` failures in generated Zig.
- **Evidence:** Blends Lightpanda precedents with inventions without marking departures or flagging unverified GTK key behavior.

## Claude Draft

**Strengths**
Claude’s B1–B7 table cleanly separates adopted rules from inventions and catches three crucial hazards Codex misses: infallible `discard` teardown (B7), empty-batch inflation from Add-field keystrokes, and cache-path relative `@import` errors. Its Frontier/Worker task DAG, early `GtkEntry` Sway probe with fallback, and candid evidence disclosure make execution well-sequenced.

**Actionable Gaps**
- **Architecture:** Packing key codes into renamed `checked`/`detail` omits an explicit key-source field (`docs/ZUI.md` requires both key and source, and Claude’s own fallback needs it). Bubbling skips deferred listener removal, connected-move route isolation, and excluding moving subtrees during duplicate-ID preflight. Compiler output omits `onMount` wiring.
- **Scope:** Delegates spec gates by reference rather than binding 10,000-cycle bounds, caption-edit rebuild, and latest-only Undo into concrete tasks. Allows any element to self-close instead of controls only.
- **Sequencing:** Bundles `Todo.zui`, `build.zig`, and `main.zig` in Task 7 without an earlier `Counter.zui` runtime check against the document or an explicit macOS test step.
- **Risk & Feasibility:** Replacing `active_end` markers with `null` anchors needs proof against Undo placement and existing probes, and aliasing `checked` as `detail` invites ABI confusion.
- **Evidence:** Relies on five Svelte excerpts and omits line-level grounding in `tests/native/` and `tests/gtk/`.
