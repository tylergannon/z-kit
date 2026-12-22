# Sprint 0001 — Peer Draft Critique

## Claude draft

### Strongest reusable ideas

Claude provides the strongest insertion contract. Validating the destination and reserving capacity for every fragment child before modifying links makes allocation failure testable. Adopt the five-child failure sweep and extend its assertions to compare pending operation contents as well as length.

The generation-exhaustion test, golden operation traces, native batch counter and requirement-to-test traceability table are particularly useful. The explicit distinction between earlier observations and planned results should survive synthesis.

### Architecture, ordering and feasibility

The first phase prioritizes cross-section focus above the two required same-section focus cases. Cross-section focus is worth investigating, but its outcome should not determine the application architecture before the required behavior works.

Move the minimal document and ABI contract into Phase 1 alongside the visible window. Replace hardcoded rows with an input, working Add button and editable row driven through document calls. This exercises both directions of the boundary immediately and avoids maintaining a disposable host implementation.

The proposed single-box fallback is feasible but complicates section traversal. Retain separate section containers unless measured behavior justifies changing them.

### Risks and acceptance gaps

- **Delayed input after Undo.** Generation validation alone accepts an old event once the same detached field returns. Add an attachment generation captured when input originates. Test rejection after Undo alongside successful fresh input.
- **Listener lifetime.** Slot-owned listeners need explicit rules when a handler destroys its target or removes another listener during dispatch. Adopt Gemini’s deferred reclamation policy.
- **Batch ownership.** Specify a per-commit arena containing operation records and copied payloads. Whole-batch host validation requires accounting for earlier operations in that same batch. Prefer fatal shutdown on rejection, with an injected mid-batch failure test.
- **Desktop acceptance.** Keep the separate walkthrough, but require implementers to demonstrate and record it before handoff. Tyler’s availability should not be the sole means of establishing completion.

## Gemini draft

### Strongest reusable ideas

Gemini supplies the clearest listener mutation semantics. Capturing the original tail, marking removed registrations and reclaiming them after the outermost dispatch gives a concrete behavioral contract. Keep the nested-dispatch fixture and the explicit separation between document storage, batch encoding and GTK integration.

The public API proposal, compile-time attribute typing, per-commit arena and Linux-specific host organization fit the milestone well.

### Architecture, ordering and feasibility

The intricate listener implementation could dominate Phase 2 before the application accepts meaningful input. Bring basic editing and Add into Phase 1. Lock observable dispatch behavior first, then choose the simplest representation that passes the fixtures.

Synchronous nested dispatch requires stable listener storage across slot-array growth and target destruction. Keep active records alive independently of reusable slots, revalidate the target after each callback and prohibit recursive commits. Queue genuine native input arriving during host application with owned payloads.

### Risks and acceptance gaps

- **Fragment failure.** Adopt Claude’s reservation strategy and test invalid anchors, cycles and incompatible destinations without partial mutation.
- **Storage reuse.** Measure logical and GTK table capacity throughout 10,000 destruction and recreation cycles. Force actual slot reuse and repeatedly deliver an edit captured from the first retired field. Include the separate detach-and-Undo case identified by the existing reader research.
- **Keyboard evidence.** Specify a real key injector, readiness handshake and timeout. Verify native widget identity, focus and selection before typing, then both resulting values, caret position and application edit count. Synthetic GTK signals alone cannot establish this.
- **Desktop experience.** Document a normal-session walkthrough covering renamed tasks, movement boundaries, reopening, replacement of the undo entry, clearing and continued editing. Require observed results and clean window closure.
- **Build integration.** Include negative compilation checks in `zig build test` and update packaged paths in `build.zig.zon`.

The combined plan should preserve Claude’s failure guarantees and Gemini’s dispatch guarantees while making a working, editable desktop window the first integration checkpoint.
