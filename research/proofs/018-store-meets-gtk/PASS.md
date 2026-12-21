# 018 · the store meets a real window · question and pass lines

Written on 2026-12-19 by Claude (Fable 5.2), before any program in this
folder had been run. The pass lines and the window's rules below are not to
be reworded after the first run. Anything learned later goes in a dated note
at the end.

## Question

Can the [016 handle store](../016-handles/README.md) drive a real GTK 4
window, with a text field, buttons and a list of 10,000 rows of which only
the visible ones have widgets? Which of the store's rules get in the way, and
what does a person wait for between a key press and the frame that shows its
result?

## Words

- **Store**: `store.zig` from proof 016, copied into this folder. It holds
  the state and notices each write made through a handle.
- **Handle**: a small value that names one piece of state in the store.
  Reading and writing go through it.
- **View**: a function the store reruns when something it read has changed.
  In 016 a view returned a number. Here a view writes to a GTK widget.
- **Glue**: the Zig code in this folder that sits between the store and GTK.
- **Live row**: a row that has a view mounted in the store right now.
- **Row widget**: the GTK objects that draw one row. GTK makes them only for
  rows in or near the visible part of the list.
- **Frame**: one redraw of the window.
- **Hidden desktop**: a `sway` compositor with no screen attached. The window
  runs in it and gets real key presses from `wtype`. It has no mouse, so
  buttons are pressed with Alt and a letter.
- **Oracle**: a second, separate model of the window, in Python, that never
  sees the program's state. It works out what the screen should say after
  each step.
- **Control**: the same window with no store. The state is plain Zig data
  and after every event one function compares it with what GTK was last told
  and refreshes every row widget.

## The window

Both the program and the oracle are built from these rules.

- **Rows.** The list starts with N rows (10,000 unless a run says
  otherwise) with ids 0 to N−1, in that order. The title of the row with id
  `i` is the `i mod 10`-th of *red, green, blue, amber, violet, grey, pale,
  dark, bright, quiet*, a space, the `i mod 11`-th of *pear, plum, apple,
  cherry, quince, fig, lemon, melon, peach, olive, grape*, a space, and `i`
  in decimal. Ids are never reused.
- **Note field.** A text field tied both ways to a string called the note.
  A run started with `--upper` stores the note in upper case, so the field
  must then show upper case too.
- **Echo line.** Reads `Note: "<note>" (<n> characters)`.
- **Filter field.** A text field tied both ways to the filter text. A row
  is shown when its title contains the filter text, ignoring the case of
  ASCII letters. An empty filter shows every row.
- **Selection.** At most one row is selected, by id. None is at the start.
  The selected row is highlighted when it is shown. A selected row that the
  filter hides stays selected, and the highlight comes back when it is shown
  again. Arrow keys in the list select rows, as in any GTK list.
- **Status line.** Reads `<shown> of <total> rows shown · selected: <id>
  "<title>"`, or ends `· selected: nothing`.
- **Select next.** Selects the next shown row after the selected one. With
  nothing selected, or with the selected row hidden, it selects the first
  shown row. On the last shown row, or with no row shown, nothing changes.
- **Edit.** The selected row's title becomes its text up to the first
  ` (`, followed by ` (edit <k>)`, where `k` counts the edits made in this
  run from 1. With nothing selected, nothing happens and `k` does not move.
  A selected row that is hidden is still edited.
- **Append.** Adds one row at the end with the next unused id.
- **Remove.** Removes the selected row. The selection moves to the nearest
  shown row after it in the list, or else the nearest shown row before it,
  or else to nothing. With nothing selected, nothing happens.
- **Move.** Moves the selected row three places later in the whole list,
  or to the end if fewer than three rows follow it. It stays selected.
