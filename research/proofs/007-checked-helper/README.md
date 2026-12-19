# Proof 007 · Can we reuse an in-place helper without lending a pointer?

**Q004d · Demonstrated for a closed grammar.** Keep a small helper in an
[ordinary Zig file](domain.zig). Compile it normally for domain callers.
For the UI, [generate a second version](check.zig#L56) with a value parameter
and a value result. This addresses the [proposed helper boundary](../../../docs/architecture/preliminary/zig-ui.md#where-ordinary-zig-takes-over).

```zig
pub fn complete(task: *Task) void {
    task.done = true;
    task.points = task.points +| 1;
}
```

The UI version runs the same assignments on a local `var task` and returns
it to [003's replacement boundary](../003-mutator-escape/proof.zig#L76).
The UI never calls the original pointer function. Zig's implicit pointer
dereference for [field access](https://ziglang.org/documentation/master/#Pointers)
lets the same statements operate on a pointer or a value.

## Why it works here

[The validator](check.zig#L31) requires an exact signature and a nonempty
block containing only assignments to two known scalar fields. It checks
[every operand](check.zig#L17) recursively. Reads can use those fields,
boolean and numeric literals, negation and saturating addition or subtraction.
There is no operation to name an external destination, take an address,
invoke more code or stash an alias. It emits the validated block from the
same parse. Zig then parses and type-checks the result.

**Author cost.** Supply source in a separate file with the exact import,
parameter name and signature shown. Even a harmless nested call, local
temporary, conditional or early return falls outside this experiment. The
helper can edit only this flat, self-contained task. It cannot use identity,
arbitrary pointers or external state. For ordinary opaque functions the
[retention counterexample](../003-mutator-escape/README.md) still applies.
This is a source transformation alternative to [006's explicit value
helpers](../006-compiled-list/README.md), with no integration into 006.

## Reproduce and challenge

Run `zig build test generate --summary all` here. Compare the input with
`zig-out/values.zig`. Keep sibling proofs 003 and 004 present.

- [Differential test](tests.zig#L7) compares the original and generated
  helpers on all 512 combinations of a boolean and a byte. Three helpers
  give 1,536 comparisons of both resulting values and change decisions.
- [Negative cases](check.zig#L96) require 13 separate rejections, including
  an interior address, a hidden call inside arithmetic, a late escape after
  valid writes, a global declaration and a pointer return.

Any divergent value, missed change, or accepted escape would contradict
the result. This is evidence for these helpers and restrictions, without a
general safety claim about Zig. See [the build step](build.zig) and the
installed Zig 0.17.1 `std/zig/Ast.zig` APIs `rootDecls`, `blockStatements`,
`getNodeSource` and `render`.

**Experimental sign-off by Codex** on x86_64 Linux, Zig 0.17.1. Both tests
passed. [Research ledger](../../README.md)
