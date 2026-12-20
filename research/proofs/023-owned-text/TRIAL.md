# 023 · Can ordinary assignments keep owned text alive?

Use both native compilers from 021. Compile edits.zui.zig unchanged as
plain Zig and through each generator. Keep the scalar suite green.
The new domain keeps the four original fields, adding title and note of
type []const u8 and matching enum tags. Public signatures stay ordinary
with leading *d.Context. Every handler runs in one synchronous host event.

* Observe each evaluated text read (including .len) once via ctx.read.
  Copying a Task observes all fields in declaration order. On assignment to
  a live text leaf call ctx.setText(slot: usize, field: d.Field, value: []const u8)
  returning void. A local draft receives the slice directly. No mutable text
  bytes, external mutable drafts, escaped slices or pointer returns.
* Test that an old slice and a whole-task copy survive a subsequent rename,
  including a swap, a sub-slice input and a batch with repeated writes.
  Full bytes must match plain Zig. Mutating caller buffers after a commit
  must have no effect. No two nonempty owned fields may share storage.
* A commit publishes one notification per net changed field. No intermediate
  states, no full-pool scan. Inject failure at every allocation of a multi-row
  update. Require exact rollback, no notifications, no leaks and successful retry.
* Delayed edits retain owned input and an identity tied to a store and generation.
  Relocating the backing array must preserve the target. Recycling the same
  slot must reject the old callback. Also demonstrate what happens if only
  an address identifies the target, using live storage throughout.
* The host must refuse nested edits during delivery. Test debug and fast builds.

## Extension after the text-only run

A real edit can change both a flag and a title. Test the same allocation
failure sweep with flags and points edited before the text assignments.
Rollback must include every scalar. Compare allocated and freed bytes on
failure and check a retry on the same store. Keep the original cases.

Both runtimes initially assigned a scalar before calling the observer.
That is too late to save its original value. The joint contract now calls
`ctx.assign(slot, field, destination, value)` for all tracked leaves before
mutation. In 021 it assigns and notifies immediately. In 023 it retains the
first original for each distinct key until commit. Local draft writes still
assign directly. This replaces the initial text-only setText hook.
