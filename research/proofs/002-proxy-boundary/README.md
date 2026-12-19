# Proof 002 · Retaining a task proxy

**Research only.** Keeping a checked handle is feasible. Letting ordinary
helpers keep the address of a live task introduces a separate problem.
This experiment evaluates the [proposed boundary](../../../docs/architecture/preliminary/zig-ui.md#where-ordinary-zig-takes-over)
using stock Zig types, independently of the component compiler.

## Retained access

Q007 uses a [proxy](proxy.zig#L4) containing a host ID and a slot generation.
The caller supplies a live host on each use. The [first two tests](tests.zig#L7)
retain the proxy across edits and reject access after slot reuse or with a
different host. This assumes distinct host IDs, a single thread and one slot.

The [counterexample](tests.zig#L43) keeps a raw pointer into valid host memory.
Calling `finish` through it changes the task while its revision stays unchanged.
A subscriber watching that revision would miss the change.

## Compiler checks

Q004a passes [a proxy address](reject_pointer.zig#L8) to a function accepting
`*Task`, then tries [a raw field write](reject_field.zig#L8) in a separate
fixture. The [build](build.zig#L11) requires both specific diagnostics.
Component syntax like `task.done = true` would need lowering to a checked
operation such as `task.set(&host, "done", true)`. Outside that language the
author uses the operation directly. Code with direct access to host storage
can still bypass this convention.

## Drafts

Q004b runs an [ordinary helper](domain.zig#L6) against a [local copy](proxy.zig#L24).
The [test](tests.zig#L30) checks one revision for two changed fields, zero for
a no-op, and rollback after a failed write. The cost is a record copy and
comparison. The proof allows only scalar fields and assumes a synchronous,
non-reentrant helper that never saves the pointer. The helper signature
alone cannot enforce that lifetime. [Zig lifetime and ownership](https://ziglang.org/documentation/master/#Lifetime-and-Ownership)

## Reproduce

Run `zig build test --summary all` here. Experimental sign-off by Codex on
x86_64 Linux, Zig 0.17.1. Four runtime tests passed and both expected compiler
errors matched. [Research ledger](../../README.md)
