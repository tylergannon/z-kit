# Claude · Three risks for GTK Maps

Codex summary of Claude’s independent ranking, with source qualifications checked against the [pinned inventory](../leptos-index/coverage.md). Claude focused on graph, guard and threading behavior and did not reread actions or async derivations on this pass. These are leads for open investigations. None has been cleared by a working app.

## 1. Dead subscribers retain memory or reach a replacement

A camera may still list a closed overview. The Rust [effect identity](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/effect/inner.rs#L19-L26) pairs an address with a weak reference. [Equality uses the numeric identity](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/graph/subscriber.rs#L256-L266). [Dead entries can remain until capacity pressure](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/graph/sets.rs#L71-L92). A raw Zig address can be recycled. A waiting task also needs [its terminal wake](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/channel.rs#L23-L40).

From the first window, investigate how a stale edge could reach a live replacement or retain captures. Follow generation checks, task exit and listener ownership. Distinguish an inert entry from a retained widget. A raw count of subscriber slots cannot settle this question.

## 2. Borrowed data survives a reentrant change

A note typed for the second visit can land on the third if a preceding stop disappears. Rust [resolves the current position](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/keyed.rs#L594-L615) before [mapping a guard](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/keyed.rs#L706-L746). [Vector access itself uses the index](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/keyed.rs#L101-L109). Memory safety alone cannot guarantee correct record identity. [Signal notification snapshots the subscriber list](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/signal/subscriber_traits.rs#L56-L62).

Explore callback reentry from phase one. Look for live iterators during notification and mutable borrows that survive publication. In phase two, challenge the editor to preserve the intended visit through growth and reordering. Inspect what actually persists.

## 3. Workers enter a single-threaded graph

A tile decoder might update a signal while a pan changes its subscribers. Without synchronization, even a correctly identified target can suffer a lost wake or corrupted collection. Rust carries [memo lock ordering](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/computed/inner.rs#L14-L22), [overlapping computation states](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/computed/inner.rs#L149-L166) and [thread-sensitive immediate effect tracking](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/effect/immediate.rs#L402-L410). The [default arena has a sandboxed alternative](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src/owner/arena.rs#L22-L29). These mechanisms do not make every local value worker-safe.

Set the thread boundary in phase one. In phase three, trace a real worker completion through ownership transfer, dispatch and teardown. Seek a route around that boundary. If simultaneous graph access is claimed, investigate overlapping runs, lock order and disposal directly. Smooth interaction with serialized delivery leaves that broader claim open.
