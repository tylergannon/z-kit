# Which names belong to authors, generated code or the host?

Start with the package export map. Compiler syntax, application imports and generated helper calls each have a distinct entry point.

- **Author surface.** Ambient declarations let tooling type `$state` as the underlying value. Public package paths include the compiler, renderer, reactivity adapters, stores and server API. See `packages/svelte/src/ambient.d.ts:L11-L24`, `packages/svelte/package.json:L42-L46` and `packages/svelte/package.json:L96-L123`.
- **Generated calls.** Resolve `svelte/internal/client` through `packages/svelte/package.json:L54-L59`. The module reexports block operations, template constructors, reactive primitives and renderer switching. Some names are aliases, including `user_derived` exported as `derived`. See `packages/svelte/src/internal/client/index.js:L12-L29`, `packages/svelte/src/internal/client/index.js:L102-L142` and `packages/svelte/src/internal/client/index.js:L199-L200`.
- **Target selection.** At the package root, `svelte-custom-renderer` selects the client before worker, browser and default conditions. Default resolution selects server behavior. Server lifecycle exports preserve destruction, stub mount callbacks and reject imperative mounting. See `packages/svelte/package.json:L22-L29` and `packages/svelte/src/index-server.js:L7-L39`.

**Trace setup.** For a Node custom-renderer comparison, select `--conditions=svelte-custom-renderer`. Default server resolution rejects both renderer creation and the compiler-injected feature flag. See `packages/svelte/package.json:L77-L81`, `packages/svelte/src/renderer/index-server.js:L3-L18` and `packages/svelte/tests/custom-renderers-server/test.ts:L3-L25`.
