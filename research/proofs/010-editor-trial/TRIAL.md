# Trial plan · recorded before the second author's view

We want to know whether [Q009](../009-authoring-limits/README.md) requires a
language extension. A working screen alone cannot answer that question.

1. Freeze an independently authored plain Zig editor and its ordinary writers.
   Retain its allocations, variable length title, nested flags, optional
   owner, tagged save result, command routing, deletion and undo.
2. Use a convention shared by every strategy. Each public top-level function
   in the view takes a read-only issue and context and yields optional text.
   Null unmounts that child. Existing domain visibility determines the rows.
   The domain owns logical IDs and save tickets. The host owns node lifetimes.
3. Ask another author for a conditional view. Permit one component source
   edit, zero manual subscriptions, zero changes to the store, compiler,
   renderer or domain. Keep the first attempt and disclose any failure.
4. Compare ordinary Zig calls with optional source rewriting on the same
   bodies. Run both with the same retained copying host. Count view calls
   separately from updates to that host. Compare with a separate expectation
   for behavior, including node identity and disposal. Replay identical
   scripts, random edits and allocation failures. Deliberately break a
   plausible optimization to see whether the oracle notices.
5. Challenge even a passing result with an unrelated schema, moving storage,
   hidden inputs, an opaque helper, and increasing workloads. Record what is
   still scanned, copied, manually specified or trusted. Check whether an
   alternative can achieve the same result with less machinery.

A stale label, bad lifetime, silent wrong compilation or manual wiring
disqualifies that strategy for the tested case. Correct display with excess
work is a separate performance result. Selective reevaluation requires
evidence of actual skipped calls and correct rewiring when outputs compare
equal. A view that requires a new kind of state or an unstated author rule
counts against generality. A passing trial says nothing by itself about
arbitrary mutable aliases, multi-hop graphs, effects or a template grammar.
