# Q022 · Can a fresh process recover an editing session within 500 ms?

**Demonstrated for one GTK window on Linux.** A warm edit to one Zig
function took a median **127 ms** to reach a repainted, full-size tiled
window with the draft intact. The slowest of 100 edits took **144 ms**.
The window jumped every time. Speed and visual continuity need separate tests.

This is a disposable alternative to the [permanent host proposal](../../../docs/COMPILER_AND_HMR.md).
It leaves that design and the product build unchanged. See the [trial criteria](TRIAL.md).

## What happened on Save

A Python supervisor changed one function that feeds the visible build number.
Stock Zig rebuilt the executable while the previous process continued running.
After a successful build the supervisor requested five values from GTK on its
UI thread, started a fresh process, checked the new revision and widget values,
checked the old draft again, then retired the old process. A final paint and
a Sway query checked the restored dimensions, position and keyboard focus.

The app reconstructed 10,000 deterministic rows. The filter `pear` left
1,000 items. Selection was item **500**, at filtered position **50**.
The draft entry, separate from the list, always received focus. The list
was scrolled 1,000 pixels down.

* The driver typed `red pear` and moved left four characters.
* It introduced a real compilation error and typed `x` into the still-running
  previous version. The draft became `red xpear`.
* After correcting the source, the driver checked every replacement against
  the old widget values and the expected state. At the end of each series
  it typed `y` without refocusing. Both windows produced `red xypear`,
  caret at character 6.

### The part a timing number misses

In all 100 tiled handoffs, Sway divided the workspace
while both processes lived. In all 20 floating handoffs
with a private compositor rule, both windows occupied the same rectangle.

```text
Tiled     [       old 1000       ] → [ old 500 ][ new 500 ] → [       new 1000       ]
Floating  [ old 760 at (120,70)  ] → [ new over old       ] → [ new 760 at (120,70)  ]
```

In **all 120** replacements, GTK reported scroll offset zero at the end of
the first paint. The program sets the offset after layout. In the first
pilot GTK turned 1,000 into 996 during the following allocation, so the
fixture now allows one correction and checks again after painting.
The monitor was virtual. We know which frames GTK painted and which sizes
Sway assigned. Whether a person sees a flash remains open.

## Measurements

Milliseconds, with 100 generated handlers. Each column is an independent
median. The final column includes querying Sway, checking the previous
process, terminating it and explicitly requesting another paint.

| Mode | Build and stage | Request snapshot | Launch to first paint | Edit to restored paint | Edit to final paint, median / p95 / max |
|---|---:|---:|---:|---:|---:|
| Tiled | 31.15 | 0.15 | 63.77 | 110.72 | 127.14 / 128.26 / 143.97 |
| Floating | 31.36 | 0.15 | 63.38 | 96.76 | 110.77 / 110.89 / 110.90 |

Separate compiler runs used 20 unique warm edits per size and mode. Both
kept `zig build --watch` running with a 5 ms debounce. The clock starts
before writing the source and includes the watcher, compilation, linking,
staging and reading the successful build report. The installed program
then printed the computed revision and exited without opening GTK.

| Generated handlers | Incremental median / p95 | Full rebuild median / p95 | Incremental executable launch to exit, median |
|---:|---:|---:|---:|
| 10 | 28.93 / 30.23 | 338.71 / 369.19 | 25.72 |
| 100 | 30.81 / 32.61 | 331.50 / 345.78 | 25.66 |
| 1,000 | 33.16 / 35.66 | 343.77 / 356.73 | 26.07 |

The initial builds in those six series ran 1.35–1.44 s with warm global
tool caches and a new project directory each time. A cold toolchain can
take much longer. The handlers are tiny additions in one file, called
through a table. A separate `nm` check found 10, 100 and 1,000 distinct
handler symbols. This varies compiled code while keeping widget count
fixed. It says little about rebuilding a large application with many
modules, generic instantiations or template generation.

### Two ways a benchmark could lie

1. **Stale install.** With the default install step, the watch build reported
   success but `zig-out/bin/restart` returned 0 for edits 1, 2 and 3. The
   corresponding compiler outputs returned 1, 2 and 3. The install step
   reported a cache hit. The trial's [publish step](build.zig) copies the
   compiler artifact to a fresh inode and renames it into place. Existing
   processes retain their own executable. The driver verifies the running
   revision every time.
2. **Duplicate build notifications.** One save could produce a second
   successful summary with a cached compile. [The watcher](watch.py)
   waits for an actual successful compile before launching a candidate.
   This parser depends on Zig 0.17.1's debug build output.

## What the framework should leave possible

These are proposed constraints for the reactive and renderer discussions.

* **Identify the editing target.** A component instance, state slot and
  stable item key must survive a rebuild. Filtered positions, widget
  addresses and runtime signal handles have meaning only in one process.
* **Separate source values from things the UI can reconstruct.** Restore
  an opt-in draft, selected ID and query before the first effects run.
  Recompute the filtered list. If a field changes type, allow just that
  field or component to start from defaults. No migration was tested here.
* **Distinguish mounting from being ready.** Give the renderer a chance
  to restore focus, a character offset and a scroll anchor after layout,
  then read back the outcome. A stable item plus an offset is worth testing
  when changing row height. A permanent window may be necessary to avoid
  retiling.
* **Decide when input changes hands.** A final comparison catches some
  late edits, but a real supervisor needs a rule for writes arriving after
  capture and for startup side effects. This trial stopped on mismatch.
  It did not exercise simultaneous typing during the handoff.

The next question is whether a developer sees disruptive resizing or
scrolling on the target desktop. Test that before optimizing the compiler.

## Reproduce

Linux, Zig 0.17.1, Python 3, GTK 4 development files, pkg-config, sh, cp
and mv. Window runs also need sway, swaymsg and wtype. Run from this directory.

```sh
zig build test --summary all
python3 trial.py --runs 20 --csv /tmp/incremental.csv
python3 trial.py --full --runs 20 --csv /tmp/full.csv
python3 trial.py --windows tiled --sizes 100 --runs 100 --csv /tmp/tiled.csv
python3 trial.py --windows floating --sizes 100 --runs 20 --csv /tmp/floating.csv

# Counterexample on this machine, expected to exit nonzero with a stale revision
python3 trial.py --stock-install --sizes 10 --runs 1
```

The driver uses temporary working copies and starts a private headless
compositor for the window runs. The five synthetic fields travel as text
through stdout and process arguments. Use only fixture values. No user data,
persistent session files or generic protocol are needed. The standalone
Zig test checks input parsing and Unicode offsets without a display.

**Run by Codex, 2026-12-19.** AMD Ryzen 7 255, x86_64 Linux 7.3.6,
Zig 0.17.1 debug, GTK 4.24.2 with Cairo, Sway 1.12 with Pixman, Python
3.14.10. This is software rendering on one machine. There was no test
of Hyprland, AppKit, physical display latency, arbitrary window positions,
undo, input methods, layout changes or reloading production data.
