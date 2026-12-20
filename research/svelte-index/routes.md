# Start with the behavior you want to reproduce

Follow a row to a note, then open its cited lines in the pinned checkout. For a feature spanning layers, read down a group or follow the handoff below it.

## Compile a component

| Question | Evidence |
| --- | --- |
| What runs before code generation? | [Preprocessing, parser, AST and compile entry points](compiler/pipeline.md) |
| Is this identifier reactive, local or invalid? | [Scope resolution, rune classification and diagnostics](compiler/analysis.md) |
| When does assignment become a signal write? | [Lowering declarations, reads, assignments and helpers](compiler/lowering.md) |
| What is created once and what updates? | [Static template factories, anchors and generated effects](compiler/templates.md) |

Follow a field mutation through **Update state**. Follow a template factory through **Render a list**.

## Update state

| Question | Evidence |
| --- | --- |
| How can a write through an alias trigger work? | [Source equality, proxies, arrays and missing properties](reactivity/writes.md) |
| Can dependencies change while the result stays equal? | [Ordered reads, versions, push and pull validation](reactivity/graph.md) |
| Who cleans up after a rerun or removal? | [Effect tree, teardown and ordering](reactivity/effects.md) |
| When can a host publish a batch? | [Scheduling, async suspension, commits and user effects](reactivity/batches.md) |
| Why does Svelte retain previous runs? | [Decision log, known bugs and skipped reproductions](reactivity/decisions.md) |

For external data, continue to **Connect other systems**. For visibility during a pending update, see **Compose components**.

## Render a list

| Question | Evidence |
| --- | --- |
| What must a backend implement? | [Custom renderer contract, fragments, attributes and binding limits](renderer/contract.md) |
| Which renderer receives an insertion? | [Tree creation, active renderer, crossings and shared containers](renderer/dispatch.md) |
| Which row actually moves? | [Keyed each reconciliation, sibling choice and ranges](renderer/keyed.md) |
| How can we record a real Svelte trace? | [Compiled fixtures, object renderer, test harness and identity checks](renderer/conformance.md) |

Then inspect **Work with native controls** to distinguish the generic operation from browser behavior.

## Compose components

| Question | Evidence |
| --- | --- |
| Who owns a mounted instance? | [Mount, unmount, lifecycle and context](components/mount.md) |
| How does a child communicate with a parent? | [Props, two-way binding and snippets](components/props.md) |
| What happens when the active branch changes? | [Conditionals, key blocks and branch lifetime](components/branches.md) |
| Who sees pending work and errors? | [Await, boundaries, fallback and recovery](components/boundaries.md) |
| What survives a development edit? | [Hot module replacement and component identity](components/hmr.md) |

For the owner of a branch's subscriptions, return to **Update state**.

## Work with native controls

| Question | Evidence |
| --- | --- |
| Why did a controlled input lose its caret? | [Text binding, selection and composition](platform/input.md) |
| Who receives an event and releases its listener? | [Delegation, propagation, actions and attachments](platform/events.md) |
| Does a value go through a property or attribute? | [DOM updates and custom elements](platform/attributes.md) |
| How are moving or leaving nodes animated? | [FLIP, transitions, springs and tweens](platform/motion.md) |
| What work can a style compiler do ahead of time? | [CSS scope, selector pruning and emission](platform/styles.md) |

These are browser precedents. Check the custom renderer contract before assuming any of them run on a native host.

## Connect other systems

| Question | Evidence |
| --- | --- |
| Which implementation does an import select? | [Public exports, package conditions and generated helpers](interfaces/exports.md) |
| How is a subscription linked to a component? | [Readable and writable stores and signal adapters](interfaces/stores.md) |
| Can one map key invalidate independently? | [Reactive collections and external subscriptions](interfaces/collections.md) |
| How does the server produce HTML? | [Server code generation and rendering](interfaces/server.md) |
| How does a client reuse an existing tree? | [Hydration markers, mismatches and recovery](interfaces/hydration.md) |

For the native project, use the server path as a second example of the compiler feeding a different target. Z-Kit Web continues to run Svelte itself.
