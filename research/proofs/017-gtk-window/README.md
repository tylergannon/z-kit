# Q018a · What does it take to drive real GTK 4 widgets from Zig?

**Demonstrated on Linux, with a list of things a framework would have to
handle itself.** One plain window runs here: a text field bound both ways to
a Zig string, a 10,000-row list filtered by that field, and buttons that
edit, append and reorder. It is written in Zig 0.17.1 against GTK's C
functions. There is no framework, no template compiler and no reactive store.

This is the Linux half of [Q018](../../README.md#open-questions). The macOS
half was not attempted. There is no Mac here.

How to read the labels: **[measured]** means it was run on this machine
during this spike, and the output is in [evidence](evidence). **[read]** means
it was read in a header or in source and not run. **[unchecked]** means it is
a belief from memory or from reasoning.

## The risks, biggest first

1. **Every piece of state the user can touch has two owners, and GTK changes
   its copy by itself.** The Zig program holds the text, the order of the
   rows and which item is selected. GTK holds its own copy of each, plus
   things the program never asked for: where the cursor is, how far the list
   is scrolled, and which widget has the keyboard. GTK changed five of these
   on its own during the tests: the text, the cursor, the selection, the
   scroll position and the keyboard focus. It changed the selection without
   sending the signal meant for that. Text and selection were handled here.
   Scroll position and keyboard focus were only observed. [measured]

2. **How a change is described decides what the user sees, and the natural
   description is the bad one.** Moving a row as "remove it, then insert it"
   moved the highlight to a different row, and threw the keyboard out of the
   list into the text field. The same move described as one replacement kept
   both. A framework that compares an old list with a new one will produce
   remove-then-insert unless it is built not to. [measured, with real keys]

3. **Two of four ways to write text into the field scramble what the user
   types.** Typing "red pear" came out as "RAE PDER". Only the ways that put
   the cursor back themselves survived. The code-only probe did not catch
   this. Real keystrokes did. [measured]

4. **GTK calls the program back before the program's own call has
   returned.** This happened with 11 of the 13 GTK functions the window
   uses to change something. It includes GTK asking for row widgets to be
   built in the middle of a list change. A reactive core that cannot be entered while it is already
   running would break here. The critics showed that 016's store cannot.
   [measured for GTK; the link to 016 is unchecked, since no store was
   connected]

5. **Typing one letter into the filter costs about a whole frame.** About
   10 ms inside GTK's filter call and 6 to 7 ms more to draw, against the
   16.7 ms a 60-per-second display allows. GTK discards and rebuilds about
   190 row widgets each time, which at 13 µs each is about a quarter of the
   10 ms. Zig's own matching is under 0.1 ms. Where the rest goes inside GTK
   was not broken down. [measured]

6. **Nothing checks the calls into GTK.** The window needs 44 pointer casts
   and 23 handler functions, and a wrong cast or a handler with the wrong
   parameters would compile. None went wrong here. [measured count; the
   failure itself was not provoked]

## Words used

- **Widget**: one thing on screen that GTK owns, such as a button, a label
  or the text field.
- **Signal** and **callback**: GTK's way of telling the program something
  happened. The program hands GTK a function, and GTK calls it. "Called
  back" means GTK ran one of the program's functions.
- **Cursor** and **other end**: in the text field, the cursor is the blinking
  position. When text is selected, the selection runs from the cursor to the
  other end.
- **List model**: GTK's record of what is in a list and in what order. The
  list widget reads it. It holds GTK objects, not Zig data.
- **Stand-in**: the small GTK object this program makes for each Zig item,
  because the list model cannot hold a Zig item directly.
- **Splice**: one call that replaces a run of rows in the model with another
  run. A move, an append and a full reorder can each be one splice.
- **Row widget**: the widgets that draw one visible row. GTK makes them only
  for rows near the visible area. **Setup** makes one, **bind** points it at
  an item, **unbind** takes it off, **teardown** discards it.
- **Guard**: a flag the program sets while it is the one writing to a widget,
  so it can ignore the callbacks its own write causes.
- **Frame**: one redraw of the window. A 60-per-second display leaves
  16.7 ms for each.

## What was built

| File | What it is | Lines | Lines of code |
| --- | --- | ---: | ---: |
| [main.zig](main.zig) | The window | 819 | 658 |
| [logic.zig](logic.zig) | Matching, and the smallest edit between two texts. No GTK | 133 | 49, and 50 of tests |
| [trace.zig](trace.zig) | Records each callback and what the program was calling at the time | 145 | 110 |
| [probe.zig](probe.zig) | Drives the window from code and prints what GTK did | 571 | 496 |
| [models_test.zig](models_test.zig) | GTK's list and selection, tested with no display | 140 | 114 |
| [build.zig](build.zig) | The build | 71 | 57 |
| [drive.py](drive.py) | Sends real keystrokes to the window on a hidden desktop | 210 | Python |

"Lines of code" leaves out blank lines and comment lines. About 70 of
main.zig's lines exist only to record callbacks. So the window itself is
about **590 lines of Zig**, plus 49 of helpers. [measured]

The window, as drawn by GTK on this machine:

![The window before a move](evidence/move-0-before.png)

## 1. The text field

The Zig string is the truth. Typing copies the field's text into it. When
code changes the string, the program writes it to the field. Four ways of
writing were tried.

| Way | What it does |
| --- | --- |
| naive | Replace the whole text with `gtk_editable_set_text` |
| restore | The same, then put the cursor and selection back at the numbers they had |
| diff | Remove and insert only the part that differs, and leave the cursor to GTK |
| follow | The same as diff, then put the cursor and selection where the edit moved the text they were in. **The window uses this** |

All four use the guard, and all four skip the write when the field already
shows the string.

**Real keys, with Zig upper-casing every change.** The script types
"red pear", presses Left four times, and types "x". A correct field reads
"RED XPEAR" with the cursor at 5. [measured]

| Way | Field after "red pear" | Field at the end | Correct |
| --- | --- | --- | --- |
| naive | `RAE PDER` | `XRAE PDER` | No |
| restore | `RED PEAR` | `RED XPEAR`, cursor 5 | Yes |
| diff | ` RAEPDER` | `X RAEPDER` | No |
| follow | `RED PEAR` | `RED XPEAR`, cursor 5 | Yes |

**Real keys, while a timer upper-cases the string from code every 40 ms.**
The script types "the quick brown fox jumps over the lazy dog", one key
every 25 ms. [measured]

| Way | Field at the end | Correct |
| --- | --- | --- |
| naive | `G DOZYALE HTR E OVSMPUJX O FNWRO BCKIU QETH` | No |
| restore | `THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG` | Yes |
| diff | `   X  R E  OGDZYALHTEOVSMPUJOFNWROBCKIUQETH` | No |
| follow | `THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG` | Yes |

No keystroke was dropped in any run. The failing ways lost none of the
letters. They put them in the wrong place, and the exact order differs from
run to run.

**Code changes the text while some of it is selected.** The field holds
"red pear" with "pe" selected, cursor at 4 and other end at 6. [measured]

| Change made by code | naive | restore | diff | follow | Where the selected text went |
| --- | --- | --- | --- | --- | --- |
| "dark " added in front | 0, 0 | 4, 6 | 9, 11 | 9, 11 | 9, 11 |
| " tree" added at the end | 0, 0 | 4, 6 | 4, 6 | 4, 6 | 4, 6 |
| "ear" replaced by "lum" | 0, 0 | 4, 6 | 4, 5 | 4, 8 | part of it is gone |

So **restore** is right only when the change is after the cursor. **diff**
is right unless the change touches the cursor's own position, which typing
always does. **follow** was right in every case tried.

The program did not loop. The deepest nesting of calls and callbacks in the
whole run was 4. [measured]

## 2. The list

GTK's list view shows a list model. Here the chain is a store holding one
stand-in per item, then GTK's filter, then GTK's single selection, then the
view.

- **10,000 items, 205 row widgets.** The list area shows about 24 rows.
  GTK made 205. [measured]
- **Filtering works live.** "pear" leaves 910 rows, "pear 1" leaves 101.
  [measured]
- **Keeping the same item selected across a move** works when the move is
  one splice, and needs repair when it is not. See the table.

**The same move, described two ways, with real keys.** The fifth row is
selected with the arrow keys, so the keyboard is in the list. A button's
shortcut then moves that item down three places. [measured]

| What the user sees | One splice | Remove, then insert | Remove, then insert, and the program selects the item again |
| --- | --- | --- | --- |
| Highlight | Stays on the item | Jumps to the next item | Back on the item |
| Keyboard | Stays on the item's row | **Leaves the list and lands in the text field** | The same: in the text field |
| Next press of Down | Selects the row below the item's new place | Moves the keyboard to the checkbox. The list does not react | The same |
| The list's position | Slides up three rows, so the moved row stays where it was on screen | Stays put. In the code-driven run, where the list was already scrolled, it moved up one row | Stays put |
| GTK's "selection-changed" signal | Not sent, and not needed | **Not sent**, though GTK changed the selection | Sent once, by the repair |
| Row widgets | None rebuilt or re-pointed | One re-pointed. When the move was repeated, one was also discarded and one made | The same |
| Time for the call | 85 to 131 µs | 343 to 788 µs | 401 to 452 µs |

One splice, and then remove-then-insert with no repair:

![After one splice](evidence/move-1-one-splice.png)
![After remove then insert](evidence/move-2-remove-insert.png)

In the second picture the status line, which reads the Zig state, says item
4 is selected. GTK highlights item 5.

GTK follows the *object*, not what it holds. One splice that puts new
objects in for the same data loses the selection as well. With GTK's
automatic selection switched off, the remove leaves nothing selected. Both
are pinned by tests that need no display. [measured]

## 3. Edit one row, append two

- **Edit.** The program changes the Zig title. If a row widget is showing
  the item, the program writes to its label directly. GTK made no callback,
  and the next frame took under 1 ms. If no row widget is showing it,
  nothing is done, and GTK reads the new title when the row scrolls in.
  [measured]
- **Append two rows in one event.** As one splice, GTK announced one change.
  As two appends, it announced two. Neither built a row widget, because the
  new rows were off screen. 0.2 to 0.3 ms either way. [measured]
- With the list scrolled to the bottom, the two new rows arrive below the
  visible area. The list ends 44 pixels short of the bottom. It does not
  follow. [measured]

## Every place GTK called back while the program was updating it

Each row is a call the program made into GTK. The second column is what GTK
called in the program *before that call returned*. [measured, from
[evidence/probe.txt](evidence/probe.txt)]

| The program called | GTK called back, before returning |
| --- | --- |
| `gtk_editable_set_text` | "changed" **twice**: first with empty text, then with the new text. The cursor notice, twice |
| `gtk_editable_delete_text` | "changed" once, with a half-way text the program never asked for, such as "red p". The cursor notice |
| `gtk_editable_insert_text` | "changed" once. The cursor notice twice, when the text went in before the cursor |
| `gtk_editable_select_region` | The cursor notice, twice |
| A write made from inside a "changed" handler | "changed" again for the delete, and again for the insert, nested inside the first |
| `gtk_filter_changed` | The filter's question once per row, 10,000 times. "items-changed" once. Setup, bind, unbind and teardown of 91 to 195 row widgets. The selected item changing |
| `g_list_store_splice`, a move | The filter's question for 4 rows. "items-changed" once |
| `g_list_store_splice`, all 10,000 rows | The filter's question 10,000 times. "items-changed" once. Unbind and bind of 184 row widgets |
| `g_list_store_splice`, two rows appended | The filter's question twice. "items-changed" once. Unbind and bind of 2 row widgets when scrolled to the bottom |
| `g_list_store_append`, twice | The filter's question twice. "items-changed" twice |
| `g_list_store_remove` | "items-changed" once. The selected item changing. In one run, setup, bind, unbind and teardown of a row widget |
| `g_list_store_insert` | The filter's question once. "items-changed" once. Unbind and bind of one row widget |
| `g_list_model_items_changed`, one row replaced by itself | The filter's question once. "items-changed" once. Setup and bind, when the row newly passes the filter |
| `gtk_single_selection_set_selected` | "selection-changed", and the selected item changing |
| `gtk_label_set_text` | Nothing |
| `gtk_adjustment_set_value`, to scroll | Nothing during the call. Unbind and bind of 205 row widgets in the next frame |

Calls that came later, from GTK's own loop and not inside a call: when the
window first appears, the filter's question 10,000 times, then setup and
bind of 205 row widgets.

## Surprises

Building:

1. **`@cImport` is gone in Zig 0.17.1.** The compiler says "invalid builtin
   function". C headers are turned into Zig by a build step instead. It
   produced 98,954 lines of Zig from `gtk.h`, with 594 macros it could not
   translate. None of those were needed. [measured]
2. **Zig's build system refuses GTK's own build settings.** GTK's
   `pkg-config` output contains `-mfpmath=sse`, and Zig stops with "unknown
   flag". `build.zig` runs `pkg-config` itself and reads the output. [measured]
3. **Casts need two steps and are never checked.** Zig treats a C type it
   cannot see inside as having no alignment, so a cast from one to a type
   with fields needs `@ptrCast` and `@alignCast` together. [measured]

Text:

4. **Replacing the text announces an empty field first.** "changed" fires
   twice, and the first time the field is empty. A program that believes it
   sets its own string to empty for a moment. With the guard off, one
   programmatic change ran the 10,000-row filter three times, 29,909
   questions in all, and built 387 row widgets. [measured]
5. **Replacing the text puts the cursor at 0 and drops the selection.**
   [measured]
6. **Even a careful edit shows a half-way text.** Remove-then-insert fires
   "changed" in between. [measured]
7. **Text that code inserts exactly at the cursor goes in after the
   cursor.** A typed letter moves the cursor before "changed" fires. So a
   handler that rewrites the letter just typed leaves the cursor in front of
   it. This is what scrambles typing under "diff". [measured; the reason is
   inferred from the results, GTK's source was not read]
8. **The cursor cannot be put at the right-hand end of a selection.**
   `gtk_editable_select_region(4, 6)` and `(6, 4)` both leave the cursor at
   4. A user who selected rightwards gets the cursor moved to the left end
   after any programmatic write. [measured] A way round it was not looked for.
9. **GTK counts positions in characters, and Zig slices count bytes.** The
   helper converts, and is tested on accented letters. No accented letter
   was typed into the live field. [measured for the helper only]
10. **GTK alters what it is given.** With a length limit of 8 on the field,
    writing "dark red plum" leaves the field showing "dark red". With the
    guard on, the Zig string and the field then disagree for good. With the
    guard off, GTK's shorter text overwrites the Zig string. Neither is
    right without a rule for it. [measured]

List:

11. **The list cannot hold Zig data.** It holds GTK objects, so each of the
    10,000 items needs a stand-in. Making them took 1.7 ms. The memory was
    not measured. [measured]
12. **The order of the rows lives twice**, in the Zig array and in GTK's
    store. Every reorder has to be done to both in the same way. [measured,
    it is how the code had to be written]
13. **GTK changes the selection without sending "selection-changed".** When
    the selected row is removed or filtered out, GTK picks another. Only a
    lower-level notice fires. [measured, also with no display]
14. **Row widgets are not reused when the filter changes.** They are reused
    when scrolling: 205 unbinds and 205 binds, nothing built. A filter
    change discards and rebuilds them, 186 for one keystroke. Across the
    probe run GTK made 14,119 row widgets and discarded 13,914, for a window
    that holds 205. [measured]
15. **Row widgets are built inside the program's own call**, not later when
    the frame is drawn. [measured]
16. **The list moves by itself.** After typing a filter and clearing it, the
    list had moved from 22 to 242 pixels down, around the item GTK had moved
    the highlight to. After a reverse of all rows, GTK scrolled from 22,000 to 197,978 so
    that the item at the top stayed at the top. During the call the list
    still showed the old offset. The move came a frame later. [measured]
17. **A scroll request made in the same event as a full splice was
    overridden.** The program asked for the top and the list ended at the
    bottom. Asking again after a frame worked. [measured; the cause was not
    investigated]
18. **The filter remembers its answer for each row, and has no call for
    "this row's data changed".** A row edited so that it should now pass
    stayed hidden. Announcing the row as replaced by itself made the filter
    ask again. [measured]
19. **Announcing a row as replaced by itself does not redraw it.** GTK sees
    the same object and keeps the row widget as it is. The label still read
    "(edit 1)" when Zig held "(edit 2)". So the filter and the label need
    two different calls. [measured]
20. **Removing an object from the store drops the store's hold on it.** A
    program with no hold of its own would then insert a dead pointer.
    This program keeps one. [measured as a reference count, 2 to 1; the
    crash was not provoked]
21. **Tab does not leave the list.** The first version of the key script
    assumed it did, and its presses moved between rows. [unchecked: inferred
    from that script failing, not tested directly]

Tools, not GTK:

22. `wtype` lost the first key of each run until a 300 ms pause was added.
    Without the pause this looked exactly like a dropped keystroke.
    [measured]
23. **Zig 0.17.1 remembers what the build script found.** With `pkg-config`
    taken off the path, `zig build test` still used GTK's old settings. A
    clean copy of the folder fell back to the nine pure-Zig tests, as
    `build.zig` intends. So a build script that asks the system a question
    is not asked again when the answer changes. [measured; what clears the
    memory was not looked up]

Three more, found afterwards by [proof 018](../018-store-meets-gtk/README.md),
which reran this window's ideas with a stricter check:

24. **Correction: the key script here never looked for GTK's warnings, and
    there were some.** When the program rewrites the field while the user's
    own edit is still open, GTK prints `Cannot begin irreversible action
    while in user action`, and the same for `end`. Typing `red pear` into
    this window with `--upper` gives 28 of them. The text and the cursor
    still come out right. They stop when the field's own undo is switched
    off. [measured in 018, on this window's program]
25. **A keyboard press of a button is held for 250 ms before GTK reports the
    click, and presses made in that time are dropped.** This window's
    buttons were only ever pressed once at a time, so it did not show.
    [measured in 018]
26. **When the row that has the keyboard is removed, GTK gives the keyboard
    to the first text field and selects all of its text.** The next letter
    typed replaces the field. The table of moves above saw the keyboard
    land in the field and did not see the selection. [measured in 018]

## How long things take

Called from Zig, in the same process. Median of seven rounds, and the range
is across runs of the probe. Zig 0.17.1 safe build, GTK 4.24.2 with its
Vulkan renderer, AMD Ryzen 7 255 laptop. [measured]

| Operation | Time |
| --- | ---: |
| Any call into GTK: asking whether a widget is visible | 4 ns |
| Make and free one stand-in object | 115 to 118 ns |
| Make and free one label | 5.0 to 5.2 µs |
| **Make one row widget** as this window builds it: a box and two labels | **13.0 to 14.5 µs**, and 21.5 µs in one run |
| Make a label and add it to a box that is not on screen | 5.7 to 6.1 µs |
| Point a row widget at an item: two label texts | 0.9 µs |
| **Set a new text on a label**, on screen or off | **0.27 to 0.32 µs** |
| Set the text a label already has | 34 to 50 ns |
| Decide in Zig whether one row matches | 7 to 9 ns |
| Write a changed text into the field | 10 to 60 µs |

The same two operations through Python, with the critics'
[script](../../reviews/016-critics/tests/opus/gtk_probe.py) rerun here
today: 8.9 µs to
make a label and add it to a box, 0.72 µs to set a label's text, and 223 ns
for a call that does nothing. So Python added about half again to a label
and about 0.2 µs to every call. The cost of a widget is GTK's own. [measured]

Whole frames, median of 60, from the start of the frame to the end of its
drawing. [measured]

| Frame | Time |
| --- | ---: |
| Nothing changed, redraw asked for | 0.18 to 0.25 ms |
| One visible row's label changed | 0.36 to 0.48 ms |
| The status line changed | 0.24 to 0.31 ms |
| The filter changed between "pear" and "plum", filter work included | 16.1 to 17.1 ms |

Larger operations, time until the call returned. [measured]

| Operation | Time |
| --- | ---: |
| Build the window, 10,000 items included | 9.6 to 12.8 ms |
| Filter to "pear": 10,000 questions, 186 row widgets rebuilt | 9.3 to 11.4 ms |
| Narrow to "pear 1", telling GTK it is narrower: 910 questions | 1.7 to 3.1 ms |
| The same without telling it: 10,000 questions | 2.4 to 3.1 ms |
| Reverse all 10,000 rows in one splice | 8.0 to 9.1 ms |
| Append two rows | 0.19 to 0.29 ms |

## What a renderer interface would need, for this window to be written once

This is drawn from what the window had to do. Nothing here was built.

1. **A text-field operation, not a "set attribute".** The backend has to
   compare old and new text, write only the difference, and move the cursor
   and selection with the text. It has to hide GTK's in-between "changed"
   signals, and report a change upward only when the user made it.
2. **A list that asks for rows, not one that is handed them.** GTK decides
   which rows exist and asks the program to build or fill one. This is the
   reverse of a template's each block, which creates a row per item. The
   interface needs "here is how to build a row" and "here is how to fill
   one", and has to accept those calls in the middle of its own list update.
3. **A stable token per item that the backend owns.** GTK follows the
   object. Recreate the object and the selection, the keyboard position and
   the scroll anchor are lost.
4. **List changes described as intent**: move, replace a range, this row's
   data changed. The backend picks how to say it to the toolkit. If the
   framework hands over removes and inserts, the user loses the selection
   and the keyboard. Several changes in one event must be gathered into one
   description.
5. **Selection, scroll position and keyboard focus as state with two
   owners**, each with a way to tell a user's change from the toolkit's own
   reaction, and a rule for who wins.
6. **A way for the toolkit to answer back.** GTK shortened the text it was
   given. A write has to be able to report what the widget now shows.
7. **A decision about who filters.** Here GTK's filter did, and it needed
   telling about every edit that could change an answer. If the framework
   filtered and sent a splice, there would be one owner fewer. That was not
   tried.
8. **Permission for callbacks to arrive during a call.** With GTK they
   always do. The core has to queue them or be safe to enter twice.

A plain call into GTK costs 4 ns. On GTK, gathering operations into a buffer
would not save time that can be measured. Other reasons to gather them were
not looked at.

Svelte's custom renderer, the anchor named in the
[session record](../../sessions/2026-12-19-from-013-to-handles.md#66-the-anchor-sveltes-custom-renderers),
creates, inserts and removes nodes one at a time. Items 1 to 6 are not
expressible that way.

## What was not tried

- **macOS, and anything through the Objective-C runtime.** No Mac.
- **The owner's own desktop.** Every run was on this machine, on a hidden
  sway desktop that uses the real graphics card. No window was opened on the
  Hyprland session, so nobody has looked at it with their own eyes.
  `zig build run` does that.
- **The mouse.** The hidden desktop had no virtual mouse. Rows were chosen
  with arrow keys and buttons pressed by keyboard shortcut. Clicking and
  dragging to select text were not tested.
- **Input methods** for Chinese, Japanese and Korean, dead keys, the emoji
  picker, right-to-left text, paste, and undo. GTK's field has undo, and
  programmatic edits made during the user's own edit make it warn (see
  surprise 24).
- **Accented or other multi-byte text in the live field.**
- **A list model written in Zig.** It would remove the stand-ins and the
  second copy of the order. It is the most useful next step for the list.
- **The framework doing the filtering** and sending splices.
- **Sorting, sections, trees, columns, rows of different heights, multiple
  selection, 100,000 rows or more.**
- **GTK's own way of doing this**: property bindings, expressions, and UI
  description files.
- **Blocking the signal** instead of using a flag as the guard.
- **Memory.** Nothing was measured, and the program frees nothing when it
  closes. Only the pure-Zig tests run under the leak-checking allocator.
- **Threads.** Everything runs on GTK's one thread.
- **Other GTK versions, the X11 backend, the other renderers.**
- **Hot reload with live widgets.**
- **Any connection to the [handle store](../016-handles/README.md).** By
  design.

## Does the same look feasible on macOS? An untested opinion

**Probably yes for this window, at more lines and with less help from the
compiler. Nothing below was run.** [unchecked throughout]

- Zig can call Objective-C through its C runtime. The critics record that a
  Zig library for this exists and that its own authors call its coverage
  incomplete.
- There would be no header translation. Every method name would be a string
  looked up at run time, and nothing would check it. That is a step down
  from GTK, where at least the function names and argument counts are
  checked.
- Every callback needs a class built at run time: one for button presses,
  one as the text field's delegate, one as the table's data source and
  delegate. GTK needed only a function pointer.
- Memory is counted by hand, as here, with the addition of autorelease
  pools.
- I expect the same three problems to exist in different shapes. A table
  view creates only visible rows and asks for them by index, so risk 4 and
  surprise 15 should carry over. I believe it has a single "move row" call,
  which would make the good description of a move the easy one. I believe
  it tracks selection by position and not by object, so a full reload would
  lose it. I believe a text field being edited keeps its cursor in a shared
  editor object, and that setting the text from code does not fire the
  change notice the way GTK does. Each of these is from memory.
- What cannot be judged from here: input methods, the field editor, and
  whether an app built this way can be signed and packaged without Xcode.

The honest summary is that GTK took one session and produced 23 surprises.
I would expect macOS to take longer and produce a different set.

## What this costs the application author

Nothing was built for an author. This is the toolkit layer a framework would
have to write once. The narrowest thing shown is one text field, one flat
list with one selection, and one label per row, on one GTK version.

## What would have disproved it

Typed letters lost or reordered under every way of writing the field. A
selection that could not be kept across a reorder. A cost per call from Zig
large enough to matter. The first happened for two ways of four. The others
did not happen.

## Reproduce

Zig 0.17.1 and the GTK 4 development files. The last command also needs
`sway`, `wtype` and `grim`.

```sh
cd research/proofs/017-gtk-window
zig build test --summary all    # 9 helper tests, 6 GTK list tests, no display needed
                                # without GTK installed, only the 9 run
zig build run                   # open the window
zig build probe                 # drive it from code and print what GTK did
zig build && python3 drive.py   # real keystrokes on a hidden desktop
```

`zig build run -- --strategy=naive --upper` opens the window with one of the
failing ways of writing the field, to see the typing scramble. The other
switches are `--strategy=restore`, `diff` or `follow`, `--no-guard`,
`--no-repair`, `--code-set-ms=40` and `--rows=N`.

## Sign-off

- **Who ran it:** Claude (Fable 5.2), which also wrote it. Nobody else has
  run or reviewed it, and no person has looked at the window.
- **When and how long:** 2026-12-19, in one working session. The charter
  allowed two working days.
- **Toolchain and platform:** Zig 0.17.1, GTK 4.24.2, Linux 7.3.6 on an AMD
  Ryzen 7 255 laptop, sway 1.12 with no screen attached, GTK's Vulkan
  renderer.
- **What passed:** 15 of 15 tests. The probe ran to the end six times
  across its revisions, the last three with nothing on standard error. The
  typing results were the same in three runs of the key script, and the
  move results in two.
- **What failed:** two of four ways of writing the text field, as reported.
  They are kept in the code as counterexamples.
- **Limits of the evidence:** one machine, one GTK version, no mouse, no
  Mac, no human eyes, and the tests were chosen by the author of the code.
  The key script did not check the error output, and proof 018 found
  warnings there that this page had missed (surprise 24).
