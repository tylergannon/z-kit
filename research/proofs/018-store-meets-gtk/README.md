# Q019 · The 016 handle store driving a real GTK window

**Demonstrated on Linux, roughly, with five lines changed in the store and
twelve workarounds around it.** The [016 handle store](../016-handles/README.md)
now holds the state of a real GTK 4 window: two text fields tied both ways
to it, seven buttons, and a list of 10,000 rows of which about 205 have
widgets. Beside it is a control: the same window with no store.

The question, the window's rules and the pass lines were written first, in
[PASS.md](PASS.md), and were not reworded. What the first runs showed is in
a dated note at the end of that file.

How to read the labels: **[measured]** means it was run on this machine in
this session and the output is in [evidence](evidence). **[read]** means it
was read in source and not run. **[unchecked]** means reasoning or memory.

## The risks, biggest first

1. **This proof found no speed reason to track writes at 10,000 rows, and
   the store's own work is too small to see.** The store and its views took
   3 to 21 millionths of a second per event, under 1 % of the work on every
   workload. The control, which compares everything after every event,
   spent about 0.1 ms doing so. Every difference between the two versions
   is smaller than the difference between two runs of the same version.
   GTK is nearly all of the time in both. At 100,000 rows the control's
   comparing grows to 0.6 ms per event, which crosses the line I set in
   advance on four workloads (three in the first run) and is still about
   a thirtieth of a frame. So if
   the store earns its place, this proof does not show it doing so through
   speed. [measured]

2. **What a person would feel here comes from GTK and from how a change is
   described to it.** Typing one letter in the filter is 11 ms of work at
   10,000 rows in both versions, over the 8 ms line set in advance, as
   predicted. Removing the first row and appending one **in the same
   event** costs 6.4 ms at 10,000 rows and **110 ms at 100,000**, where
   either change alone costs about 1 ms. The store keeps only its latest
   list change, so the glue falls back on replacing the whole list in GTK.
   The control's simple comparison does the same. [measured]

3. **The store needed twelve workarounds in the glue, and five of them have
   one cause.** GTK calls the program back in the middle of the program's
   own call. The store is built on nothing else happening while a view
   runs. The table below is the main result. The glue that results is
   fragile: one flag decides that everything GTK reports during an update
   is an echo. [measured that each was needed, except where marked]

4. **The times are not what a person feels on a screen.** They end when
   GTK finishes painting, on a desktop with no screen. Commands were run by
   function keys: a keyboard press of a real GTK button adds 250 ms that
   GTK puts there on purpose. Two runs of the same workload differ by up to
   0.5 ms. Nobody has looked at this window. [measured, and the last is a
   plain fact]

5. **The checks were chosen and written by the author of the code.** The
   oracle is a separate model, and it was wrong twice on its first runs. It
   covers 29 steps of one script. None of the defects the critics found in
   the store was fixed; the window is written so as not to step on them.

6. **The control was the simpler program.** It needs the same guard, the
   same care with the keyboard and the same repair of the selection,
   because those are GTK's. It needs none of rows 3, 4, 5, 7, 8 and 9 of
   the table.

## Words used

- **Store**: [`store.zig`](store.zig), copied from proof 016. It holds the
  state and notices each write made through a handle.
- **Handle**: a small value that names one piece of state in the store.
  Reading and writing go through it.
- **View**: a function the store reruns when something it read was written.
  In 016 a view returned a number. Here it writes to a GTK widget.
- **Flush**: the store rerunning every view that is waiting.
- **Glue**: the hand-written Zig between the store and GTK, in
  [`main.zig`](main.zig). It is disposable. It is not a renderer interface.
- **Control**: the same window with plain Zig data and no store. After every
  event one function compares the data with what GTK was last told and
  rewrites every row widget.
- **Row widget**: the GTK objects that draw one row. GTK makes them only for
  rows in or near the visible part of the list.
- **Live row**: a row that has a view in the store right now.
- **Frame**: one redraw of the window.
- **Hidden desktop**: a `sway` compositor with no screen. The window runs in
  it and gets real key presses from `wtype`. It has no mouse.
