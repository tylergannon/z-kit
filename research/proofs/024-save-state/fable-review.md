# Q024 review

**Verdict:** Yes at fixture scale: the restore mechanism is demonstrated. The half-second claim holds only for a 150-line app, full builds and a headless Cairo renderer, so it is not yet a basis for choosing full builds.

## Claims

| Claim | Verdict |
|---|---|
| 50/50 compatible restores, checked at widget level | **Demonstrated.** Non-default query, selection, counter and bonus rule out coincidental defaults. Snapshot byte counts match the expected contents, and the 368.0 / 387.6 / 389.5 ms figures match the CSV. |
| New field carried with no host or codec edits | **Demonstrated.** The cold control showing 99 also catches a stale reorder binary. |
| Type or version change resets cleanly | **Demonstrated** in GTK. A removed or renamed field is covered only by a unit test. |
| Median under 500 ms for compatible edits | **Demonstrated narrowly.** The build is about 316 of 368 ms, leaving roughly 110 ms of p95 headroom. |
| "Matching structure alone is unsafe" | **Demonstrated, but by construction.** `board` is a compile-time constant and the draft is never keyed to a task, so nothing could have detected the change. |
| "Require a meaningful scope for task IDs" | **Untested.** The only fix exercised is a manual version bump. |
| Incremental builds are the culprit | **Partly demonstrated.** Two of two incremental runs failed at reorder; 11 of 11 full builds passed. The cause is not isolated. |
| Little application-author work | **Not measured.** The handwritten `main.zig` adapter is the work. |

## False positives that pass the checks

- **Draft association is never tested.** There is one global draft, so "draft stays with its task" passes trivially on every compatible edit. An app with per-task drafts could carry the wrong one and still pass.
- **A changed default is scored as success.** Bonus keeping 9 over the new 99 is correct for the trial. To a developer, though, it is an edit that Save silently ignores, with no reset gesture short of a version bump.
- **The report reads widget getters, not pixels.** A blank or unmapped window would pass and stop the timer.
- **Input variety is thin.** There are five filters, each run twice, with ASCII drafts only.

## Demonstrated errors versus untested assumptions

**Demonstrated:**
- Incremental builds produced silent wrong state at reorder: draft text in the filter box, no rows, selection cleared. The re-encoded snapshot still held two distinct strings, so a snapshot-only test would have missed the wrong filter text; the widget-level checks earned their place.
- The wrong-board association occurred in 10 of 10 unguarded switches.

**Untested:**
- Whether the incremental failure is a compiler stale-codegen defect, specific to field reordering, or cumulative after five edits.
- Full-build time at realistic app size.
- Startup under GTK's default GPU renderer on a real compositor. It is about 52 ms here under Cairo/Pixman, and a slower renderer start could use up the headroom.
- Snapshots over 4 KiB. Encoding panics in the outgoing process, which probably loses the state rather than resetting cleanly.
- Drafts containing tabs or newlines, which would break the driver's tab-separated report.

## Decision

Keep the explicit State boundary with name-and-type matching and whole-screen reset; that part is earned. Do not yet commit to full builds. Incremental was about 100 ms but is incorrect here, and full builds are correct but will grow with code size.

## Smallest next test

Pad the scratch app with generated code that is actually compiled (for example 10k and 50k lines of referenced functions). Then rerun only the heading edit with `-fno-incremental`, ten times each.

- **If the median exceeds 500 ms at modest size:** full builds are not viable. The next job is then isolating the incremental reorder failure, or moving to a permanent host.
- **If it stays under about 420 ms:** full builds are a safe default for the next prototype.
