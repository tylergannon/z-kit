# How keyed each blocks choose which sibling moves when a row changes position

Trace `{#each items as item (item.id)}` from compiler flags through the key map to a sequence of renderer insertions.

1. **Lower the block.** The compiler decides whether item and index need reactive sources. It calls `$.each` with a node, flags, collection thunk, key function, row renderer and optional fallback. Unkeyed blocks default to `$.index`. `packages/svelte/src/compiler/phases/3-transform/client/visitors/EachBlock.js:L42-L85` `packages/svelte/src/compiler/phases/3-transform/client/visitors/EachBlock.js:L294-L342`
2. **Retain branches by key.** Existing items receive value and index updates before reconciliation. New items after first render start offscreen. Each item owns a branch effect whose cleanup deletes the key. `packages/svelte/src/internal/client/dom/blocks/each.js:L421-L463` `packages/svelte/src/internal/client/dom/blocks/each.js:L823-L853`
3. **Reconcile at commit.** Restore the captured renderer and read the committing batch's collection. Scan the linked branches, remembering skipped effects in `seen` and tracking runs in `stashed` and `matched`. When revisiting a skipped effect, move the matched run forward if shorter. Otherwise move that skipped effect back. Repair effect links too. `packages/svelte/src/internal/client/dom/blocks/each.js:L296-L315` `packages/svelte/src/internal/client/dom/blocks/each.js:L679-L744`
4. **Move the inclusive range.** Save each next sibling before calling `insert_before` on the current node. The destination is the next visible branch's start or the block anchor. `packages/svelte/src/internal/client/dom/blocks/each.js:L860-L881`

## Port check

For `[10,20,30] → [20,10,30]`, equal run lengths predict moving 10 before 30. Reverse it to exercise moving 20. Record identities and the next keystroke in a native editor. A separate lifetime case arises when another pending batch still needs a removed branch. Svelte parks it in a fragment. `packages/svelte/src/internal/client/dom/blocks/each.js:L166-L189`
