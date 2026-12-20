# Q024 · Can one Zig struct get a developer back to work on Save?

[The plan before running](TRIAL.md) · [Application source](app.zig) ·
[GTK fixture](main.zig) · [State transfer](state.zig) · [Driver](trial.py)

## Results and decision

**Yes for a small, explicitly modeled screen with full builds.** Across
ten sequences of five compatible edits, all 50
restored the expected controls and passed the next Enter check. Median
Save to GTK paint was **368.0 ms**, p95 **387.6 ms**, maximum **389.5 ms**.
The added field started at 7, became 9, and survived a new default of 99
in every sequence. Both the type and version changes reset the whole
screen to defaults in all ten trials apiece. Resets lose the draft.

**Matching structure alone is unsafe.** In all ten unguarded Home to Work
switches, the Home draft appeared next to a different selected task with
the same numeric ID. This shows a UI association error in the fixture.
No task was written. Bumping one version prevented that association by
throwing away the saved state. Detecting when meaning changes still needs
application knowledge.

For the next prototype I would keep the explicit State boundary, require a
meaningful scope for task IDs and use full builds on this machine. This
fixture does not establish costs for a larger app, or how much effort
ordinary authors would spend arranging state this way. It leaves the
choice of permanent host versus process replacement open.

### Milliseconds by edit

Nearest-rank p95 equals the maximum for groups of ten. The negative case
measures a fast but incorrect result. Regenerate with [summarize.py](summarize.py).

```text
group         n   median build    median paint   p95 paint   max paint
initial      10       1339.7          1384.0      1445.6      1445.6
heading      10        311.1           363.9       377.6       377.6
handler      10        315.7           368.3       387.6       387.6
reverse      10        323.8           376.1       388.8       388.8
add          10        320.5           372.9       382.7       382.7
reorder      10        309.1           361.2       389.5       389.5
type         10        300.8           351.9       379.4       379.4
collision    10        305.2           357.4       376.9       376.9
version      10        312.8           366.1       380.2       380.2
compatible   50        315.8           368.0       387.6       389.5
```

## What counts as automatic?

The app declares one flat State with defaults. The dev host passes its value to
a generic encoder and names its type once when decoding. Zig reflection walks
the fields. Exact name and type matches carry values forward. New fields keep
their current defaults. A removed field, changed type or version mismatch
discards the whole snapshot. Only NUL-free text, u32 and u64 are supported.
The receiver borrows text from a private, bounded input buffer. This is a
trusted local fixture with a 4 KiB cap. It has no protection against every
malformed or truncated input and no production persistence role.

The supervisor gets bytes over a pipe after compilation, closes the outgoing
process and sends those same bytes to the replacement. The only source edits
are in a scratch copy of app.zig. Adding bonus changes the application's
declaration, handler and displayed summary. No second field list, codec
change or migration function is needed. The driver names bonus in its edits
and expectations. The GTK host and transfer code never name it.

There is still application work. A developer must choose the recoverable
values, keep them current from widget callbacks, provide defaults, use stable
IDs and rebuild the view from those values. Here the handwritten GTK adapter
does those jobs. It binds a single draft to the selected row by convention.
There is no generic discovery of widget state, durable task write or running
Z-Kit framework in this experiment.

## What we exercised

Each fresh watcher starts with 20 tasks. Real Wayland keystrokes filter to
four, select the second, type a distinct draft and activate Enter. The five
filters each occur twice. Each sequence then changes a heading, changes Enter
from +1 to +3, reverses row order, adds bonus at 7, then moves bonus to the
front of the declaration and changes its default to 99. The selected item
moves from second to third. The new bonus reaches 9 through Enter. A separate
launch of the reordered executable without a snapshot must show 99 instead.

After each startup the program reports both entry texts, heading, counter
label and every GTK list row with a marker for selection, from after-paint.
The driver checks all of these against an independent expectation, sends
Return via wtype and checks again. A type change from u32 to u64 must reset
the screen including the draft. After typing a new draft the last two edits
both receive the very same saved Home bytes, first with a different board
and then with the version changed as well. The negative test expects the
unsafe result to be reproduced and records it as wrong-board.

Times start before writing the edit and end upon receiving the first GTK
report. They include building, publishing, requesting state, stopping the old
process and starting the replacement. The checks and subsequent input are
outside the timer. The final version case reuses already captured bytes.
The initial row starts after spawning the watcher and is excluded from warm
times. A GTK report measures neither presentation nor visual continuity.

## Reproduce

Use Zig 0.17.1, Python 3, pkg-config, GTK 4 development headers, Sway,
swaymsg and wtype on Linux. The private headless compositor and keystroke
helpers come from [Q022](../022-restart/desktop.py). The build uses Q022's
separate executable publishing step. No physical display is involved.
Run here with fresh output paths.

```sh
zig build test --summary all
python3 trial.py --full --csv /tmp/q024-full.csv
python3 summarize.py /tmp/q024-full.csv
# Reproduce the incremental failure on this machine
python3 trial.py --runs 1 --csv /tmp/q024-incremental.csv
```

Run by Codex, 2026-12-20. AMD Ryzen 7 255, Linux x86_64, GTK 4.24.2
(Cairo), Sway 1.12 (Pixman), Python 3.14.10, Zig 0.17.1 debug mode.

## Where the first attempts broke

The first incremental pilot stopped at the reorder.
The incremental replay failed there again. The
trace shows that the outgoing bytes had query
`plum`, draft `edit 1 plum` and selection 7. GTK reported `edit 1 plum`
in both entries and no rows. Re-encoding in the new process still gave
two distinct strings but a cleared selection. A snapshot-only test could
miss the wrong text in the filter. The full-build pilot
passed this edit. The pilot CSV files contain completed steps only.

We added the full-build switch and a diagnostic snapshot on mismatch after
the first failure. We then used `-fno-incremental` for the ten complete
sequences, retaining the resident watcher. The comparison implicates the
incremental path in this fixture. It does not isolate a compiler defect.
The timing claim above applies only to the full-build series.

## Independent review

[Claude Fable 5.2 review](fable-review.md) · [Review question](review-request.md)

Fable received the plan, the account above, the fixture and driver,
relevant Q022 helper excerpts, CSVs and the replay trace. It reviewed
these materials without tools and did not rerun the experiment.

I accept the narrow verdict. This supports automatic transfer of values
an author has put in State. One global draft cannot establish independent
draft ownership for two tasks. The board test only shows the wrong draft
and task appearing together. Scoping IDs is a proposal. The explicit version
reset is the only remedy tested. A developer changing an initializer might
also want a way to request fresh defaults.

Full builds are a useful control for this fixture. I would defer choosing a
build mode for Z-Kit until we measure a larger program. Fable proposes timing
the same heading edit with 10,000 and 50,000 lines of reachable Zig. That
would measure sensitivity to compiled code volume. A real app could still
have different dependencies and startup costs.
