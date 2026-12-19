# Q014 · Does comparing afterwards do what the 013 rewrite does?

**Demonstrated, as a control.** A session runs the author's handler as
ordinary Zig on the live state. It then compares the state with a kept copy,
field by field, and tells the runtime which values changed. The whole
mechanism is the 72 lines of [control.zig](control.zig) on top of the
unmodified [011 runtime](../011-observed-writes/runtime.zig). The handlers are
013's own [source file](../013-mixed-calls/mixed.ui.zig), compiled without
rewriting.

This was built to decide whether tracking mutable pointers at build time is
worth pursuing. It was never proposed as the design. Its cost grows with the
size of the state on every event, including an event that changes nothing.
[Proof 016](../016-handles/README.md) is the design that followed. The
[session record](../../sessions/2026-12-19-from-013-to-handles.md) tells how
the question arose.

## Why a control

A helper called once with a pointer into the store and once with a pointer to
a local must notify the first time and not the second. One compiled body with
no runtime test does the same thing both times. So only two of these hold:

1. The helper accepts both kinds of pointer.
2. There is no runtime test.
3. There is one compiled body.

013 chose the first two. Its number of compiled bodies is therefore at least
the number of reachable combinations, and no better generator gets under
that. A failed attempt to build something cleverer would prove little. A
cheap design that delivers the same result shows what the clever one would
have to beat.

The lines were set before running: pass 013's comparison, compile one body,
and cost under 1 ms per event at 10,000 rows.

## Results

| Line | Result |
| --- | --- |
| 013's comparison | Same seed, 4,096 batches. The same 5,296 view updates as 013, with 5,463 view runs against 013's 5,572 |
| One body at eight choices | One body in each of the review's three stress cases, about 1.7 KB of code, against 343,580 B and 142,718 B under 013 |
| Under 1 ms at 10,000 rows | 10 µs with 013's 6-byte rows. 48 µs with rows padded to 256 bytes |

Cost of one event that edits one row, median of seven rounds, optimized
build, one Linux laptop (Ryzen 7 255), Zig 0.17.1:

| Rows | 6-byte rows | 256-byte rows | 013 |
| ---: | ---: | ---: | ---: |
| 10 | 0.12 µs | 0.16 µs | 0.11 µs |
| 1,000 | 1.1 µs | 3.9 µs | 0.2 µs |
| 10,000 | 10 µs | 48 µs | 1.4 µs |
| 100,000 | 89 µs | 1,184 µs | 2.2 µs |

The control crosses 1 ms at about 25 MB of row data.

It also handled things 013 does not:

- **The host alias.** 013 left a badge stale when a host passed live storage
  through a plain parameter. [Here it updates](tests.zig#L299).
- **Refused constructs.** Nine things 013's grammar rejects are written as
  real handlers in [beyond.ui.zig](beyond.ui.zig) and pass a second
  4,096-batch comparison. They include `std.mem.swap`, `std.mem.sort`, a
  pointer saved between handlers and a helper chosen while running.
- **Writes outside the dispatcher.** They show up at the next comparison.
- **Planted faults.** Five ways of breaking the control were each caught.

## Limits

- **Every event pays for the whole state.** That is why this is a control.
- **Values match by construction.** The control runs the same plain code as
  the oracle, so the checks that carry weight are the view updates.
- **Reads are untouched.** Views still go through 013's lowering tool.
- **Two assertions differ from 013.** A transfer that nets to nothing runs no
  view here, and the host alias is fresh.
- **Only 6 of 013's 14 refused fixtures compile as plain Zig** as written
  (`python3 refused.py`), which is why they were adapted.
- **Not covered.** Adding or removing rows ([015](../015-keyed-list/README.md)
  does that), rows that own strings, and the doubled memory of the kept copy.

## Reproduce

Zig 0.17.1 and Python 3 on a 64-bit POSIX host. `growth.py` needs Zig's LLVM
backend and GNU `size`.

```sh
zig build test --summary all   # 11 tests
zig build time
python3 growth.py
python3 refused.py
```
