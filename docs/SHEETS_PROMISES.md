# Z-Kit Sheets — Features & Promises Specification

*Strictly user-oriented features and promises — no implementation or code prescriptions.*
*Authored on board `sheets-plan` by `claude-fable-5-2` (`#16`) and verified by `gpt-6.3-astra` (`#18`).*

---

## 1. Mission & Verification Standard

Build a **polished, modern Linux GTK4 spreadsheet** people can do real work in — budgets, ledgers, cleaning a 50,000-row export — that proves the Z-Kit reactive engine on large sheets of interdependent cells: deep chains, wide fan-out, cycles, and edits at typing speed.

**Proof of Done (every wave, every feature):**
- Unit tests, mocks, and static screenshots alone **never** prove done.
- Each feature has named live errands run in the real GTK4 build through real keyboard, pointer, and clipboard input. Each errand records pass/fail, expected vs actual cell contents, screenshots, frame and latency traces, and the inputs needed to repeat it.
- Expected answers are fixed before the run. Shared cases are checked against one pinned LibreOffice Calc version and locale; differences from Calc (including how numeric text is treated) are declared in advance and carry independently derived expected answers.
- Every wave ends with: a clean `zig build test`, the app executable compiled, interaction tests that actually ran (an empty run fails), all earlier errands rerun, and zero leaks, crashes, build warnings, or GTK warnings.
- Performance and memory targets apply to each feature from the wave it lands in.

---

## 2. Prioritized Feature Waves (Most Important → Least Important)

### Wave 1 (W1) — The Grid: Navigate, Select, Edit, Format, Copy, Undo, Save *(Hard Gate Before W2)*
- **Grid & navigation:** 1,000,000 × 16,384 addressable cells; smooth wheel, trackpad, and scrollbar scrolling; arrows, `Tab`, `Enter`, `Home`/`End`, `Page Up/Down`, `Ctrl+Arrow`, `Ctrl+Home/End`, and a go-to-cell box. Free scrolling may leave the active cell offscreen; the next keyboard move brings it back into view.
- **Selection:** Click, drag, `Shift+Arrow`, `Shift+Click`, whole rows/columns, `Ctrl+A` — one rectangle at a time; live Sum / Average / Count of the selection in the status bar.
- **Editing:** Type-to-replace, `F2` / double-click to edit in place, formula bar, `Enter` commits, `Esc` cancels leaving the old value untouched, `Delete` clears contents and leaves a blank cell, fill handle. Keys act on the text while editing a cell and on cells otherwise, and the two modes are visibly distinct.
- **Honest data entry:** Numbers, text, dates, booleans, and percentages recognized predictably. Long IDs, leading zeros, and phone numbers are offered as text **before** any conversion, never mangled after.
- **Formatting:** Bold / italic / underline, text and fill color, alignment, wrap, borders, number formats (general, decimals, thousands, currency, percent, date, time).
- **Clipboard (`Ctrl+C` / `X` / `V`):** In-app paste keeps values, formulas, and formats; paste-values-only. Rectangular Unicode tab-separated text round-trips with LibreOffice Calc on Linux and a text editor, including trailing blank cells and CRLF line ends. Text arriving from outside that looks like a formula stays literal by default, and locale number conversions are previewed. A failed or cancelled cut-paste leaves the source intact.
- **Undo / redo (`Ctrl+Z` / `Ctrl+Shift+Z`):** One committed change is one step — including bulk pastes, fills, sorts, and sheet edits — restoring values, formulas, references, formats, selection, and whether the workbook counts as changed since last save. A new edit clears redo. History is bounded: the oldest steps drop with a visible notice, and an action too large to undo is refused whole with a clear message.
- **Basic save / open:** A native workbook file that keeps everything the wave supports; closing with unsaved changes asks Save / Discard / Cancel. A failed save leaves the previous file and the unsaved edits both intact; edits made during a save still count as unsaved.

