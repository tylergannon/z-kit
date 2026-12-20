# When does an attribute write become a property write?

Trace property assignment, removal and lifecycle callbacks separately. Browser custom elements and Svelte custom renderers follow different paths.

- **Direct writes.** `set_attribute` checks its cached value, removes nullish attributes and uses a discovered setter for eligible non-string values. `get_setters` walks DOM descriptors but returns an empty set for custom renderers. `packages/svelte/src/internal/client/dom/elements/attributes.js:L216-L234` `packages/svelte/src/internal/client/dom/elements/attributes.js:L692-L729`
- **Spreads.** Missing previous keys become null. DOM input type is applied before value. Removal can require restoring browser defaults. Custom renderers receive `defaultValue` and `defaultChecked` through renderer-aware helpers. `packages/svelte/src/internal/client/dom/elements/attributes.js:L341-L374` `packages/svelte/src/internal/client/dom/elements/attributes.js:L521-L555`
- **Class and style.** Custom renderers get a whole combined attribute. DOM updates can toggle classes or mutate individual properties. `packages/svelte/src/internal/client/dom/elements/class.js:L22-L57` `packages/svelte/src/internal/client/dom/elements/style.js:L40-L64`
- **Web components.** `set_custom_element_data` clears tracking around setters that might invoke lifecycle hooks. Svelte's element wrapper converts attributes into typed props and defers destruction one microtask to tolerate moves. `packages/svelte/src/internal/client/dom/elements/attributes.js:L251-L298` `packages/svelte/src/internal/client/dom/elements/custom-element.js:L194-L210` `packages/svelte/src/internal/client/dom/elements/custom-element.js:L234-L263`

To test a host with order-sensitive properties, start with the multiline hidden input. Permuting spread and type must preserve the same text. `packages/svelte/tests/runtime-runes/samples/input-type-before-value-spread/_config.js:L3-L15`