- **Oracle**: a separate model of the window in Python, in
  [`drive.py`](drive.py). It is written from the rules in PASS.md and never
  sees the program's state.
- **Checked build** and **fast build**: the same program with Zig's safety
  checks and assertions left in, and as it would ship.

## What was built

| File | Lines | What it is |
| --- | ---: | --- |
| [`PASS.md`](PASS.md) | | The question, the window's rules and the pass lines, written first |
| [`store.zig`](store.zig) | 817 | 016's store. One line removed and four added, kept in [evidence/store.diff](evidence/store.diff) |
| [`state_store.zig`](state_store.zig) | 171 | The state in the store, and the nine commands written against handles |
| [`state_plain.zig`](state_plain.zig) | 174 | The control's state and the same nine commands in plain Zig |
| [`main.zig`](main.zig) | 1,153 | The window, the glue for both versions, the timing and the screen dump |
| [`tests.zig`](tests.zig) | 146 | No display: both kinds of state agree after each of 3,000 commands |
| [`drive.py`](drive.py) | 644 | The hidden desktop, the oracle, the screen check and the timing runs |

The text helpers and the way of writing a field are 017's, used from its
folder. 016's folder was not touched.

```
key press ──► GTK ──► handler ──► command writes through handles
                                         │
                          glue: pass list changes on to GTK's list
                                         │
                          store: rerun the views that read what was written
                                         │            ▲
                          views write to widgets ─────┘  GTK calls back in
                                         │               the middle of this
                          glue: selection, shown count, put-off work
                                         │
                                 GTK draws the frame
```

## Is the screen right

**Yes, for 29 steps, in both versions and both builds.** [measured,
[evidence/screens.txt](evidence/screens.txt)]

After each step the program writes out what GTK holds: both fields and the
cursor, the echo and status lines, the id of all 10,000-odd rows in GTK's
list in order, the id of every row that passes the filter, and for each row
widget the texts it shows and whether it is highlighted. The oracle works
out the same from the rules and the two are compared in full.

- Steps 1 to 23 are the script fixed in PASS.md. Steps 24 to 29 were added
  after the first run and are marked as added.
- The store version had 205 live rows at every step with a full list, the
  same as the number of row widgets GTK had tied to a row. With a filter
  that shows one row it had one.
- The store counted no refused use of a handle to a removed row.
- Real typing into the two-way field passes in both versions: the
  upper-case case ends `RED XPEAR` with the cursor at 5, and 43 letters at
  25 ms each arrive in order. [measured, [evidence/typing.txt](evidence/typing.txt)]

It did not pass at the first attempt. The first run failed at step 3 in both
versions. The causes were GTK's and the checker's, and none was the
store's. They are listed under [What GTK did](#what-gtk-did-that-neither-version-expected).

## The main result: which rules of the store got in the way

Numbers 1 to 11 are the predictions written in PASS.md before the first run.
Numbers 12 to 14 were not predicted. `RULE n` in `main.zig` marks each place.