### Wave 2 (W2) — Formulas, Functions, References & Errors
- **Formulas:** `=` expressions with arithmetic, comparison, text-join, and percent; relative, absolute, and mixed references; rectangular ranges; cross-sheet references once sheets land in W3.
- **A tight core library with conventional names and results:** `SUM`, `AVERAGE`, `MIN`, `MAX`, `COUNT`, `COUNTA`, `ROUND`, `ABS`, `SUMIF`, `COUNTIF`, `IF`, `AND`, `OR`, `NOT`, `IFERROR`, `INDEX`, `MATCH`, `VLOOKUP`, `LEN`, `LEFT`, `RIGHT`, `MID`, `TRIM`, `UPPER`, `LOWER`, `CONCAT`, `DATE`, `YEAR`, `MONTH`, `DAY`.
- **Stated rules for the awkward cases:**
  - A blank cell is zero in arithmetic; text that reads as a number converts in arithmetic.
  - `SUM`, `AVERAGE`, `MIN`, and `MAX` skip blanks and text in a range, and return the first error found in it. `SUM` of nothing is `0`; `AVERAGE` of nothing is `#DIV/0!`.
  - `COUNT` counts numeric cells only (`0` for none); `COUNTA` counts every nonblank cell, errors included.
  - `IF` evaluates only the branch it takes, so an error or self-reference in the unused branch does no harm.
  - Dates in formulas are written as quoted ISO text (`"2026-03-01"`) or with `DATE`, never bare, so a date is never mistaken for subtraction.
- **Errors that explain themselves:** `#DIV/0!`, `#VALUE!`, `#REF!`, `#NAME?`, `#N/A`, `#NUM!`, `#CYCLE!`, each with a hover naming the cause and the cell. Errors flow along active references unless caught by `IFERROR`, and clear automatically when the cause is fixed.
- **Cycles are caught, never hung on:** Self, indirect, through-a-range, and cross-sheet cycles are all detected. Cycle members show `#CYCLE!` even inside `IFERROR`; unrelated cells keep working; breaking the cycle repairs everything without a restart.
- **References follow the data:** Copy and fill shift only the relative parts; moving cells retargets references to them; deleting a referenced row, column, or sheet gives `#REF!`, never a silently different cell; undo restores the original references.
- **Formula help:** Point-and-click range picking, color-matched highlights, function hints, and a clear message for a malformed formula.

### Wave 3 (W3) — Workbook Structure: Sheets, Rows & Columns, Freeze, Sort, Filter, Find
- **Multiple sheets:** Add, rename, reorder, duplicate, delete — all undoable; cross-sheet references survive renames.
- **Rows & columns:** Insert and delete (undoable, with references adjusted as in W2); resize by drag or double-click auto-fit; hide / unhide; **freeze panes**.
- **Sort** moves whole records, with an explicit "first row is a header" choice; formulas that refer along their own row still refer along their own row afterward.
- **Filter** by value list or condition with a clear hidden-rows indicator. `SUM` over a range includes filtered-out rows; the status bar says when its figures cover visible rows only.
- **Find & Replace** in values or formulas, across sheets, with replace-all as one undo step.

### Wave 4 (W4) — Files: CSV In/Out, Recovery & Session
- **CSV / TSV import with preview:** Delimiter, encoding, header, and decimal-separator choices the user can override; semicolon-delimited files with comma decimals are detected and previewed. Handles UTF-8, doubled quotes, quoted delimiters and newlines, trailing empty fields, and LF or CRLF. In text mode every field's text arrives exactly as written, leading zeros included. Nothing in a CSV is ever activated as a formula.
- **CSV export:** Values only, of the chosen sheet, after a warning that names what is lost and that formula-looking text may be run by other apps. Exporting never marks the native workbook as saved.
- **Round trip:** Export followed by text-mode re-import gives back the same field text and the same table shape — quotes, embedded newlines, and trailing blanks included.
- **Bad input fails intact:** Bad or oversize input is refused with the location of the problem and the open workbook untouched.
- **Recovery & session:** Autosave recovery after a crash; relaunch restores the open file, sheet, scroll position, and selection.

### Wave 5 (W5) — Polish, Themes, HiDPI, Accessibility
- **Light / Dark / System** with designed palettes; crisp text and gridlines at 1×, 1.5×, 2×, and 4K.
- **Keyboard reach:** Every feature usable without a pointer; always-visible focus; screen readers hear the active cell's address, value, and formula.
- **Layouts hold** from a narrow tiling column (Hyprland / Sway) to 4K; reduced-motion and high-contrast preferences honored.

### Explicitly Excluded (Absent, Never Faked or Greyed Out)
Charts and images, pivot tables, macros, `.xlsx` / `.ods`, collaboration and comments, conditional formatting, merged cells, validation dropdowns, array / spill formulas, iterative calculation, whole-row and whole-column references, multi-range selection, clock- and random-driven functions (`TODAY`, `NOW`, `RAND`), external data, printing and PDF.

---

## 3. Cross-Cutting Non-Functional Promises (Enforced as Features Land)

