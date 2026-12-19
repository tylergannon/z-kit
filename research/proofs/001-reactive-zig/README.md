# Proof 001 · Compiling a reactive badge with stock Zig

**Research only.** This is one possible answer to the
[`zig-ui` authoring question](../../../docs/architecture/preliminary/zig-ui.md#the-authoring-test).
The example deliberately uses a single text binding, two fixed rows, and a
recording host. The syntax and implementation carry no product requirements.

## Reproduce

From this directory, use Zig 0.17.1. The last command also needs Python 3 on
a POSIX host. It runs in a temporary copy and leaves the source alone.

```sh
zig build test -fincremental --summary all
zig build run
zig build generate
python3 watch.py --compare-paths
```

Compare [badge.zui](badge.zui) with the generated `zig-out/badge.zig`.
For interactive edits, run `zig build run --watch -fincremental --verbose`
and change the badge text or its index in `badge.zui`.

## Q001 · Source transformation

**Demonstrated.** One extra builtin spelling, `@state(Model)`, fits the
existing Zig parser's grammar. The build tool consumes it before semantic
analysis. Zig checks and compiles the resulting module.

The author writes a [binding](badge.zui#L21) against plain structs.

```zig
return if (model.tasks[model.selected].flags.done) "done" else "open";
```

The [transformer](instrument.zig#L13) treats the final field as a location
and recursively lowers the index as a separate read. The generated expression
below is split over lines for readability.

```zig
return (if (model.read(&model.value.tasks[
    model.read(&model.value.selected)
].flags.done)) "done" else "open");
```

The [toggle](badge.zui#L17) becomes a write to the leaf and a read of its old
value. The [build graph](build.zig#L4) compiles the host tool and passes
the output into the normal Zig compiler. The [transformer tests](instrument.zig#L122)
exercise a different field path, a dynamic index on the left of an assignment,
and rejection of an address escape.

**Bounds.** This is a small extension over a subset of Zig. Component functions
use the reserved receiver `model`. Their bodies accept assignments and returns
with scalar paths, indexing, identifiers, literals, boolean negation, and
`if` expressions. The tool assumes trusted model declarations and signatures.
It performs no general name resolution or alias analysis. A pointer escape in
a supported function body must fail the transform. See the
[explicit expression cases](instrument.zig#L36).

## Q002 · Reactive behavior

**Demonstrated.** The host owns one generation-checked binding scope. While
the binding runs, each scalar read marks its byte offset in a bitset. An
actual change to an observed scalar marks the binding dirty. Flush rebuilds
dependencies before comparing the new text with the previous text.
[Store and scope](signals.zig#L42) · [Recording host](example.zig#L6)

Observed output from `zig build run` follows.

```text
mount: open (evaluations=1)
toggle hidden row: (no patch) (evaluations=1)
select row 1: done (evaluations=2)
toggle selected row: open (evaluations=3)
```

The [equal-label test](example.zig#L24) is a stronger check. Both rows start
open. Switching rows produces no patch, yet the next change to the old row
must skip evaluation and the next change to the new row must update the badge.
Two more tests check batching and a disposed scope with queued work.

**Bounds.** Fixed storage makes offset identity possible. The bitset costs
one bit per byte of the model, rounded to its storage unit. The host supplies
valid indices, pairs scopes with their original store, and retains only static
text. Growing collections, shared mutable storage, arbitrary Zig callbacks,
and interaction among multiple effects remain open.

## Q003 · Incremental compilation

**Demonstrated with a stable path.** In a preliminary control run the watch
session still passed a deliberately broken assertion. The optional
`--compare-paths` control now reproduces stale behavior with a label edit.
It changes only the module path in a disposable build. The generator
writes a new cache path for the new input while the resident compiler's
original command line still names the previous file. The staged output
contains `"closed"` and the executable still prints `done`. The control
reports what happened so a future compiler fix is visible.

The [build step](build.zig#L15) now stages each generated file at the same
install-prefix path, `badge.zig`. Both consumers depend on staging. The
generator keeps its normal cache. The resident compiler continues reading
the same module path.

[The stable-path check](watch.py#L14) edits only the component input. It checks
the generated selection read, the demo's observable output, and the number
of verbose incremental compiler launches for `badge-demo`.

| Input revision | Observed when selecting row 1 | Evaluations so far |
| --- | --- | ---: |
| Original | `done` | 2 |
| Change the label | `closed` | 2 |
| Bind to row 0 regardless of selection | No patch | 1 |
| Restore the original | `done` | 2 |

All four runs shared one logged `-fincremental` badge compiler launch.
The third run checks that editing the binding changed the dependencies.
The fourth checks restoration of a previous generator input. This evidence
covers watch integration. [Proof 005](../005-declaration-reuse/README.md)
measures per-declaration analysis separately. Speedups remain unmeasured.

## Sources and sign-off

- Svelte's [deep state](https://svelte.dev/docs/svelte/$state#Deep-state)
  and [runtime dependency tracking](https://svelte.dev/docs/svelte/$derived#Understanding-dependencies)
  motivate the nested access and selection fixture.
- Zig's [build system guide](https://ziglang.org/documentation/master/build.html#Generating-Zig-Source-Code)
  describes feeding generated source into another compilation step.
- For the exact tested toolchain, locate `lib_dir` with `zig env`. See
  `std/zig/Ast.zig:149,231` for parse and render, and
  `std/zig/Ast/Render.zig:30-45,322-326` for expression replacement.
  In `compiler/Maker/Step/Compile.zig:48-55`, incremental watch enables
  compiler reuse. In `compiler/Maker/Step.zig:493-534,593-603`, an existing
  compiler receives an update before the verbose launch path is reached.

**Experimental sign-off by Codex** on x86_64 Linux with stock Zig 0.17.1.
Five tests passed, the four-line trace matched, and the watch check passed
all four revisions. This records the local run. macOS verification is open.
Return to the [research ledger](../../README.md).
