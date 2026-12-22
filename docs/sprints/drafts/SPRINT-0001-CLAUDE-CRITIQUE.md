# Critique of the Codex and Gemini drafts — Sprint 0001

**Biggest shared gap:** neither draft schedules an early check of whether keyboard focus survives a move between Active and Completed. Q020 only showed it for a reorder inside one GtkBox. Codex leaves it as an open question; Gemini does not mention it. The merged plan should probe it in the first window and name a fallback (one box holding both sections, so every move is a reorder).

## Codex draft

**Architecture.** Sound and closest to the intent. Document identity, slot and generation are checked on every access. Same-parent moves use an in-place reorder. Insertion prevalidates and reserves storage before changing links, which matches my reader's finding.

One piece is an invention and should be labelled as one: the extra "attachment generation" that drops input queued before a delete once the row is restored. NATIVE_DOM.md only requires rejecting input to *destroyed* fields. The Q027 review recorded Svelte keeping such an edit. Decide this deliberately rather than inherit it.

**Ordering.** Its first checkpoint is the best of the three plans: type a title, click Add, rename the row, close. However, Phase 1 both locks the interfaces and implements against them, which blurs the contract-first gate in AGENTS.md. Split it into a lock task and an implementation task.

**Completeness and acceptance.** This is the strongest Definition of Done.
- It tests a host rejection midway through a batch.
- It measures host table capacity as well as logical capacity.
- Its reuse test destroys and recreates, which actually exercises slot reuse.
- It records a human walkthrough separately from automation.
- It uses a private Sway session with real keystrokes.

Missing: a requirement-to-check traceability table, a no-op rule for inserting a node before itself, and a fragment-specific allocation failure test.

**Feasibility.** Realistic. `hosts/` and `examples/` at the top level need matching entries in `build.zig.zon` paths.

## Gemini draft

**Architecture.** The listener design is the best reusable idea here: tail-sentinel iteration, a depth counter and deferred tombstones, so dispatch never allocates. It is also the riskiest piece for a todo list, so lock it with tests before anyone implements it.

Three concerns:
- "Nested dispatches run synchronously on the call stack" conflicts with GTK calling back during `apply_ops`. Host-originated input must queue until the batch returns; only document-internal dispatch may nest.
- An "insert-after-visible-sibling" op makes the pure document know what the host displays. Keep anchors logical and translate in the host.
- GTK C files under `src/host/` sit inside the root package path. That makes it easier to break the display-free root test by accident. Move the host outside `src`.

**Ordering and visible experience.** This is the weakest draft on Tyler's priority. Phase 1 shows a window with a title and a button, and nothing is editable until Phase 3. Adopt Codex's first checkpoint instead.

**Completeness and acceptance.**
- The bounded-storage test says "remove/restore cycles". Detaching and reinserting retires nothing, so the test could pass without any reuse. It must destroy and recreate, and check that the first retired field's input never reaches its replacement.
- There is no real keyboard injection, only `zig build test-gtk`. The intent asks for independent keyboard tests with actual native input.
- The manual walkthrough is "documented", not performed and recorded.
- Insertion atomicity is one vague sentence, with no failure test.
- Generation wrap is not addressed.
- Earlier observations and planned results are not separated.
- Phase 4 proposes run notes in `docs/NATIVE_DOM.md`. That is the requirements document; put results in a sprint document.

**Feasibility.** Achievable, but Phase 2 packs every hard problem into one phase with no intermediate gate.

## Strongest ideas to carry into the merge

| Idea | Source |
| --- | --- |
| First checkpoint is an editable, usable window | Codex |
| Mid-batch host rejection test; host table capacity measured | Codex |
| Undo remembers section and successor, falling back to the section end | Codex |
| Allocation-free listener dispatch with deferred reclamation | Gemini |
| Explicit open question on the negative-compilation harness | Gemini |
| Validate, reserve, then link; failure sweep on fragment insertion | Mine, from the reader |

## Resolutions

1. Phase 1 becomes Codex's editable window plus the cross-section focus probe.
2. Add a separate contract-lock phase before the full document work.
3. Queue host input during apply; allow nesting only inside the document.
4. Define the reuse test as destroy and recreate at a fixed population.
5. Require a real-keystroke run, and a walkthrough that Tyler performs.
6. Ask Tyler whether an edit queued before a delete should apply after Undo.
