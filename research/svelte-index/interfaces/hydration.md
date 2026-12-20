# How does hydration recover structure and reuse data?

Two independent mechanisms can reuse server output. Trace the node cursor for markup and the key lookup for data.

- **Markers.** The server emits HTML comments for block boundaries. The client cursor advances through existing nodes and ends on a closing comment that becomes the block anchor. Missing nodes and unexpected siblings at reset trigger mismatch handling. See `packages/svelte/src/internal/server/hydration.js:L1-L6` and `packages/svelte/src/internal/client/dom/hydration.js:L34-L68`.
- **Recovery.** `skip_nodes` counts nested blocks, including failed boundaries and numbered branches, and optionally removes content up to the matching end marker. `read_hydration_instruction` requires a comment. See `packages/svelte/src/internal/client/dom/hydration.js:L93-L137`. The recovery fixture expects a mismatch warning and reconstructed content even inside a boundary with a fallback. See `packages/svelte/tests/hydration/samples/boundary-mismatch-recovery/main.svelte:L1-L7`, `packages/svelte/tests/hydration/samples/boundary-mismatch-recovery/_config.js:L1-L5` and `packages/svelte/tests/hydration/samples/boundary-mismatch-recovery/_expected.html:L1-L1`.
- **Data.** Experimental asynchronous `hydratable` caches encoded entries per render key. A client continuation can still look up that data after DOM traversal ends. See `packages/svelte/src/internal/server/hydratable.js:L16-L41` and `packages/svelte/src/internal/client/hydratable.js:L13-L36`.

**Reusable test.** Check resulting markup and original object identity independently. The harness compares optional snapshot references after flushing in `packages/svelte/tests/hydration/test.ts:L134-L165`.
