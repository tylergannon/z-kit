# From a compiled template to the active renderer

Trace a mount through `from_tree`, then trace the same tree under a different renderer. A renderer crossing occurs when an embedded component or snippet uses another renderer.

## Creating and positioning nodes

- `fragment_from_tree` walks strings, comment markers and element tuples recursively. Static attributes are applied before descendants are appended. `packages/svelte/src/internal/client/dom/template.js:L178-L219`
- `from_tree` creates fresh custom nodes for each instance. The DOM path caches a template for cloning. Before a fragment drains, `assign_nodes` records first and last nodes on the active effect. A single root occupies both endpoints. `packages/svelte/src/internal/client/dom/template.js:L241-L275` `packages/svelte/src/internal/client/dom/template.js:L49-L54`
- For custom renderers, `create_anchor` creates a comment. `insert_before` asks the active renderer for the anchor's parent, then calls its `insert`. A batched Zig host can defer physical placement only if logical reads already see prior edits. `packages/svelte/src/internal/client/dom/operations.js:L116-L119` `packages/svelte/src/internal/client/dom/operations.js:L447-L466`

## Crossing and cleanup

- `push_renderer` saves the current renderer and suspends hydration for custom content. Pair it with `pop_renderer` even on error. DOM uses null. `packages/svelte/src/internal/client/custom-renderer/state.js:L23-L59`
- `cross` tries guest `embed`, then host `host`. One host node represents a guest range bounded by two markers. Teardown removes this range and calls optional `destroy` even after a failed render. `packages/svelte/src/internal/client/custom-renderer/cross.js:L41-L67` `packages/svelte/src/internal/client/custom-renderer/cross.js:L86-L141`
- For shared containers, inspect the synchronization hook before user effects and the backward walk over guest ranges. The regression checks keys, host order and guest text inside an effect. `packages/svelte/src/internal/client/custom-renderer/containers.js:L45-L62` `packages/svelte/src/internal/client/custom-renderer/containers.js:L154-L176` `packages/svelte/tests/custom-renderers/samples-dom/shared-container-order-effect/_config.js:L12-L35`
