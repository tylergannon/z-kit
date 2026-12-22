# Sprint 0002 critique (Claude): Codex and Gemini drafts

## Codex draft

**Strengths**

- It has the most precise delivery contract of the two. Each rule says where it departs from Lightpanda, such as the single listener cutoff and ending delivery after immediate Undo.
- Duplicate preflight excludes the moving subtree and covers attached edits. Gemini's draft misses both.
- Undo has a concrete fallback: save the successor, then fall back to the section marker.

**Gaps**

- **Risk.** The Risks section is a task list with no named risk. Nothing checks that a key controller on `GtkEntry` sees Enter before the entry handles it, and there is no fallback. Add a probe before ABI v2 freezes.
- **Architecture.** "Disconnect listeners on failed mount" has no mechanism. `destroyTree` returns an error (`document.zig:431`), so it cannot serve as cleanup on a failure path. Request an infallible teardown in the native API.
- **Feasibility.** "Flush once, including empty writes" makes the Add field's key listener send an empty batch per keystroke. Check this against the batch counts in the existing fixtures.
- **Sequencing.** Steps carry no owners or dependencies. Steps 3 to 5 are one lane, and the key "source" field is never defined.
- **Scope.** `Counter.zui` appears in the tests but not in the Files Summary.

## Gemini draft

**Strengths**

- It has the clearest structure: two named lanes, a contract table and a specific key tag set.
- Its open questions are the real ones: the `detail` field, the end anchors and where the edit counters live.
- The stack-local stop flag is stated plainly and matches Codex and my draft.

**Gaps**

- **Feasibility.** `errdefer doc.destroyTree(root)` will not compile as written, because the call can fail. This is the same hole as Codex's, but written into generated code.
- **Sequencing.** Step 1 freezes golden output for `Todo.zui` before step 4 authors it. Freeze `Counter.zui` only.
- **Architecture.** Duplicate rejection omits `setAttribute` on an attached node and moves within the tree. A listener added mid-event has no rule, though the spec requires it to wait.
- **Scope.** The "Lifetime and focus" row restates existing native behavior. Remove it or mark it "no change".
- **Evidence.** "Keeps storage bounded" is asserted, not measured. I could not confirm the Svelte version label from the cache excerpts I was given.
- **Risk.** Lane A bundles the GTK key work with the document work, with no key probe first.

## Both

Neither draft says consistently which rules are adopted and which are invented. Mark duplicate rejection, the ABI key field and failure teardown as invented, and give each a proving test.