1. **Fixed before measured:** The test machine, build, display, workloads, acceptable missed-frame rate, memory ceiling, and plateau tolerance are all written down **before** any run. The reference sheet is 50,000 rows × 20 columns of short numbers. Results are spec goals met or missed, never adjusted after the fact.
2. **Responsiveness:** 60 Hz scrolling, selection drag, and resize on an empty sheet and on the reference sheet, at 1× and 4K, with missed frames counted against the agreed rate. Visible feedback to any input within 50 ms. Scrolling and typing stay live during recalculation, import, and save.
3. **Recalculation targets:**
   - **Ordinary recalculation, ≤ 50 ms** (repeated 95th-percentile, from committing the edit to the correct result on screen, with the worst stall reported): one edit feeding 1,000 simple dependents; one edit under ten aggregates over a 50,000-row column.
   - **Stress, ≤ 250 ms** (timed to the last correct offscreen result, which is checked): a 100,000-cell chain where each cell is the previous plus one; separately, one cell feeding 100,000 simple formulas.
   - Also exercised: bursts of edits and undo during recalculation, formulas whose inputs switch (an `IF` changing branch), and unrelated cells staying live throughout.
   - **Never a mixed or stale answer:** the user never sees totals that combine old and new inputs, on screen or in a copy or export, and a superseded calculation never lands after a newer one.
4. **Calculation honesty:** Numbers carry about 15 significant digits and say so. Display rounding is never used for math or saving. Formula notation is fixed regardless of system locale — dot decimal, comma between arguments — and is tested under two locales.
   - **Declared differences from LibreOffice Calc `26.8.3.1` (independently verified, intentionally fixed in advance):**
     - Number equality is exact IEEE-754 `f64` (`0.1+0.2=0.3` is `FALSE`, vs `TRUE` in Calc).
     - `0^-1` returns `#DIV/0!` (vs `#NUM!` in Calc).
     - Cross-type ordering follows number < text < boolean (`"z"<FALSE` is `TRUE`, vs `FALSE` in Calc).
     - `SUM("5", TRUE)` converts direct arguments (`6`, vs `#VALUE!` in Calc); range reductions still skip text and booleans.
     - Summation uses TwoSum-compensated lanes (`AVERAGE(1e16, 3, -1e16)` is `1`, vs `0` in Calc).
     - `DATE(...)&""` formats as ISO `"YYYY-MM-DD"` (vs serial day number in Calc).
     - Scientific-notation text conversion uses Zig `f64` formatting (`1E+21`, `1E-10` vs `1E+021`, `0.0000000001`).
     - Gregorian calendar is used uniformly with years outside `1..9999` returning `#NUM!` (Calc accepts `DATE(0,1,1)` and `DATE(10000,1,1)`).
     - `UPPER("straße")` produces `"STRAßE"` (vs `"STRAẞE"` in Calc); case mapping covers Latin, Greek, Cyrillic, Armenian, and fullwidth letters.
     - Empty aggregate calls `MIN()`/`MAX()`/`SUM()`/`COUNT()`/`COUNTA()` return `0`, `AVERAGE()` returns `#DIV/0!` (Calc rejects `MIN()`).
     - Negative `LEFT` count, `MID` start `0`, and nonpositive `VLOOKUP` column index return `#VALUE!`; `VLOOKUP` column index above width returns `#REF!`.
5. **SIMD acceleration, credited only when measured:** Large column aggregates are timed with SIMD acceleration and against an unaccelerated run on the same machine. Acceleration is credited only if the measured improvement is published; otherwise none is claimed. Both runs must give identical values and errors, including cancellation between large and small numbers, blanks, mixed content, and odd-length ranges.
6. **Memory & clean exit:** The reference sheet, one window, one display, and bounded history are held under the pre-agreed resident-memory ceiling. Fixed edit, undo, sheet, and file-reopen workloads repeated after warm-up stay within the pre-agreed plateau tolerance when comparing equal workbook and equal retained history; deleted cells may hold memory while they remain undoable. At a limit the app refuses the whole action cleanly, never applies part of it. Exit reports zero leaks and zero live reactive state — including when closed mid-recalculation or mid-import.
7. **Data safety & stability:** No edit, paste, sort, import, or save drops user data without saying so first. Zero crashes, hangs, or GTK critical warnings under every errand and under hostile input (huge cell, deeply nested formula, malformed CSV, oversize paste).
8. **One source of truth:** Each cell's value comes from the Z-Kit reactive packages — no second recalculation engine, no polling.
9. **Privacy:** Zero accounts, telemetry, or network access.
