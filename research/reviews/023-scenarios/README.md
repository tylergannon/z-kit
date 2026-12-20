# Scenario review of 021 and 023

[Research paper and Claude Fable 5.2 review](paper/README.md)

**Correction after [17 rounds of experiments](latency/INCREMENTAL.md).**
The slow result below came from making the entire badge one formula.
Keeping a Boolean per row and reusing subtotals reduced the same rename
from 27–28 ms to 80–90 ns. Both compilers worked. A field shared by
500,000 distinct formulas can still cause expensive updates. The open
question is how authors express the graph without maintaining it by hand.

Three reviewers used the [same brief](BRIEF.md). The following records
the original counterexamples. All review code is separate from the product.

## One formula that rereads the entire list

**Ran** [one badge over a spreadsheet-sized table](latency/REVIEW.md).
A detail editor changes a title. A badge counts urgent completed tasks.
The predicate never reads the title, but taking a local copy of the row
first subscribes the badge to every field. On either compiler a single
keystroke rebuilds three million subscriptions at 500,000 rows. It takes
27–28 ms before drawing. A plain recount takes under 0.5 ms. Passing a
pointer skips the recount. At 10,000 rows even the copy takes about 0.2 ms.

Changing a relevant field exposes the broader problem. Mark one task done
at 500,000 rows. Even with a pointer the badge takes 7.5–7.9 ms, against
under 0.5 ms for a plain recount. These are optimized medians using 016's
subscription lists. This rules out relying on that specific strategy for
every aggregate. It leaves the choice of how to detect writes open.

**Ran** [a separate subtotal](views/REVIEW.md). Update the contributions
of the two rows involved in a transfer. This needs five or six observed
reads, compared with 175,002 for a tracked scan at 100,000 rows. The
test uses a hand-maintained cache and stable rows. Automatic incremental
updates for arbitrary Zig functions remain unproven.

**Ran** [a bulk edit](latency/REVIEW.md#bulk-edits). Fill 100,000 titles
and retain the old titles as notes. The 023 store alone took 33–45 ms
across runs. A synchronous fill can delay the next input even if only
a few rows are visible.

## An older save can undo Enter

**Ran** [the autosave regression](events/REVIEW.md). Both paths lost the
last letter after a user restored and confirmed a title. The same task
still exists, so the generation check succeeds. The confirmation never
changed the stored bytes. Tracking revisions only on value changes would
also miss it. The host needs a way to supersede pending saves on confirmation.
The test supplies the callback order directly. No native timer ran.

Run `sh events/check.sh` here. The confirmation case fails on both paths
and the pause control passes. This standalone regression remains outside
the green project gate to preserve the finding.

## Where ordinary Zig gets tricky

**Ran** [the hidden task check](authoring/REVIEW.md) with
`sh authoring/check.sh`. Both compilers correctly update a filter even
when the first edit leaves the task hidden. The second edit reveals it.

**Unchecked** Copy a task containing a mutable checklist slice and edit
one step in a dialog. Ordinary Zig still points at the original steps.
A dialog that promises Cancel must isolate its edits. Neither prototype
supports that schema yet.

## What remains unmeasured?

Compare three versions of one filtered window with a live count. Refresh
from a plain scan, rebuild field subscriptions, or update only the changed
rows' contributions. Include edits to hidden tasks, row moves and deletes.
Require the same ordered IDs and totals after every commit, then measure
keystroke to displayed frame. The measurements above stop before drawing.