| # | The store's rule | Where it bit | What was done instead | `store.zig` changed? |
| --- | --- | --- | --- | --- |
| 1 | Text is allowed only inside list items. Anything else is a compile error | The note and the filter text are text outside the list | The check was removed. Such text starts empty and is freed when the store is torn down | **Yes.** 1 line out, 4 in |
| 2 | No write while a view is running. The checked build asserts it | A view writes to a text field. GTK reports "changed" before that write returns, and the handler for "changed" writes to the store | One flag. Whatever GTK reports while the program is updating the screen is taken as an echo and ignored | No |
| 3 | No removing a view while a view is running | The filter view tells GTK the filter changed. Inside that call GTK takes row widgets off their rows | The removal is put off until the flush has finished. A put-off view can still run, so each row view first checks that its widget is still on its row | No |
| 4 | A view is given the store and one number, and returns a number | A row's view needs its widget | Row views use the lower-level mount, which passes a pointer. Every view returns 0, so the store's count of changed views means nothing here | No |
| 5 | The store's list helper mounts views for every item. A new view only waits in a queue until the next flush | GTK asks for a row widget when it wants one, about 205 of 10,000 | The helper is unused. Row views are mounted when GTK ties a widget to a row. A flush at that moment would run every other waiting view in the middle of GTK's list update, so the glue writes the row's text itself and the view runs later only to subscribe | No |
| 6 | Only the latest change to the list is remembered | Move, Several, Both ends, and the first fill of 10,000 rows | After two or more changes the glue compares all keys with GTK's and replaces everything between the first and the last difference in one call | No |
| 7 | Only a view that read a value hears about a write to it. A row with no widget has no view | A row hidden by the filter is edited so that it should now be shown | The command tells the glue which row it edited, and the glue makes GTK ask about that row again. This is the place that writes talking to the screen around the store | No |
| 8 | Any read while a view runs subscribes that view | GTK asks about all 10,000 rows from inside the filter view's call. Those reads would subscribe the filter view to every title | The glue hides the running view for the length of such a read, by setting a public field of the store. The store has no call for it | No |
| 9 | No write while a view runs, and no value computed from other values | The count of shown rows comes from GTK, inside the filter view's call | The glue reads it after the flush, writes it, and the views run a second time | No |
| 10 | The list has swap, insert and remove, and no move | Move | Three swaps, which then falls under 6 | No |
| 11 | `has` tells no view, and a read through a stale handle returns another row's data (the critics' defects) | **Nowhere.** As predicted | The glue keeps keys and never handles, and never asks `has` | No |
| 12 | A view reruns only when state changes | GTK drops its own selection when the selected row is filtered out, and does not put it back | After every update the glue compares GTK's selection with the state's and repairs it | No |
| 13 | Text in the store has no terminating zero | Every label write | The glue copies the text each time | No |
| 14 | Each append is one change to the list | Filling 10,000 rows is 10,000 changes | Falls under 6: one comparison and one call to GTK | No |

What each one looked like when run [measured unless marked]:

- **1.** The store with text outside the list passes the 3,000-command
  comparison against plain data under Zig's leak-checking allocator.
- **2.** With the flag switched off and the note stored in upper case, the
  checked build stops on the store's assertion at the first letter typed.
  The fast build kept running and, for the three letters tried, ended with
  the right text. That is not evidence that it is safe: the critics showed
  screens left wrong this way. [evidence/guard.txt](evidence/guard.txt)
- **3.** 2,403 removals were put off during the 29 steps, each because a
  view was running. The filter view is the only one whose call into GTK can
  take a widget off a row. [the count is measured, the attribution is read]
- **5.** GTK tied widgets to rows 2,408 times in the 29 steps. Each of those
  texts was written by the glue, and again by the row's view if the widget
  was still on that row at the next flush.
