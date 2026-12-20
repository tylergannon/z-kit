# An old autosave can undo Enter

**Ran** `sh check.sh` here with Zig 0.17.1, Debug, one thread and one task.
Start with “Buy milk”, backspace the k and queue “Buy mil”. Restore the k
and press Enter before the timer fires. Deliver the timer last. **Both
handles and addresses lost the k and published one change.** We expected
“Buy milk” and zero changes. The control without Enter passed on both paths.
[The tests](autosave.zig) call 023's host directly in that order.

**Read** [023's host](../../../proofs/023-owned-text/host.zig#L31)
checks whether the same task still occupies the slot. It does.
[Equal writes](../../../proofs/023-owned-text/domain.zig#L58) produce no
journal entry, so even counting committed changes would miss Enter.
Neither tracking strategy can infer which edit the user confirmed.

**Unchecked** Native timer cancellation could prevent this ordering. For
replaceable title edits, have the host invalidate older pending saves on
each new edit or confirmation, even when the bytes match. Keep both
[021 toggle clicks](../../../proofs/021-reactive-helpers/tests.zig#L209)
when a user clicks twice. Rerun both cases through that policy. This gap
in the shared host leaves both compiler options open.
