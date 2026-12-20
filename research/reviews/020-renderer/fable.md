# Peer review: *Preserving keyboard focus across native row moves*

This review is based on the manuscript text alone; I did not inspect the cited source files or run any tests.

**Research question as stated:** can a Zig application rely on Svelte's "inserting an existing node moves it" semantics, leaving editing behaviour to the host? The design fails if application code needs a GTK branch, a dedicated move command or a cursor adjustment.

## Top three successes

1. **A discriminating contrast.** "Only the in-place move retained keyboard focus", while the detach-and-reinsert run "still reported the expected selection bounds" and the same first item. This shows that order and selection checks cannot detect the failure, and one counterexample is enough to support "one batch cannot by itself preserve editing behaviour".

2. **Native state was observed independently of the application's bookkeeping.** The GTK adapter "read text, widget addresses, child order, visibility and control sensitivity directly from GTK after drawing". The move was triggered "by emitting its signal, avoiding a pointer click that might itself transfer focus". Together these remove two obvious artefacts: a self-confirming logical tree and focus theft by the trigger.

3. **A falsifiable criterion and scoped claims.** The insufficiency conditions are fixed before the results, and the claims are hedged ("for these examples", "feasibility for a small vocabulary of controls"). The limits section volunteers the shared-error risk, recycled rows and input method composition.

## Top three shortcomings

1. **Svelte itself was never in the loop (scope limit; overreach in the title and conclusion).**
   - **Evidence:** the application is "handwritten", with "automatic dependency tracking and template compilation outside the scope".
   - **Why it matters:** the authors chose to emit an insert of an existing node. The study's own contrast shows a remove-and-insert sequence loses focus, so the result depends on which sequence Svelte's compiled keyed-list code actually emits, which is unmeasured. "An experimental evaluation of Svelte's renderer interface" is really an evaluation of a Zig re-implementation of its contract.
   - **Resolution:** drive the same host from compiled Svelte keyed-list output, or a recorded trace of its renderer calls. Log the operation sequence for each reorder, including cases where the reconciler moves siblings rather than the focused row.

2. **The cursor result passes the criterion only by moving the adjustment into the host (demonstrated gap between criterion and motivation).**
   - **Evidence:** "In the initial implementation, GTK moved the cursor to zero", fixed by restoring offsets "for replacements of equal character count". The host also skips redundant writes and suppresses two change notifications.
   - **Why it matters:** the stated concern is "obligations on future platform implementations", yet the criterion counts only application code. The heuristic is admitted not to generalise, and both replacement tests have equal character counts ("cafe" to "café" tests only byte versus character offsets).
   - **Resolution:** list every host-side obligation as a result. Test unequal-length replacements (insert or delete before, at and after the cursor) and state the expected cursor rule. Implement a second host to see whether the obligations transfer.

3. **The focus comparison is thinly controlled and measures a proxy (potential confounds).**
   - **Evidence:** "separate runs with different preceding interactions", with no repetition count reported. The framing is the "next keystroke", but the move test checks the focus property; the keystroke experiment involved no move.
   - **Attribution:** the two runs differ in the operations issued at the renderer boundary, not in the host's translation of one operation. "The host's translation matters" is therefore inferred, not isolated.
   - **Reporting:** the manuscript does not map "seven reference tests" and "five native tests" to the five examples. The reference tree apparently has no way to check focus at all.
   - **Resolution:** run both conditions from identical prepared state, repeated and in randomised order. Type a character after each move and record which record receives it and where focus went. Hold the renderer operation fixed and vary only the host's implementation (reorder in place versus remove and add).

## Verdict

The strongest supported conclusion is narrow. In one GTK 4 configuration with three persistent rows, a host that maps insertion of an existing node to an in-place reorder kept focus, where remove-and-reinsert did not. Focus must therefore be tested separately from order and selection. The manuscript does not show that Svelte-generated code takes the focus-preserving path, or that the renderer boundary needs no cursor information.
