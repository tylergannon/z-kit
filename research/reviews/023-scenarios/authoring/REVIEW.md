# A hidden task and a copied checklist

**Ran** `sh check.sh` here with Zig 0.17.1 in Debug. The same [helper](filter.zui.zig)
runs under plain Zig and both 021 generators using 023's domain and commit.
A one-row filter shows completed urgent tasks. Rename a hidden task, complete
it, then mark it urgent. Both generated versions agree with plain Zig after
each commit. Completion leaves the row hidden but makes urgency relevant.
The last edit reveals it.

| Filter | Initial fields observed | Filter reruns on rename |
| --- | ---: | ---: |
| `visible(&rows[i])` | 1 | 0 |
| `var draft = rows[i]; return visible(&draft);` | 6 | 1 |

Both strategies give these counts. The [check](check.zig) uses one subscription
rebuilt on each run. It measures neither time nor widget work.

**Read** [handles](../../../proofs/021-reactive-helpers/handles/runtime.zig)
and [addresses](../../../proofs/021-reactive-helpers/addresses/runtime.zig).
A copy explicitly observes every leaf. This honors the trial contract.
It also means a harmless refactor can make a filter depend on titles and
notes. Prefer a pointer for selective reads. A library receiving a value
copy needs conservative tracking unless we know which fields it consumes.

**Unchecked** A task with `steps: []Step` exposes a harder boundary.
`const copy = rows[i]; completeStep(&copy.steps[j]);` edits the original
step in ordinary Zig. A detached edit dialog needs an explicit clone.
Neither fixture accepts this schema. A local handle loses tracking, and
a separately allocated step falls outside the address lookup's task pool.
The [journal](../../../proofs/023-owned-text/domain.zig) also keys changes
by task slot and field. Two parents sharing one step need a common child
identity for both tracking and rollback.

Keep both options open. Try two hidden tasks sharing their last unfinished
step. Complete it through a shallow copy. Require one child change, both
tasks revealed, and no change to a third task. Repeat from the initial
state with a detached clone and require zero live changes. This would
distinguish support for ordinary aliases from support for inline values.
