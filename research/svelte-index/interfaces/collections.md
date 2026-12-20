# Reactive Map and Set lookups, iteration and external subscriptions

Svelte uses explicit reactive wrappers for collections and event sources. The client exports are listed in `packages/svelte/src/reactivity/index-client.js:L1-L7`.

- **Lookup.** `SvelteMap.get` tracks a source for a present key and the collection version for a miss. `SvelteSet.has` follows the same strategy, bounding storage for unsuccessful searches. See `packages/svelte/src/reactivity/map.js:L139-L163` and `packages/svelte/src/reactivity/set.js:L124-L145`.
- **Iteration.** Keys read the size source. Values and entries read the broader version. Setting an existing key to a different value updates the latter and any existing per-key source. Deletion invalidates a tracked key, removes its source and updates size and version. Eager observers wait for coordinated changes. See `packages/svelte/src/reactivity/map.js:L197-L245` and `packages/svelte/src/reactivity/map.js:L267-L289`.
- **Native events.** `createSubscriber` starts an external listener on first tracked use. An update increments a version. Cleanup waits a microtask before decrementing the count, allowing resubscription during reruns. Last removal stops the listener and invalidates cached reads. See `packages/svelte/src/reactivity/create-subscriber.js:L54-L95`.

**Zig comparison.** Replace a key while retaining final size and test iteration order. Separately verify that the same listener is removed exactly once after teardown. See `packages/svelte/src/reactivity/map.test.ts:L715-L762` and `packages/svelte/tests/reactivity/media-query.test.ts:L8-L27`.