- **6.** 5 whole-list comparisons in the 29 steps of the store version,
  against 58 in the control, which compares after every event. What they
  cost is under [Time](#time-what-a-person-waits-for).
- **7.** With the glue's message switched off, the edited row stays hidden
  and the status line says 0 rows where the oracle says 1.
  [evidence/hidden.txt](evidence/hidden.txt)
- **8.** With the workaround switched off the screen stays right and time is
  wasted instead. Each letter typed in the filter costs 0.21 ms of store
  time in place of 0.02, and the first Edit afterwards reruns the filter
  view for nothing. [evidence/tracked-then-edit.txt](evidence/tracked-then-edit.txt)
- **9.** 34 second rounds in the 29 steps: one for every key typed in the
  filter and every append or removal.
- **12.** 8 repairs of the selection in the 29 steps, the same in both
  versions.

**Five of the fourteen have one cause: 2, 3, 5, 8 and 9.** GTK calls the
program back in the middle of the program's own call, and the store is built
on the idea that nothing else happens while a view runs. Proof 017 counted
callbacks inside 11 of 13 kinds of GTK call. If views only recorded what to
do to GTK, and the glue did it after every view had finished, those five
would not arise. That was not built here. [unchecked]

**What the store did not get in the way of.** The commands read much the
same in both files: 171 lines against 174. The keyed list kept each row's
identity through every move and removal. Keeping only visible rows live
worked: 209 views for 10,000 rows.

## What GTK did that neither version expected

These hit the store version and the control alike. All are [measured].

1. **A keyboard press of a button is held for 250 ms.** GTK shows the button
   pressed, waits, and then reports the click. Presses made in that time
   are dropped: of four presses 30 ms apart one arrived. Measured from key
   press to click: 250.3 to 251.1 ms.
2. **Removing the row that has the keyboard hands the keyboard to the first
   field and selects its text.** The next letter typed would replace the
   note. The glue now takes the keyboard off the list before rows leave it
   and gives it back afterwards.
3. **Rewriting a field while the user's own edit is still open makes GTK
   warn**, twice per rewrite: `Cannot begin irreversible action while in
   user action`. It is GTK's undo history objecting. The text still comes
   out right. Switching off the field's undo stops it, and that is what both
   versions now do. Making the rewrite wait until GTK has finished the
   user's edit might keep undo; it was not tried. **Proof 017 had the same
   warnings and its write-up missed them.** Its key script never looked at
   the error output. 017's README now says so.
4. **The keyboard enters the list on the selected row**, not on the first.
5. **GTK keeps about 180 row widgets beyond the 22 visible ones**, parked 4
   pixels high just above the list.
6. **A field's whole text is selected when the keyboard enters it by its
   shortcut**, so the next letter replaces it.
7. **Row widgets are tied to rows inside the call that changes the filter**,
   not later in the frame: no callback into the glue ran during the frame
   that followed. So new row views are mounted while the filter
   view is running. The store allows that, and they run later in the same
   flush.

## Time: what a person waits for

Measured inside the program, in the fast build, from the moment GTK is
handed a key press to the end of the paint of the next frame. Each workload
has its own fresh window and 24 events. Times are medians in milliseconds.
[measured, [evidence/time-10000.txt](evidence/time-10000.txt)]

- **Work** is everything except waiting for the display to ask for a frame.
- **State** is the command plus, in the store version, the store rerunning
  views and the views reading through handles.
- **Glue** is the rest of this folder's Zig.
- **GTK, event** is GTK's handling of the key and the calls the glue makes
  into GTK. **GTK, frame** is layout and paint.
- **Waiting** had medians from 0.1 to 9 ms here and depends on the display,
  not this code.

### 10,000 rows, store version

| Workload | Work | State | Glue | GTK, event | GTK, frame | Slowest work |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Type a letter in the note field | 0.81 | 0.003 | 0.003 | 0.19 | 0.56 | 1.24 |
| Type a letter in the filter | **11.10** | 0.021 | 2.11 | 4.69 | 4.48 | 14.68 |
| Edit a visible row | 0.85 | 0.005 | 0.003 | 0.13 | 0.68 | 1.29 |
| Append | 1.16 | 0.007 | 0.005 | 0.25 | 0.75 | 3.24 |
| Remove a visible row | 1.76 | 0.010 | 0.051 | 0.45 | 1.09 | 2.60 |
| Move a visible row | 1.33 | 0.003 | 0.058 | 0.29 | 0.98 | 2.09 |
| Several: edit, append two | 1.18 | 0.009 | 0.035 | 0.25 | 0.83 | 1.71 |
| Both ends: remove first, append | **6.38** | 0.011 | 0.89 | 4.62 | 0.80 | 8.51 |

### 10,000 rows, control

| Workload | Work | State | Glue | GTK, event | GTK, frame | Slowest work |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Type a letter in the note field | 0.90 | 0.002 | 0.088 | 0.24 | 0.57 | 1.50 |
| Type a letter in the filter | **11.18** | 0.002 | 1.82 | 4.84 | 4.28 | 13.05 |
| Edit a visible row | 1.06 | 0.003 | 0.094 | 0.16 | 0.78 | 1.61 |
| Append | 1.11 | 0.004 | 0.099 | 0.26 | 0.71 | 1.60 |
| Remove a visible row | 1.62 | 0.004 | 0.141 | 0.42 | 1.02 | 2.42 |
| Move a visible row | 1.46 | 0.005 | 0.098 | 0.28 | 1.04 | 2.02 |
| Several: edit, append two | 1.17 | 0.004 | 0.106 | 0.25 | 0.79 | 3.08 |
| Both ends: remove first, append | **6.55** | 0.007 | 0.80 | 4.86 | 0.82 | 7.97 |

The columns are medians taken one by one, so a row does not add up exactly.

What stands out:

- **The glue column is the whole difference between the versions.** The
  control spends about 0.1 ms comparing 10,000 keys and 10,000 titles on
  every event. The store version spends that only after two or more list
  changes (Move, Several, Both ends).
- **Typing in the filter is GTK asking about rows and rebuilding row
  widgets.** The 2 ms of glue is the filter's question, asked 1,800 to
  10,000 times per letter. Each answer is a lookup of the row by key and a
  text search. By letter it runs from 8.9 to 13.1 ms.
- **Both ends is the cost of rule 6.** One removal at the front and one
  append at the back leave the first and the last difference 10,000 rows
  apart, so GTK is handed the whole list again and asks the filter about
  every row.

### The readings fixed in PASS.md

1. **Would a person feel it?** The line was a median of 8 ms and a slowest
   event of 16 ms. **Typing in the filter is over it in both versions**
   (median 11.1 and 11.2 ms), as predicted. Its slowest event was 14.7 ms in
   this run and 16.2 ms in an earlier one. Every other workload is inside
   the line at 10,000 rows.
2. **Is tracking writes needed for speed at this size?** **No gap on any
   workload at 10,000 rows.** The largest was 0.21 ms, on Edit, against an
   allowance of 0.5 ms. Two runs of the same version differed by more: the
   store version's Move was 1.81 ms in one full run and 1.33 ms in the next.
   **At 100,000 rows the control is over the allowance on four workloads**,
   by 0.6 to 0.8 ms: the note field, Edit, Append and Remove. Its comparing
   costs 0.6 ms per event there.
3. **The store's share.** At most 0.8 % of the work at 10,000 rows. The
   largest anywhere was 3.7 %, on Remove at 100,000 rows, and that is the
   command searching the list for the selected row. Nothing reached the
   quarter that would have been called out.
4. **What the measuring cost.** With the split switched off, the 10,000-row
   medians moved by between −0.27 and +0.42 ms with no steady sign, which
   is the same size as the run-to-run difference. At 100,000 rows the split
   adds about 2.3 ms to a letter in the filter, because it reads the clock
   twice for each of up to 100,000 questions.

### 100,000 rows

[measured, [evidence/time-100000.txt](evidence/time-100000.txt)]

| Workload | Store: work | Store: glue | Control: work | Control: glue |
| --- | ---: | ---: | ---: | ---: |
| Type a letter in the note field | 0.70 | 0.003 | 1.51 | 0.60 |
| Type a letter in the filter | 22.48 | 8.54 | 21.22 | 7.35 |
| Edit a visible row | 0.86 | 0.003 | 1.70 | 0.65 |
| Append | 1.12 | 0.005 | 1.74 | 0.58 |
| Remove a visible row | 1.64 | 0.090 | 2.32 | 0.62 |
| Move a visible row | 1.74 | 0.32 | 2.08 | 0.57 |
| Several: edit, append two | 1.44 | 0.32 | 1.60 | 0.58 |
| Both ends: remove first, append | **110.6** | 10.1 | **107.5** | 7.3 |

The store version's cost for a single change does not grow with the list.
The control's grows by 0.6 ms. Both are swamped by the two workloads that
GTK makes expensive: a letter in the filter at 22 ms, and Both ends at 110
ms, of which GTK is 99.7 ms.

### Two variants of the store version, 10,000 rows

[measured, [evidence/coarse-10000.txt](evidence/coarse-10000.txt)]

- **The coarse way.** One view reads every title, so the store reruns it
  when any title or the list changes, and it refilters everything. It needs
  no message from the command (row 7 of the table). Edit then costs 2.7 ms
  in place of 0.85, and so does every other change to the list. 0.5 ms of
  that is the store following 10,000 reads.
- **Reads in callbacks left tracked** (row 8 without its workaround). The
  screen stays right. A letter in the filter costs 0.21 ms of store time in
  place of 0.02.

### Starting up

Three runs each [measured, [evidence/extras.txt](evidence/extras.txt)]:
filling 10,000 rows took 1.9 to 2.0 ms in the store and 1.4 to 1.5 ms as
plain data. The first trip to the screen took 7.4 to 7.7 ms in both.

### The 250 ms

A keyboard press of a GTK button took 250.3 to 251.1 ms from key press to
click in four presses, and of four presses 30 ms apart one arrived. It is in
none of the tables above. [measured, [evidence/extras.txt](evidence/extras.txt)]

## Not tested

- **macOS**, or any toolkit but GTK 4.24 on Linux.
- **A mouse.** The hidden desktop has none. The buttons' click path ran only
  through GTK's 250 ms keyboard press, in the screen script.
- **A person looking at it.** Nobody has seen this window on a real screen.
- **A real display.** Time from the end of paint to the screen is unknown.
- **Scrolling by hand**, and so whether a row that GTK ties to a widget
  during a scroll is ever shown stale before its view runs. The End key is
  the only scroll in the script.
- **Input methods, right-to-left and multi-byte text.** All text was ASCII.
- **Memory.** Only the number of live views was counted.
- **More than one list, nested lists, computed values, a view that mounts
  views.** The store has none of these.
- **Running out of memory.** Every failure to allocate stops the program.
- **The critics' defects in the store.** None was fixed. This window is
  written so as not to step on them.
- **A row removed while GTK still shows it for one more frame**, and any
  other timing between frames.
- **The fast build with the guard off** beyond three letters.

## What this costs the application author

With the glue written, the author's side is `state_store.zig`: declare the
state, write commands against handles. It is no longer than the plain
version. The cost sits in the glue, and a framework would have to own every
row of the table above so that the author never sees them. Rule 7 is the one
that reaches the author as written here: the command has to say which row it
edited.

## What would have disproved it

Any step where the screen differs from the oracle with no fix short of
redesigning the store, or needing more than about 30 changed lines in
`store.zig`. Neither happened. Five lines changed.

## Reproduce

```bash
cd research/proofs/018-store-meets-gtk
zig build test --summary all        # 2 tests, no display needed
zig build                           # needs GTK 4 development files
python3 drive.py screens            # needs sway, wtype and grim
python3 drive.py typing
python3 drive.py guard
python3 drive.py hidden
python3 drive.py extras
python3 drive.py time 10000
python3 drive.py time 100000
python3 drive.py coarse 10000
zig build run                       # the store version on your own screen
zig build run -- --plain            # the control
```

## Sign-off

- **Who ran it:** Claude (Fable 5.2), which also wrote the window, the
  oracle and this page. Nobody else has run or reviewed it. No person has
  looked at the window.
- **When:** 2026-12-19, in one working session.
- **Toolchain and platform:** Zig 0.17.1, GTK 4.24.2, Linux 7.3.6 on an AMD
  Ryzen 7 255 laptop, sway 1.12 with no screen attached, wtype for keys,
  Python 3.14 for the driver.
- **What passed:** 2 of 2 tests with no display. All 29 screen steps in
  both versions and both builds, on the final build and on the run before
  it. Both typing checks in both versions. `zig fmt --check` is
  clean.
- **What failed:** the first run, at step 3, for GTK's 250 ms. Then two
  pass lines in both versions for GTK's handling of the keyboard and of
  undo, until the shared glue changed. Typing in the filter fails the
  8 ms line in both versions. With the guard off the checked build stops.
  With the glue's message off a hidden row that should appear does not.
  All are kept as switches: `--no-guard`, `--undo`, `--no-announce`,
  `--coarse`, `--tracked-callbacks`.
- **Timing runs:** two full runs of every workload. The tables are the
  second, made with the final build. The first, made before the
  `--tracked-callbacks` switch was added, is in
  [evidence/first-timing-run](evidence/first-timing-run).
- **Limits of the evidence:** one machine, one GTK version, one script, no
  mouse, no screen, no Mac, no human eyes, ASCII text only, and an oracle
  written by the author of the code under test.
