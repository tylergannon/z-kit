# Effects and scheduling

Choose an effect by when it must run, which reads it tracks and who can retire it. Leptos separates local scheduling, immediate work and retained rendering. A native host’s frame submission remains a separate decision.

## Coalescing notifications and final wake

The sender sets a bit and wakes a weak receiver. Multiple notifications before polling collapse into one pending bit. Dropping the last sender wakes the waiting task so it can exit and release captures. On a check, the effect validates cloned sources outside the lock. A dirty mark bypasses that validation.

`reactive_graph/src/channel.rs:L11-L76` · `reactive_graph/src/effect/inner.rs:L28-L57`

- [ ] **Maps review** Apply a saved viewport that sets center and zoom before the event loop yields. Inspect one pending receiver and one overview update using both final values. Close the overview while idle and verify the waiting task releases the overview without another map edit.
- **Zig risks** A lost final wake leaks captures. A queued receiver may outlive its sender. Re-entering while holding the source list lock can deadlock.

## Scheduled effects and previous results

An ordinary effect schedules its initial execution for the next tick. Each run replaces dependencies, cleans the prior run’s scope and can pass a prior result into a stateful callback. A paused owner skips execution. The local and thread-capable constructors respect the effects feature. The isomorphic variant runs independently of that switch.

`reactive_graph/src/effect.rs:L3-L13` · `reactive_graph/src/effect/effect_function.rs:L1-L31` · `reactive_graph/src/effect/effect.rs:L80-L111` · `reactive_graph/src/effect/effect.rs:L168-L201` · `reactive_graph/src/effect/effect.rs:L386-L439` · `reactive_graph/tests/effect.rs:L202-L256`

- [ ] **Maps review** Enable a location-history panel that records a leg from the previous location to the current one. Inspect that registration returns before the first sample. Pause recording, move, resume and move again. Verify the paused sample never produced a leg and the callback received the prior recorded location from its effect. Inspect the scheduling path for a worker-safe export separately from UI work.
- **Zig risks** Previous results must survive the prior run’s cleanup. Callback contexts can outlive stack frames. Thread-capable effects must keep native widgets on the UI thread.

## Watches and handler isolation

A watch evaluates the dependency function under its observer. The handler receives current and prior dependency values plus its previous result, outside that tracking region. The immediate flag controls the first handler call. The thread-capable variant has separate spawn and storage requirements.

`reactive_graph/src/effect/effect.rs:L313-L367` · `reactive_graph/src/effect/effect.rs:L448-L505` · `reactive_graph/tests/watch.rs:L76-L123` · `reactive_graph/tests/watch.rs:L125-L179`

- [ ] **Maps review** Watch itinerary revisions for autosave. Open an existing trip and confirm no save. Change the export format, then move a stop. Only the move should save, using the new format. Inspect the handler’s format read and the registered sources. Contrast with an immediate preview watch that initializes on open. Inspect the ambient observer and owner at handler entry. Only the predicate is explicitly wrapped. The handler has no unconditional untracking guard here. Do not assume cleanup registered there belongs to the watch. Step the executor from a neutral event-loop boundary and flag any nested pump for separate investigation.
- **Zig risks** Dependency values borrowed by the handler cannot escape into the save request. Keep prior dependency and prior handler result separately owned. Restore the observer after errors.

## Immediate effects, recursion and explicit batching

An immediate effect may recurse. Its mutable callback variant rejects reentry. Scoped forms register cleanup. Run counters and thread identity constrain which run can add dependencies. Nested batches defer immediate effects until the outer exit. The pending batch is a process-wide static in `reactive_graph/src/effect/immediate.rs:L203-L206`. Check linked cameras in two windows under one outer batch before assuming per-window isolation. This function offers no general transaction or frame guarantee.

`reactive_graph/src/effect/immediate.rs:L66-L135` · `reactive_graph/src/effect/immediate.rs:L150-L183` · `reactive_graph/src/effect/immediate.rs:L301-L360` · `reactive_graph/src/effect/immediate.rs:L389-L414` · `reactive_graph/tests/effect_immediate.rs:L97-L129` · `reactive_graph/tests/effect_immediate.rs:L231-L262`

- [ ] **Maps review** Link two cameras. Step a single zoom change and verify the linked camera’s model updates before the setter returns. Restore a bookmark that changes both center and zoom through nested batches. Inspect a single linked update at outer exit. Trigger a zoom clamp that writes back once, then verify the final active sources follow the clamped camera. A deferred redraw can hide incorrect intermediate writes. Check an immediate effect directly. It can run synchronously without the scheduled effect task. In the linked pane read the “has stops” memo before its source count. Going from one to two to three stops must update the exact count despite stable truth, as in `reactive_graph/tests/effect_immediate.rs:L266-L292`.
- **Zig risks** Recursion can alias mutable callback state. Nested error returns need a defined batch exit. Shared batching across threads can couple independent windows.

## Retained render effects and deferred cleanup

A conventional render effect initializes synchronously and its lifetime follows the retained effect object. Later executions receive prior view state with deferred cleanup, allowing the rebuild to use that state. An asynchronous initial value runs in captured owner and observer context. The debug hot-reload hook is optional and separate from normal updates.

`reactive_graph/src/effect/render_effect.rs:L22-L40` · `reactive_graph/src/effect/render_effect.rs:L163-L215` · `reactive_graph/src/effect/render_effect.rs:L218-L243` · `reactive_graph/src/effect/render_effect.rs:L278-L313` · `reactive_graph/tests/effect.rs:L261-L310`

- [ ] **Maps review** Open a stop editor with a focused title and partial selection. Check its initial caption before the next tick. Update the route distance while typing. Confirm the same editor retains focus and selection and the rebuild can read the previous view before cleanup. Repeat with a restored asynchronous preview and inspect release of its first resources on replacement. Drop the panel and confirm no further rebuilds.
- **Zig risks** Cleaning the old view before rebuilding can free borrowed widget state. Failed replacement can leak both versions. A delayed wake can target a recycled widget.
