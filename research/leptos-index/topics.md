# First pass · Find the upstream mechanism

Resolve paths under the pinned [source root](README.md). Each note names the operation to inspect, its relevant implementation and comparison cases, proposed manual exercises and porting risks. The source ranges are local cache bookmarks, not line numbers in a translated library. For the inverse route start with [a Maps gesture](themes.md).

| Starting question | Primary source note | Follow the boundary |
|---|---|---|
| Who owns an arena item, supplies a context or releases an old callback? | [Ownership](leaves/ownership.md) | [Effects](leaves/effects.md) for deferred teardown and [async](leaves/async.md) for poll scope |
| Can a read subscribe without cloning, a writer notify without a payload, or half a signal survive? | [Signals](leaves/signals.md) | [Ownership](leaves/ownership.md) for scope lifetime |
| Which accessor, conversion, callback, serialized value or build feature is involved? | [Value APIs](leaves/values.md) | [Signals](leaves/signals.md) for actual borrowing, [fields](leaves/fields.md) for store adaptation |
| When is a memo dirty, checking or running, and how is equality handled? | [Propagation](leaves/propagation.md) | [Effects](leaves/effects.md) for what a downstream subscriber does next |
| How do watches, coalesced wakes, immediate batches and render effects differ? | [Effects](leaves/effects.md) | [Propagation](leaves/propagation.md) for changing read sets |
| Is this a derived load, one command, independent submissions or a barrier? | [Async work](leaves/async.md) | [Ownership](leaves/ownership.md) for cancellation and thread affinity |
| Which nested writes wake ancestors and which readers ignore siblings? | [Fields](leaves/fields.md) | [Patch](leaves/patch.md) for generated projections and bulk changes |
| Why does a removed stop disappear from a list but remain in a cached inspector? | [Collections](leaves/collections.md) | [Patch](leaves/patch.md) for structural order and [ownership](leaves/ownership.md) for actual disposal |
| What does derivation generate for a field, a variant or a keyed patch? | [Patch and generation](leaves/patch.md) | [Collections](leaves/collections.md) for key resolution and [fields](leaves/fields.md) for access |

## A third route · Choose the risk first

- **Borrow escapes.** Look up the [read or write guard](leaves/signals.md), follow its [projection](leaves/fields.md), then inspect how [callbacks and adapters](leaves/values.md) keep data alive. Check the moment a short borrow turns into queued work.
- **Identity changes.** Compare [source identity](leaves/signals.md), [arena identity](leaves/ownership.md) and [field path or key](leaves/collections.md). Ask which can outlive a mounted view and which are meant to reconnect after absence.
- **Allocation fails inside a read.** Start with [subscriber sets](leaves/propagation.md), [field triggers](leaves/fields.md) and [registered waiters](leaves/async.md). A successful constructor does not reserve every future edge. For each failure identify the last valid value, subscription and owner.
- **Reentry.** Trace [guard release](leaves/signals.md), [immediate callbacks](leaves/effects.md) and [patch notification order](leaves/patch.md). External callbacks can invalidate storage or rebuild a key map while an outer traversal still expects it.
- **Thread and task boundaries.** Compare [local storage](leaves/ownership.md), [concurrent memo invalidation](leaves/propagation.md), and [poll-time context](leaves/async.md). Serialized UI delivery is useful but cannot exercise concurrent access.
- **Feature or language mismatch.** Check [build switches](leaves/values.md), [store derivation](leaves/patch.md) and [context](leaves/ownership.md). Separate a Rust implementation device from the behavior promised to Maps.

The [file ledger](coverage.md) provides direct paths when an upstream change names a file.
