# What must a custom renderer implement?

Start with the experimental opt-in. Setting `experimental.customRenderer` to true permits a component to select a renderer module. The renderer defines the meaning of its tags and attributes. `documentation/docs/07-misc/08-custom-renderers.md:L5-L9` `documentation/docs/07-misc/08-custom-renderers.md:L29-L53`

## The 19 required operations

`createRenderer` returns its argument unchanged. The generic type carries the contract. `packages/svelte/src/renderer/index.js:L1-L2` `packages/svelte/src/internal/client/custom-renderer/index.js:L18-L28`

- Construct and inspect with `createFragment`, `createElement`, `createText`, `createComment`, `getNodeType`, `getText` and `setText`. Read text or comments, write text. `packages/svelte/src/internal/client/custom-renderer/types.d.ts:L8-L28` `packages/svelte/src/internal/client/custom-renderer/types.d.ts:L42-L43`
- Navigate with `getParent`, `getFirstChild`, `getLastChild` and `getNextSibling`. Mutate with `insert` and `remove`. Insert before an anchor, append at null, move an attached node and drain a fragment in order. `packages/svelte/src/internal/client/custom-renderer/types.d.ts:L45-L68` `documentation/docs/07-misc/08-custom-renderers.md:L366-L378`
- Preserve `getAttribute`, `setAttribute`, `removeAttribute` and `hasAttribute` separately. The setter accepts arbitrary values, the getter declares string or null. Nullish template values request removal. Class and style arrive as strings. `packages/svelte/src/internal/client/custom-renderer/types.d.ts:L30-L40` `documentation/docs/07-misc/08-custom-renderers.md:L380-L387`
- `addEventListener` and `removeEventListener` accept options. Plan listener ownership in Zig because element removal need not trigger individual listener removals. Only mixed rendering needs optional `embed` or `host`. `documentation/docs/07-misc/08-custom-renderers.md:L389-L396`

## Where does binding belong?

Component binding and element `bind:this` work. Other element bindings, transitions, animations and raw HTML fail compilation. Start an editable control with a value attribute and an event. Check the negative fixture before adding syntax. `documentation/docs/07-misc/08-custom-renderers.md:L238-L251` `packages/svelte/tests/custom-renderers/samples/bind-directive/_config.js:L1-L5`
