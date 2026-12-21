# How Svelte gets an edit onto the screen

A reading guide to [Svelte at 5ae4b59](svelte-index/README.md). The links lead to the source and test ranges behind each claim. The final section proposes comparisons for Z-Kit Native. It leaves [Z-Kit's architecture](../docs/ARCHITECTURE.md) unchanged.

Consider a task editor with a filtered list, one field per task and a count of unfinished tasks. A user edits the second task while an update moves it to the top. What keeps the field attached to the right task?

## Before the first edit

The [compiler](svelte-index/compiler/pipeline.md) parses the component and [resolves names](svelte-index/compiler/analysis.md) across module, instance and template scopes. It can distinguish a reassigned variable from one whose fields change. When it [generates code](svelte-index/compiler/lowering.md), it decides separately whether the variable needs a signal and whether the value needs a JavaScript proxy. That distinction matters when a helper receives a task and edits its title.

For a custom renderer the compiler can hoist a [description of the fixed tree](svelte-index/compiler/templates.md). On [mount](svelte-index/components/mount.md), a component creates nodes and registers work for the parts that can change. The generated code calls [runtime helpers](svelte-index/interfaces/exports.md). Those helpers select the active renderer. The application author supplies a key and a description of a row. The author never chooses which sibling to move.

## One edit passes through three structures

1. **The dependency graph answers what needs updating.** A [write](svelte-index/reactivity/writes.md) can enter through a generated setter or a proxy trap. A derived count may need checking even when its value ultimately stays equal. [Ordered reads and versions](svelte-index/reactivity/graph.md) let the runtime change its dependencies while keeping an equal result's version.
2. **The effect tree answers what owns the work.** A row has a [branch effect](svelte-index/reactivity/effects.md) with a lifetime, children and a range of nodes. A [batch](svelte-index/reactivity/batches.md) coordinates which values are visible and when work runs. During overlapping updates, a [hidden branch](svelte-index/components/branches.md) may still be needed. Svelte records [cases where this goes wrong](svelte-index/reactivity/decisions.md).
3. **The renderer tree answers where the nodes go.** The [keyed reconciler](svelte-index/renderer/keyed.md) matches keys to branches and orders them. For `[10,20,30] → [20,10,30]`, its tie rule predicts moving 10 before 30. The renderer sees [insertion of an existing node](svelte-index/renderer/contract.md). A row can span several nodes. The runtime saves the next sibling before moving each one.

The key identifies a task's branch. A node identifies part of that branch. A native editor may hold a selection and keyboard focus that neither identifier encodes. [Q020](proofs/020-renderer/README.md) found that GTK could show the right order and selection while losing focus. [Q023](proofs/023-owned-text/README.md) found a delayed edit could reach a different task at the same address. Together they suggest a stronger test. Type after the reorder and inspect the record that actually changed.

## Where to start in Zig

| Start with Svelte's design | Constraint or open question | Comparison to run |
| --- | --- | --- |
| Compiler phases and generated helpers | Ordinary Zig pointer writes have no JavaScript proxy trap. | Compare Svelte's two write paths with the [helper experiments](proofs/021-reactive-helpers/README.md). Mutate through an alias and count downstream updates. |
| Versioned reads and owned effects | Zig needs explicit retirement of subscriptions, listeners and storage. | Switch between equal titles, remove the row, then deliver an old event. Inspect both dependencies and live resources. |
| Keyed algorithm and synchronous tree operations | Z-Kit batches native delivery. [Tree queries](svelte-index/renderer/dispatch.md) still need to see earlier edits during reconciliation. | Record both directions of a swap using the [upstream harness](svelte-index/renderer/conformance.md). Compare the Zig trace, then test the next key in GTK. |
| Component bindings and host events | [Browser input handling](svelte-index/platform/input.md) includes selection policy. The generic renderer has no cursor operation. | Compare an unchanged value, a length-changing edit and composition. Track callbacks, selection and the final model value. |
| [HMR wrapper](svelte-index/components/hmr.md) and stable exports | Svelte recreates the inner effect. [Restoring a draft](proofs/024-save-state/README.md) also requires deciding whether the new screen represents the same task. | Change a label, then switch projects while reusing the task ID. Record what survives each change. |

Shared layout and drawing sit downstream of the logical tree in Z-Kit. The GTK experiment exercised direct widget operations only. It leaves shared layout, widget recycling and AppKit behavior open.

**First comparison.** Use Svelte's own keyed fixture as the starting point. Capture the calls before translating them into native operations. If the traces differ, locate the first difference in generated code, reconciliation or host translation. Specify the Zig constraint and the observable consequence before keeping a deviation.
