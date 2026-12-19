# Relay · a native reactive task board

**Q008 · Demonstrated under the limits below.** Can a compiled component,
ordinary Zig edits, and a native renderer agree on which task changed after a
move, a storage relocation, an inspector closing, and slot reuse? One stale
label or one delayed click applied to a replacement task would disprove it.

This is disposable research for the [Zig UI proposal](../../../docs/architecture/preliminary/zig-ui.md#acceptance-cases).
No product requirements, compiler fork, web runtime or HMR.

[Follow-up counterexamples](../009-authoring-limits/README.md) examine what
this demonstration leaves out, including adding a field or binding, editable
text, and dispatch across two boards.

## Try it

Use Zig 0.17.1, SDL3 and Cairo development packages discoverable by
`pkg-config`. Run from the repository root.

```sh
cd research/proofs/008-relay
zig build run
```

Click **Start tour** or press **G**, then click the highlighted control or
press **N** for each step. The guide dispatches normal commands. A different
action leaves the tour. Press **R** to reset or **Q** to quit.

The blue cursor follows a **position**. The orange pin follows a **task**.
Press **U** to exchange two open tasks. Both still say Open. Press **F**
to toggle the pin. Only the task that moved to row one should turn green.

| Input | Action |
| --- | --- |
| Click a row, 1–8, ↑ or ↓ | Move the cursor |
| Click a checkbox | Select and toggle in one commit |
| U / D | Move the task up or down, keeping the cursor in place |
| T / + / P | Toggle, score or pin the current task |
| I / F | Detach or remount the pin inspector, or toggle its task |
| A / X | Add the next preset task or delete the current one |
| B / V | Queue or deliver a toggle for the pinned task |

Try **R B X A V**. A new task occupies the old slot. Delivery must report
“Stale toggle rejected” and leave the new task open. **R B V** is the
positive control. **R B I I V** revokes the event even though the task lives.

## What runs

1. [The build](build.zig) runs [006](../006-compiled-list/lower.zig) over
   [relay.zui](relay.zui) and [007](../007-checked-helper/check.zig) over
   [actions.zig](actions.zig). Run `zig build generate` and inspect
   `zig-out/generated/component.zig` and `values.zig`. The original
   `toggle(*Task)` is also ordinary, testable Zig. The generated edit
   modifies a local copy and returns a value. [The bridge](../006-compiled-list/bridge.zig)
   applies changed fields through [004's list](../004-list-identity/model.zig).
2. [The owner](app.zig) mounts eight pairs of positional cells, one cursor
   status and one conditional pin status. Each event flushes once. A delayed
   action carries slot, generation and inspector lifetime. The displayed
   ticket is only a human-readable identifier. Growth allocates new storage
   before releasing old storage.
3. [The receiver](frame.zig) applies numbered batches in order. Order,
   cursor, pin and visibility have their own updates. Absent text patches
   preserve the previous value at a position. The footer shows **text**
   evaluations and patches only. A blue mark means re-evaluated with equal
   output, green means published, dark means skipped. Points on both cards
   come from the row. Each card's diagnostic refers to its `.done` binding.
4. [The recording host](trace.zig) and [the native window](main.zig) both
   use that receiver. [Layout](surface.zig) rebuilds the display list from
   retained values and compares five regions. Changed regions cross into
   [Cairo](paint.c) in one borrowed batch. [SDL](host.c) still uploads the
   whole texture. Fewer paint commands alone establish no speedup.

## Verification

Run here with Python 3. The first three commands need no display. The
fourth runs the actual native executable with SDL's dummy video driver.
The last one uses FFmpeg with libx264 and creates a 28-second walkthrough.

```sh
zig build test --summary all
zig build trace -- uf+
python3 watch.py
zig build smoke
sh record.sh Relay.mp4
```

For individual PNGs and the recorded state after each input, use a new
directory. Replay accepts window coordinates and individual keys.

```sh
SDL_VIDEODRIVER=dummy zig build run -- --replay /tmp/relay-frames 100,565 f + i 1 t i a b x a v
```

| Probe | Observed in the signed run |
| --- | --- |
| [Zig tests](tests.zig) | 8 passed. 1,024 comparisons of generated and original helpers, 10,000 actions against full evaluation, 10,000 visibility changes with bounded view capacity, and allocation failure injection. |
| [Independent Python list](oracle.py) | 19 cases, 6,576 commands, 6,595 matching states including startup. Python object identity substitutes for the Zig slot allocator. |
| [Native replay](smoke.py) | 103 frames at 1×, 63/64× and 5/4×. Each state matched the Python result. Selected pixels checked row selection, checkboxes, pin markers and live status colors. All PNGs matched forced full redraws byte for byte. 67 paints skipped at least one region. |
| [Incremental rebuild](watch.py) | Six versions through one logged incremental trace compiler launch. Changed a label, scoring rule and selector, then restored the sources. The process runs fresh for each version. This measures build behavior, without inferring per-declaration reuse. |
| [Negative controls](watch.py) | A bad selector failed with `UnknownSelection`. A call to `save(task)` failed with `OnlyAssignments`. A legal checkbox stuck on compiled and failed the Python check at startup. |

**Counterexample from review.** The first renderer re-read the entire
order from the model on each event. Swapping equal rows emitted zero text
patches while titles moved. A correct picture hid a missing update.
The current consumer has no model access. A test requires an order update
and zero text patches on that swap. It also rejects skipped and duplicated
batches.

**Second counterexample.** At a 1083 × 709 window size, antialiased
background clears accumulated coverage at fractional pixel boundaries.
The second PNG differed from a full repaint. The renderer now clears the
entire backing surface on creation and fills region backgrounds with
opaque pixel-aligned edges. [The replay](smoke.py) checks both fractional
scales and exiting the guide without a model edit.

**Remaining limits.** The compiler handles these binding and assignment
forms. Layout, structural commands and lifetime checks are handwritten.
The demo uses flat tasks, short static labels, eight fixed positions,
a single thread and one pending event. The checkbox contract uses
`"1"` and `"0"`. Hidden positions keep their bindings. Deleting the first
of eight re-evaluated 17 of 18 cells. Only the final inspector can unmount
here. This leaves general keyed row lifetimes, arbitrary pointer-taking
functions, user text, persistence and performance open.

**Experimental sign-off by Codex** on Linux x86_64 with Zig 0.17.1,
SDL 3.4.22 and Cairo 1.18.6. The graphics checks used a hidden software
window. Physical display behavior and macOS remain unverified.
Claude Fable reviewed the state boundary and found the snapshot gap.
Gemini Neon proposed falsification checks. Sol wrote the independent
list model. Opus contributed the SDL transport. Codex integrated and
extended the code and ran the checks.

[Research ledger](../../README.md) · [Helper restrictions](../007-checked-helper/README.md) · [Compiler reuse measurements](../005-declaration-reuse/README.md)
