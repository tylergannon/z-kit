# Q024 · How much can a framework recover on Save by inspecting one Zig struct?

Written before the first run. This is a dev-only Linux GTK proof. The developer
has left a task filtered, selected and half written, switched to editing code
and saved. Can a fresh process automatically keep useful state through common
edits without the developer maintaining a second list of fields?

## Decision

Try a single explicit home for recoverable values, a flat Zig State with
defaults. The application already has to bind widgets to that state and
identify tasks by key. Allow names and exact primitive types to identify
fields. No per-field reload annotations, custom migration, snapshot mapping
in the supervisor or edits to the codec between saves. Keep only the
synthetic fixture in memory. Score the author work separately from the
restore mechanism. This is a proxy for a future framework.

## Checks

Run ten independent warm watch sequences with varied filters, selected IDs
and typed drafts. Rebuild after each edit. Check the actual GTK controls,
selected row label, displayed ordering and counter after GTK paints, then
activate the handler through the keyboard after each save. Compare against
independent expectations in the driver. A stale binary, wrong draft or task,
or wrong behavior fails the corresponding case. The driver may inspect
widgets but may only forward the outgoing snapshot verbatim. Use one
initial launch with no snapshot as a control against coincidental defaults.

1. Change a heading, change the Enter handler, then reverse the rows.
   Keep the query, draft, selected task and counter. Exercise new behavior.
2. Add a counter with a default and mutate it. Reorder fields and change its
   initializer. Recover the mutated value. The host must never name the new
   field. Run the unchanged application cold without the snapshot as a
   further control.
3. Change the type of a stored counter. Require an explicit whole-screen
   reset to new defaults, then demonstrate the new handler works.
4. Repopulate the form. Change the board, reusing task IDs and field types.
   Try once without a hint and once with a changed version, from the same
   live bytes. Any draft carried to a different board is a semantic failure,
   even if every byte survives. This deliberately probes the limit of the rule.

Report all warm save to first checked GTK paint times with median, p95 and
max. The initial goal is median below 500 ms for compatible edits. Report
fallback and negative cases separately. No seamless swap, display latency,
focus, cursor, concurrent input, effects, general serialization, production
integration or cross-platform claims. A restart may flicker. No demand for
arbitrary state migration. Keep failures and distinguish corrections from
the original observations.
