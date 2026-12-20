# How does a store connect to a component?

The public store contract is a subscription protocol. `Readable.subscribe` returns an unsubscribe function. `Writable` adds `set` and `update`. Start at `packages/svelte/src/store/public.d.ts:L10-L47`.

- **Publication.** The first subscriber starts the producer and each subscriber immediately receives the current value. Removing the last subscriber stops the producer. Writes invalidate subscribers before a shared queue delivers values, including nested updates. See `packages/svelte/src/store/shared/index.js:L34-L95`.
- **Combination.** The store API's `derived` subscribes to explicit inputs and waits for pending invalidations to clear. Its cleanup guards against callbacks already queued after unsubscription. See `packages/svelte/src/store/shared/index.js:L129-L180`.
- **Generated access.** `store_get` tracks a mutable source per store name, switches subscriptions when identity changes and treats synchronous initialization separately. `setup_stores` attaches cleanup and marks the component unmounted. See `packages/svelte/src/internal/client/reactivity/store.js:L36-L80` and `packages/svelte/src/internal/client/reactivity/store.js:L130-L148`.
- **Explicit adapters.** `toStore` installs a render effect inside a root. `fromStore` subscribes during tracking and samples directly otherwise. See `packages/svelte/src/store/index-client.js:L81-L120` and `packages/svelte/src/store/index-client.js:L162-L203`.

**Zig comparison.** Check that a diamond publishes only complete pairs and that writes through either side of the adapter converge. Follow `packages/svelte/tests/store/test.ts:L371-L398` and `packages/svelte/tests/store/test.ts:L640-L668`.
