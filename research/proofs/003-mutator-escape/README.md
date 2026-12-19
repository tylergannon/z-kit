# Proof 003 · Can a helper keep the draft?

**Q004 · Counterexample.** A function type alone cannot tell a caller which
`*Task` helper will retain an address. An ordinary typed boundary can reject
**all** such helpers. This distinction matters for the
[proposed component boundary](../../../docs/architecture/preliminary/zig-ui.md#where-ordinary-zig-takes-over).

## What escaped

[Three functions](proof.zig#L13) all have type `fn (*Task) void`. All three
set the same flag. One saves nothing, one saves the argument, and one saves
only `&task.flags.done`. [The test](proof.zig#L27) calls each through the
same function pointer type. After commit, both saved addresses still let
the test change the draft. Neither changes the copied, committed flag.

The caller deliberately keeps the allocation alive. Repeating the delayed
write against [002's stack draft](../002-proxy-boundary/proxy.zig#L24) after
return would use an expired pointer. We never do that. Copying protects the
record in this case. It cannot keep the helper's saved pointer valid.

A [second counterexample](proof.zig#L51) copies a record containing a nested
slice. The helper writes through the copy and returns an error. The original
title still changes from `A` to `X`.

## A smaller boundary

[Replacement](proof.zig#L76) accepts a helper of type `fn (T) anyerror!T`.
An error or equal result leaves the record alone. A changed result commits
once and returns a flag the caller can use for invalidation. Two independent
compiler checks reject a [mutable helper](pointer_helper.zig#L5) with a
compatible return type and a [nested slice](shallow_copy.zig#L3).
The [build](build.zig#L11) checks each diagnostic separately.

**Author cost.** Return an updated value. Booleans, integers, fixed arrays and
structs of these work here. An existing in-place helper needs a
[trusted adapter](proof.zig#L84). Comparing the record can touch every field.
To keep a live reference, [002's proxy](../002-proxy-boundary/README.md#retained-access)
requires a live host and a stale-handle check.

**Limits.** This tests one call boundary. It assumes normal Zig ownership,
no independent access to the root, no hidden addresses in integers, and no
reentrant edits. Zig can pass aggregate values by reference. The helper lacks
a writable parameter in this API. No physical copy or sandbox is promised.
The proof leaves open what a compiler could establish for a restricted
helper body. See Zig's [lifetime rules](https://ziglang.org/documentation/master/#Lifetime-and-Ownership)
and [parameter passing](https://ziglang.org/documentation/master/#Pass-by-value-Parameters).

## Reproduce

Run `zig build test --summary all` here. Reject this finding if the shared
signature excludes either retaining helper, or if either forbidden call
passes the replacement boundary.

Experimental sign-off by Codex on x86_64 Linux, Zig 0.17.1. Three runtime
tests passed and both expected diagnostics matched. Sol supplied the initial
fixture. Claude Fable suggested the interior-pointer and shallow-copy controls.
[Research ledger](../../README.md)
