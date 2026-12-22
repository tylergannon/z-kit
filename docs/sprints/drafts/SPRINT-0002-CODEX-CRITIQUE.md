# Sprint 0002

## Claude

**Strengths.** The numbered API changes make ownership and dependencies unusually clear. The event-wide listener serial cutoff, attachment recheck and dispatch-local stop flag address the hardest mutation cases. Probing GTK key capture before integration is a useful feasibility check.

**Gaps and recommendations**

- **Architecture and scope.** B7 introduces a public `discard` operation without proving that reserved capacity covers every partial construction. Compare it with document teardown on fatal failure. Specify cleanup for unattached children and failures after `onMount` begins.
- **Sequencing.** Freeze key payload semantics before ABI implementation. Port the recording tests alongside module replacement so the portable gate stays runnable. Remove the unnecessary dependency on Sprint 0001 completion.
- **Risk.** The activation fallback cannot deliver general keydown events. Require a real key controller and explicit source. Correct the unchanged batch count assertion to require one additional batch for an accepted edit.
- **Evidence.** Direct cache inspection remains incomplete. Svelte `events.js:77–82` explicitly bypasses browser delegation for custom renderers. Distinguish that behavior from the native bubbling proposal. Add explicit nested-input, listener-addition and storage-reuse gates.

## Gemini

**Strengths.** The compiler and runtime responsibilities align closely with the saved specification. The plan preserves explicit writes, independent counters, shared generated output and separate desktop evidence. Its acceptance checklist is stronger than Claude’s.

**Gaps and recommendations**

- **Architecture.** Freeze one registration cutoff before dispatch. Otherwise a target callback can add an ancestor listener that receives the current event. Specify queued nested input, borrowed event lifetime and revalidation after commit.
- **Feasibility and risk.** `errdefer doc.destroyTree(root)` assumes infallible cleanup. `document.zig:431–440` reserves batch capacity and can fail. Define a reliable failure path and inject allocation failures during partial construction and teardown.
- **Sequencing and scope.** Resolve the ABI payload, key source and probe compatibility before parallel implementation. Preserve row accessors, marker semantics and edit counters. Require migration of portable tests alongside GTK probes.
- **Evidence.** Cite `SnippetBlock.js:94–100` for script visibility. Add explicit assertions for stale slot reuse, bounded listener capacity, non-Enter typing and diagnostic locations. Treat cross-section focus as an observation, as the specification already directs.
