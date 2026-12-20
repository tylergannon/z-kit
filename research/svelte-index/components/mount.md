# Component mount, context and teardown

Follow a root from the caller's target to the cleanup registered under its exports. A component's lifetime includes effects, a position in the tree and the context active during initialization.

- **Entry.** `_mount` installs the requested renderer and restores previous state on exit. `_mount_inner` creates a component root, supplies a missing anchor and invokes the component with anchor and props inside a boundary. `packages/svelte/src/internal/client/render.js:L165-L178` and `packages/svelte/src/internal/client/render.js:L187-L222`.
- **Context.** `push` saves the parent and active effect. `pop` creates deferred user effects, marks initialization complete and restores the parent. In async mode a late context setter can fail. `packages/svelte/src/internal/client/context.js:L173-L215` and `packages/svelte/src/internal/client/context.js:L122-L139`.
- **Lifecycle.** In runes mode `onMount` runs the callback untracked in a user effect and accepts a synchronously returned cleanup function. `onDestroy` uses that return path. `packages/svelte/src/index-client.js:L91-L121`.
- **Ownership.** Cleanup removes an internally created anchor and any root listener. A weak map pairs exports with teardown. Unmount deletes the entry before invoking cleanup. `packages/svelte/src/internal/client/render.js:L242-L267` and `packages/svelte/src/internal/client/render.js:L289-L302`.

**Zig probe.** Test caller-owned anchors and repeated teardown separately. For context propagation from a programmatic wrapper, compare `packages/svelte/tests/runtime-runes/samples/create-context-programmatic/main.svelte:L12-L24` with `packages/svelte/tests/runtime-runes/samples/create-context-programmatic/_config.js:L3-L8`.
