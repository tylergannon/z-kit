# Hot module replacement and continuity

The HMR wrapper keeps a stable route to the latest component function. On replacement it destroys the old inner effect and calls the incoming component again. A stable wrapper alone gives no guarantee that local state survives.

- **Compiler handshake.** With HMR enabled the compiler emits an `import.meta.hot` guard, wraps the component and registers an accept callback. A missing module short-circuits the update. For renderer crossings the generated code avoids wrapping the guest twice. `packages/svelte/src/compiler/phases/3-transform/client/transform-client.js:L517-L542` and `packages/svelte/src/compiler/phases/3-transform/client/transform-client.js:L620-L634`.
- **Version identity.** Incoming versions share the original reactive source. This lets old and new references update the same wrapper without accumulating block effects. `packages/svelte/src/internal/client/dev/hmr.js:L87-L106`.
- **Instance identity.** The wrapper reuses the exports object, clears enumerable keys and copies fresh property descriptors. It passes the same props, resolves the anchor, suppresses replacement intros and forwards node bounds without duplicating transition lists. `packages/svelte/src/internal/client/dev/hmr.js:L19-L76`.

**What to test in Zig.** Alternate updates through old and new child records, reload the parent and remount the child. `packages/svelte/tests/runtime-runes/samples/hmr-nested-update/_config.js:L31-L57` verifies version routing. Separately count transition events using `packages/svelte/tests/runtime-runes/samples/hmr-transition-events/_config.js:L9-L35`. Neither fixture demonstrates migration of arbitrary component-local state, preservation of editor focus or a reload latency target.
