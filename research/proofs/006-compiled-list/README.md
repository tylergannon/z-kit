# Proof 006 · Can the compiler enforce the smaller boundary?

**Q004 and Q005 · Demonstrated together.** A developer writes
[text bindings and event declarations](bindings.zui), including
these lines.

```zig
const focused = if (model.tasks[model.sel_id].done) "done" else "open";
const finishFocused = @edit(model.tasks[model.sel_id], domain.finish);
```

[The build](build.zig) compiles a native source generator. It walks Zig's AST,
chooses an [identity or position lookup](lower.zig#L24) and emits ordinary
Zig. Changing the selector changes the recorded reads. A missing item yields
`"missing"` in a binding and `error.Missing` in an edit.

[The bridge](bridge.zig#L43) combines [003's value check](../003-mutator-escape/README.md)
with [004's list](../004-list-identity/README.md). A handler accepts a task
value, returns its replacement or an error, and never receives a pointer into
the list. The bridge writes changed fields through the list. No author edits
to the readers, writers or task shape are needed to add a second view.

## A compiler failure is part of the result

[One input](reject.zui) names a helper expecting `*Task`. Importing the
generated module forces the [signature check](bridge.zig#L30), even though
the [negative test](reject.zig) never calls that handler. The build requires
this exact diagnostic substring.

```text
reject.zui:1:50: domain.mutating must take one Task by value
```

An early version deferred the [record check](../003-mutator-escape/proof.zig#L65)
until an edit ran through semantic analysis. In a temporary copy, importing
an unused value handler on a task containing a slice compiled. The check now
runs at import. Two more negative fixtures require rejection of a
[slice-backed task](shallow_list.zig) and a
[helper returning void](reject_result.zui), both unused.

[Other rejected forms](lower.zig#L112) include taking a task address, making
an arbitrary call, and using an unknown selector. A [positive trace](tests.zig#L6)
relocates storage, switches occupants with equal text, edits each selection,
and deletes and reuses the selected slot. A change only to points must skip
the flag binding. A stale edit must leave the replacement alone.

## Cost and limits

The original fixture uses only constant declarations for flags and edits.
[Relay](../008-relay/relay.zui) extends the same lowering tool with two
positional row forms. A flag reads `model.tasks[row].done` in a conditional
and a numeric label reads `model.tasks[row].points`. The host supplies a
fixed index at mount. The [row bridge](bridge.zig) stores decimal strings
for all 256 point values so the sink can retain them.
The selector names carry meaning in this grammar. Only the flat task in
004 is supported. Use a value-returning helper for edits. All generated
handlers assume a single thread, no reentrancy, and one flush after the
handler completes. A helper still owns its own pointer lifetimes and side
effects. This checks signatures at one boundary. It cannot inspect arbitrary
Zig code or enforce purity.

The location in the diagnostic comes from the helper token. It covers the
parameter and result diagnostics. Other errors can still point to generated
code. [A naming test](tests.zig#L53) verifies that adding a binding named
`flag` or a handler named `key` cannot collide with compiler locals. The
experiment uses a clean build, with no claims about watcher behavior.

## Reproduce

Run `zig build test --summary all` here, then `zig build generate` and read
`zig-out/component.zig`. Keep sibling proofs 003 and 004 alongside this one.
For the lowering tools see Zig's [build guide](https://ziglang.org/documentation/master/build.html#Generating-Zig-Source-Code)
and, under the Zig 0.17.1 library directory, `std/zig/Ast.zig` at
`tokenLocation`, `fullVarDecl`, `fullIf` and `builtinCallParams`.

**Experimental sign-off by Codex**, x86_64 Linux with Zig 0.17.1. Three
runtime tests passed and three independent compile failures matched. Claude
Fable identified the lazy record check and potential name collisions.
[Research ledger](../../README.md)
