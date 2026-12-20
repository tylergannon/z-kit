# How to test compiled Svelte against custom renderers

Start with the object renderer in Node. Use the jsdom variant for crossings. Both execute the same suite with different sample directories. `packages/svelte/tests/custom-renderers/test.ts:L1-L8` `packages/svelte/tests/custom-renderers/test-dom.test.ts:L1-L8`

## Capture an independent reference

- `common_setup` selects runes and a custom renderer module, compiles the fixture directory and checks expected compiler failures. Work in a disposable copy because the harness writes generated files. `packages/svelte/tests/custom-renderers/shared.ts:L97-L125` `packages/svelte/tests/custom-renderers/shared.ts:L225-L235`
- `run_test` imports the compiled component, mounts into an object fragment or DOM root, checks initial output and passes the fixture event and serialization helpers. Cleanup checks empty serialized output and zero open connections. `packages/svelte/tests/custom-renderers/shared.ts:L184-L216` `packages/svelte/tests/custom-renderers/shared.ts:L242-L279`
- Instrument public `insert` and `remove` to record identities. The object renderer internally unlinks a node during insertion. Counting that helper as a runtime removal would misclassify moves. Serialization hides comments and object identity. `packages/svelte/tests/custom-renderers/renderer.ts:L38-L79` `packages/svelte/tests/custom-renderers/renderer.ts:L155-L165` `packages/svelte/tests/custom-renderers/renderer.ts:L252-L275`

## Choose a failure to expose

- Distinguish invisible anchors from empty content before and after an event. `packages/svelte/tests/custom-renderers/samples/anchors-are-comments/_config.js:L10-L32`
- Preserve false, zero and empty string across direct and spread attributes. This fixture overrides the stringifying setter. `packages/svelte/tests/custom-renderers/samples/attribute-values-pass-through/_renderer.ts:L3-L11` `packages/svelte/tests/custom-renderers/samples/attribute-values-pass-through/_config.js:L13-L32`
- Check multiple event arguments. `packages/svelte/tests/custom-renderers/samples/event-handler-no-propagation/_config.js:L11-L22`
- Test a list by reversing three keyed custom children in a DOM parent, then removing the middle child. Supplement this ordering check with native focus and input assertions. `packages/svelte/tests/custom-renderers/samples-dom/keyed-each-custom-in-dom/_config.js:L6-L18`
