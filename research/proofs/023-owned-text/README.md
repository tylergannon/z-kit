# 023 · Owned text and delayed edits

**A saved address edited the wrong task under both compilers.** A task
called `first` was replaced in the same live allocation. Delivering an old
edit with just that pointer renamed the replacement to `late`. This was a
deliberate [negative control](tests.zig#L160). Neither path dereferenced
freed storage. The handles compiler reconstructed a new handle from the old
pointer on entry, after the identity information had already been lost.

The [host](host.zig) now copies a delayed edit's text and captures its store,
slot and generation **when the edit is posted**. It checks identity before
calling the generated handler. The edit follows the same task when the pool
moves. It is refused after the slot is recycled or on another store. This
leaves ordinary pointers available inside synchronous helpers.

## The other lifetime problem

[021](../021-reactive-helpers/README.md) used plain values. Copying a task
with a slice only copies a pointer and length. The following helper needs
the old bytes after assigning the new title.

```zig
pub fn remember(task: *Task, text: []const u8) void {
    const before = task.title;
    rename(task, text);
    task.note = before;
}
```

Both original compilers refused the slice parameter. Their extended forms
now compile the same [author file](edits.zui.zig) through 021's existing
build tools. Handles identifies a task at entry. Addresses identifies each
slice field by its location in a task, independently of where its bytes live.
The address compiler also initially rejected the string literal in
`reset`. Both now accept it.

The shared [event journal](domain.zig) saves each changed field once, before
its first write. The handler may borrow immutable bytes from a live field,
an input or a local copy through the end of the event. Commit copies every
changed final string before releasing any originals. On failure the host
restores all original fields and publishes no change notifications. On
success it reports each net change once, after the entire edit is visible.

Adding `finishAll` exposed a second issue. The original scalar setters sent
notifications only after overwriting the original. Both now delegate the
assignment itself to the host. The scalar experiment still writes immediately.
The text experiment includes flags and points in the same rollback as titles.

## Observations

On Linux x86-64 with Zig 0.17.1 both paths passed the same 12 tests in debug
and fast modes. [Tests](tests.zig) and [trial conditions](TRIAL.md) include:

* 4,096 generated edits per path over eight rows. Compare plain Zig's exact
  bytes, flags and points plus the expected change set after every edit.
  Inputs include embedded zeros, empty strings and subslices of the fields
  being overwritten. The plain program borrows stable reference data.
* In a 16-row update, fail allocations one by one until the first successful
  run, disallowing in-place resize. This host encountered 39 failure positions
  for text alone and 41 for mixed edits on each path. Every failure restored
  the original state and outstanding byte count, with no change notifications.
  Every retry succeeded. Counts depend on allocator and toolchain.
* Check repeated writes, equal content, aliasing, whole-task drafts, a title
  swap and nested callbacks. A callback saw the completed swap and its
  attempted nested write returned `error.Busy`. The host provides no event queue.
* Reject escaping slice returns, mutable text buffers, byte writes and
  unknown calls in the transformed source.

## Scope

The comparison isolates tracking from lifetime policy. The host supplies
ownership and generation checks for both paths. There is no winner here.
The trial assumes a pinned, single-threaded host outliving its pending
events, a fixed number of slots, no relocation during an edit, and immutable
bytes valid for the whole call. Recycling and relocation are host operations
outside the reactive transaction. External mutable drafts and side effects
are excluded. The journal uses memory proportional to touched fields plus
copied final text. The 021 timings do not cover this cost.

The next distinct risk is maintaining subscriptions and queued edits as
logical rows move, disappear, and are rebound to recycled native widgets.

## Reproduce

Run in this directory. The two strategies also have separate selectors.

```sh
zig build test --summary all
zig build test -Doptimize=fast --summary all
zig build test -Dreactivity=handles
zig build test -Dreactivity=addresses
zig build    # inspect zig-out/handles.zig and zig-out/addresses.zig
```
