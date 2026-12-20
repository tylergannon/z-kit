# Q026 · Replace behavior while a GTK window and reactive store stay alive

**Demonstrated for one binding over two fixed scalar slots.** In five
sessions, each with two code replacements, the same GTK button invoked
the new compiled handler. The same store retained both values. The label
switched which value it followed. Every retired guest's handler and
computation counters stayed fixed after replacement.

[Original plan](TRIAL.md) ·
[Trial driver](trial.py) · [Engine](engine.zig) · [GTK host](main.zig)

## What this buys Z-Kit

This tests a narrow part of the [permanent host design](../../../docs/COMPILER_AND_HMR.md).
The host owns the original [Q016 store](../016-handles/store.zig), widgets,
and GTK signal connection. The [guest](guest.zig) supplies two functions
through a private [C ABI](abi.zig). It reads and writes by slot ID through
the host. Q016 records the reads while running a view cell. During a
switch the host replaces the cell, disconnecting its old subscriptions.
The first evaluation in the [next library](guest_b.zig) reads the new
dependency. Nothing serializes or migrates the two values.

The reusable idea is to let the lifetime of source values extend beyond
the lifetime of the code that observes them. Our existing experimental
store could already support this split for a fixed root. The renderer,
slot IDs and event routing are handwritten. A component whose local slots
normally die on teardown will need an explicit ownership decision.

## One trace

In run 1, left was 10 and right was 15. A displayed 20. The driver
incremented left to 11, waking A, and scheduled a delayed press. The host
installed B before flushing. B immediately displayed 46 (three times 15
plus one). A's queued computation and delayed press never ran. Incrementing
left to 12 left the evaluation count unchanged. Incrementing right to 16
produced 49. A keyboard press on the same button added 3 to right and
produced 58. The third library restored A's behavior using the live values.
A delayed press carrying the first A's generation was still rejected.

## What ran

* Five private headless Sway sessions with varied starting edits. In each,
  stock Zig built A, B, then A again under unique filenames. The last two
  builds happened while the host was running. The host used dlopen with
  local visibility and retained all loaded images. It required separate
  counters for each. No incremental watch mode or timing study.
* All ten switches had an old Q016 run pending and a GLib idle callback
  scheduled. The host rejected all ten old tickets and five first-generation
  replays. Fifteen current tickets and fifteen keyboard presses invoked
  the expected handler. The driver checked host values, per-image counters,
  store run and edge counts, and the GTK label getter after paint. It also
  checked one focused window for that process at the original geometry.
  The host checked widget addresses and mapping, store and handle identity,
  and one live reader after flushing. Teardown checked for no queued or
  living readers and no remaining root links.
* Separately, a headless Zig test used one local function table for 1,024
  replacements under the testing allocator. Each iteration also rejected
  a mismatched ABI before replacing the queued reader. This exercises
  store cleanup, not repeated loading of 1,024 shared libraries.

## Limits

The formula is a tracked view computation with one reader. This leaves a
multi-stage derived graph, changing state schemas, component-local ownership,
and a compiled template untested. The result says nothing about the known
Q016 issues with recycled items. The fixture uses no such items.

Only one delayed event is outstanding. The host captures a generation when
scheduling it. GTK's ordinary button path selects the current guest when the
signal arrives. We did not test input arriving mid-switch, raw callbacks
registered by the guest, background work or reentrancy. The host aborts on
load or flush errors. No rollback, unloading or long-session memory claim.
GTK reports and mapping checks do not measure display presentation.

## Reproduce

From this directory with Zig 0.17.1. The live run additionally needs Linux,
GTK 4 headers, pkg-config, Python 3, Sway, swaymsg and wtype. It imports
Q022's private compositor and keyboard helpers. Choose a new CSV path.

```sh
zig build test --summary all
python3 trial.py --csv /tmp/zk26-live.csv
```

Run by Codex, 2026-12-20, Linux x86_64, GTK 4.24.2 with Cairo, Sway 1.12
with Pixman, Zig 0.17.1 debug. The experiment is independent of the product.

## Independent review

[Claude Fable 5.2's review](fable-review.md) · [Question](review-request.md)

Fable reviewed the plan, account above, source, relevant Q016 and Q022
excerpts and all 110 observations. It did not run code. I had omitted
the unit test transcript from its packet. I reran the 1,024-replacement
test with a fresh local cache after review.

Fable judged the narrow claim demonstrated. Copying pointers and comparing
them with globals that never change adds little evidence. Persistence here
rests on the single initialization and connection in the code, the same
live process and window, and observed values and behavior across the swaps.

The main open question is ownership. The host knows about exactly one
reader and retires it directly. A compiled component could create several.
The smallest follow-up would let the guest register two related computations
with the host, queue both, retire their scope and check old and new invocation
counts. That would test whether teardown reaches every reader.