- **Several.** In one event: Edit, then Append twice.
- **Both ends.** In one event: remove the first row of the whole list (if
  it was the selected one, the selection moves by Remove's rule), then
  Append once.

## Pass lines

### A. The screen is exactly right

The script: start; type `abc` in the note field; Select next three times;
Edit; Append; Move; Remove; Several; Both ends; type `pear` in the filter;
Edit (the selected row is now hidden); replace the filter with `edit`;
Remove; clear the filter; type `9999` in the filter; Select next; Move;
Append; Edit; clear the filter; put the keyboard in the list and press Down
three times; press End; Remove.

After every step the program writes down what GTK holds, read from the
widgets and GTK's list objects and not from the store. The oracle works out
the same things from the rules above. The run **fails** on any difference in:

1. the whole text of the note field and where its cursor is;
2. the whole echo line;
3. the whole text of the filter field;
4. the whole status line, with both counts;
5. the ids of all rows in GTK's list, in order, every one of them;
6. the ids of all rows that pass the filter, in order, every one of them;
7. for every row widget GTK has on screen: the id it shows, the title it
   shows, and whether it is highlighted, against the oracle's row at that
   position. Exactly one row is highlighted when the selected row is shown,
   and none otherwise;
8. the rows on screen are consecutive positions and they cover the visible
   part of the list, or all shown rows when those are fewer.

Also failing the run: a crash, a failed assertion in the checked build, a
GTK warning on the error output, or the store counting any refused use of a
handle to a removed row.

For the store version, at every step the number of live rows must equal the
number of row widgets GTK has tied to a row at that moment, and must stay
under 400. (GTK kept 205 row widgets for about 24 visible rows in proof 017.)

Two steps predict GTK's own keyboard behaviour: that Down pressed `n` times
in a list with nothing selected selects the row at position `n`, and that
End selects the last row. If GTK does otherwise, that is recorded as a
surprise in a dated note and the expected row is corrected there. Which keys
reach a control is mechanics and may change. What each step does, and what
the screen must then say, may not.

### B. Typing with real keys

1. Started with `--upper`: type `red pear` in the note field, press Left
   four times, type `x`. The field must read `RED XPEAR` with the cursor
   after the fifth character. The echo line must agree.
2. Type `the quick brown fox jumps over the lazy dog` in the note field at
   one key every 25 ms. Field and echo line must hold exactly those letters.

Both must hold for the store version and for the control.

### C. Time, as a person would feel it

Measured inside the program from the moment a key press reaches it to the
end of the paint of the next frame. The time between the program finishing
its own reaction and the display asking for the next frame is reported
separately as **waiting**, because it depends on the display and not on this
code. The rest is **work**. Work is split into store, glue and GTK.

Workloads, each at 10,000 rows with only visible rows live, at least 20
events each: typing in the note field, typing in the filter (the four
letters of `pear` and four Backspaces, repeated), Edit on a visible row,
Append, Remove, Move, Several, Both ends.

Readings fixed in advance:

1. **Would a person feel it?** A workload passes when its median work is at
   most 8 ms and its slowest event at most 16 ms. One frame at 60 per second
   is 16.7 ms. I expect typing in the filter to fail this in both versions,
   because proof 017 measured 16 to 17 ms for it with no store.
2. **Is tracking writes needed at this size?** For each workload compare the
   median work of the store version and the control. If the control is
   within 0.5 ms or 20 %, whichever is larger, on every workload, the
   reading is: *this proof found no speed reason to track writes at 10,000
   rows with only visible rows live*. If the control is slower than that
   anywhere, the reading names the workload and the size of the gap. If
   time allows, repeat at 100,000 rows.
3. **The store's share.** Reported as measured. A share above a quarter of
   the work on any workload gets called out.
4. Timing adds clock reads around each switch between store, glue and GTK.
   The same workloads are run once with the split switched off, and the
   difference in total is reported as what the measuring cost.

Not measurable here: the time from the end of paint to light leaving a
screen. The hidden desktop has no screen.

### D. The main result: which rules got in the way

This is a list and not a pass line. Each entry says which rule of the store
forced it, where it bit, what the glue or the copied `store.zig` now does
instead, and whether `store.zig` changed. The copy is compared line by line
with 016's and the difference is kept in the evidence folder.

The answer to the question is **no, not as it stands** if any pass line
under A or B cannot be met without changing more than about 30 lines of
`store.zig`.

Predictions, written before running, so they can be wrong:

1. The store refuses text outside the list at compile time. The note and
   the filter text are that. Expect a change to `store.zig`.
2. Writing while a view runs is forbidden. GTK reports "changed" from inside
   the view's own write to a field. Expect a guard in the glue.
3. Removing a view while a view runs is forbidden. GTK takes rows off the
   screen from inside the filter view's call. Expect the glue to put those
   removals off until the views have finished.
4. A view is given one number and returns one. A row view needs its widget.
   Expect the glue to use the lower-level mount that takes a pointer.
5. The store's own list helper mounts views for every row. Expect it to go
   unused, with rows mounted when GTK asks for a row widget.
6. The store remembers only the latest change to the list. Expect two
   changes in one event to end in one large replacement in GTK.
7. A row with no widget has no reader. Expect that an edit to a hidden row
   is not noticed by the filter unless the glue says so itself.
8. A read made in a GTK callback while a view runs is counted as that
   view's read. Expect the filter view to end up subscribed to rows it
   never meant to read, unless the glue reads around the tracking.
9. The count of shown rows comes back from GTK while a view runs. Expect a
   second round of views to show it.
10. The store has no single "move". Expect three swaps.
11. I expect the `has` defect and the stale-read defect from the critics'
    review **not** to bite here, because the glue keeps keys and not
    handles, and never asks `has` from inside a view.

## Not attempted

No macOS. No mouse. No input method or right-to-left text. No memory
measurement beyond counting live views. No design for a renderer interface
or a template language: the glue here is written by hand and is disposable.

## Notes added on 2026-12-19, after the first runs

Nothing above this heading was changed. The README has the results.

1. **The first run failed pass line A in both versions, at step 3.** Three
   presses of Select next gave one. GTK holds a keyboard press of a button
   for 250 ms before it reports the click, and drops any press made in that
   time. Measured: 250.2 to 250.5 ms from key press to click. The script now
   leaves 330 ms between presses of a real button. For the timing under C,
   each command also has a function key (F2 to F8) that runs it at once.
   So under C, "a key press" for a command means a function key, and the
   250 ms that a keyboard press of a button costs is not in those numbers.
2. **The arrow-key prediction was not the case the script tests.** The
   sentence predicts a list "with nothing selected". At that step row 9999
   is selected. GTK put the keyboard on the selected row, and Down three
   times moved the selection three shown rows further, stopping at the last
   row. The expected row is now "three shown rows after the selected one,
   or the last". What GTK does with nothing selected was not tested. End
   selected the last row, as predicted.
3. **Two GTK behaviours failed A and B in both versions until the shared
   glue changed.** When the row holding the keyboard was removed, GTK moved
   the keyboard to the note field and selected its text (line A.1, the
   cursor). And with the note stored in upper case, GTK printed two warnings
   for every rewrite of the field (line B, a warning on the error output).
   The glue now takes the keyboard off the list before rows leave it and
   gives it back afterwards, and it switches off GTK's own undo in the two
   fields.
4. **Three mistakes were mine, in the checking and not in the program.**
   A hand-worked title in `tests.zig` said `red plum 10`; the rule gives
   `red grape 10`. The check for "on screen" counted about 180 row widgets
   that GTK keeps parked out of view, 4 pixels high. And a step I added
   expected a letter typed after Alt+N to be appended to the note; GTK
   selects a field's whole text when the keyboard enters it, so the letter
   replaces it.
5. **Six steps were added after the script's 23**, because the script never
   changes a row's filter answer while the filter text stays the same, and
   its Down step stops at the last row: Up three times; back to the note
   field and type `d`; type `edit` in the filter; Edit (the hidden selected
   row must appear); add ` 5` to the filter; Edit (the shown row must
   disappear).
