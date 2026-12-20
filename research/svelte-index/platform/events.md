# Event dispatch, attachments and action lifetime

Follow a listener from registration to teardown. The key distinction for a native port is which work depends on the browser event path.

- **Direct dispatch.** `create_event` captures the renderer mode at registration. Custom handlers receive all arguments outside reactive tracking. The public `on` helper returns a disposer that removes the wrapper with its options. `packages/svelte/src/internal/client/dom/elements/events.js:L67-L101` `packages/svelte/src/internal/client/dom/elements/events.js:L114-L119`
- **DOM delegation.** `delegated` stores handlers per element. Roots count shared listeners on both the target and document. `handle_event_propagation` consults the composed path and prior handling to avoid dispatching twice through nested roots. `packages/svelte/src/internal/client/dom/elements/events.js:L157-L174` `packages/svelte/src/internal/client/dom/elements/events.js:L193-L234` `packages/svelte/src/internal/client/dom/elements/events.js:L312-L336`
- **Attachment identity.** `attach` destroys the previous branch when the attachment function changes. A truthy replacement runs in a new effect. `packages/svelte/src/internal/client/dom/elements/attachments.js:L12-L32`
- **Actions.** Setup runs untracked. An optional update callback observes deeply read arguments after commit. Destruction runs through effect cleanup. `fromAction` adapts this convention to attachments using an argument getter. `packages/svelte/src/internal/client/dom/elements/actions.js:L14-L43` `packages/svelte/src/attachments/index.js:L97-L114`

To test teardown in Zig, reproduce a conditional removal that clears an object. The old attachment must still be able to log the previous object's value. `packages/svelte/tests/runtime-runes/samples/attach-teardown-old-value/_config.js:L4-L14`
