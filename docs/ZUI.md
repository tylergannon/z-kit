# ZUI v0.1 intent — write and run the native todo app in ZUI

**The deliverable is a working rewrite of [Z-Kit Todo](native-todo.md).**
An author edits `examples/todo/Todo.zui`, runs `zig build run-todo`, and uses
the resulting GTK application. The same generated Zig module must also run
against an in-memory document. This document describes the proposed first
release. The [handwritten app](../examples/todo/app.zig) is the reference
for behavior.

The question for this milestone is whether markup can take over the tedious
work of creating controls, connecting them and registering listeners while
leaving an ordinary Zig program in charge of what happens next.

## What an author writes

This small example exercises the whole idea. The counter belongs to one
instance. Clicking the button changes the number and explicitly writes the
new caption. Removing the `setText` call must leave the display unchanged.

```svelte
<script lang="zig">
    const std = @import("std");
    const ui = @import("z_kit").native;
    const Self = @This();

    count: usize = 0,

    fn increment(self: *Self, doc: *ui.Document, _: ui.Event) !void {
        const button = doc.getElementById("counter") orelse return error.MissingButton;
        const caption = (try doc.getFirstChild(button)) orelse return error.MissingCaption;
        self.count += 1;
        var buf: [64]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "Clicked {d} times", .{self.count});
        try doc.setText(caption, text);
    }
</script>

<Column>
    <Button id="counter" onclick={increment}>Clicked 0 times</Button>
</Column>
```

The button has one text child. Its ID names the button. The document copies
the formatted bytes before the stack buffer expires. No author-written
allocator, callback cast, update pass or event loop is needed here.

## The language we need

### Script and instance state

Treat the contents of one optional `<script lang="zig">` as the body of
`pub const State = struct { ... };`. This uses the same Zig rule that lets
a source file have fields and refer to its own type with `@This()`. An
explicit wrapper keeps the generated mounting code outside the user's type.

- Use ordinary Zig fields with defaults, imports, constants, helper functions
  and methods. `count: usize = 0,` creates a field for each instance.
  `var count: usize = 0;` is a container declaration shared by instances.
  Never silently rewrite one as the other.
- The caller owns a stable `State` and `Document` for the lifetime of the
  registered callbacks. Generated adapters pass the correct instance as
  `self`. Disconnect listeners before releasing their context, including
  on failed construction and shutdown.
- Generate a separate `mount(self: *State, doc: *ui.Document) !void`.
  It constructs one root column, registers listeners, calls `doc.mount(root)`
  and then calls an optional `self.onMount(doc)` once. The mounted tree is
  searchable during this hook. The host performs the first commit afterward.
  Use the hook to seed tasks and initialize the count and button states.

### Markup and fragments

Use the elements in the [native document](../src/native/document.zig).
`Column`, `Row`, `Heading`, `Scroll`, `Field`, `Checkbox` and `Button` map
directly to Zig element kinds. The host owns the window. Preserve child order,
ignore indentation between tags and create text nodes for visible text.
Allow self-closing controls. Reject invalid nesting and unknown names at the
source location.

Quoted attributes supply literal strings. Braces supply ordinary Zig values
evaluated when constructing that fragment. Generate a compile-time attribute
key for each setter so Zig checks `checked` and `disabled` as booleans and
`value` as text. A text expression must produce text. Use Zig for formatting.
Changing a field later has no automatic effect on an existing node.

The todo list needs the same row markup at startup and on every Add. Give
the author a way to construct a fresh detached subtree from local markup.
Here is a proposed spelling inside `Todo.zui`, alongside the root template.

```svelte
{#snippet todoRow(title: []const u8, done: bool)}
    <Row>
        <Checkbox checked={done} onchange={toggle} />
        <Field value={title} oninput={rename} />
        <Button onclick={up}>Up</Button>
        <Button onclick={down}>Down</Button>
        <Button onclick={removeTodo}>Delete</Button>
    </Row>
{/snippet}
```

Compile this into a file-level function returning a single detached
`ui.Node`. Inside a Zig handler the author can write

```zig
const active = doc.getElementById("active") orelse return error.MissingSection;
const row = try todoRow(self, doc, title, false);
try doc.insert(active, row, null);
try self.refresh(doc);
```

Each invocation creates distinct nodes and listeners. Arguments are borrowed
during construction. The document owns retained strings. Handlers can find
their row through the event target and its parent. Never retain a pointer
to the invocation's local arguments. Use ordinary Zig loops to create the
initial rows. Adding a task constructs only the new row.

**What composition would add.** A future `<TodoRow todo={item} />` could
resolve a separate `TodoRow.zui` with its own state, typed inputs, callbacks,
mount and teardown. That would require rules for how the parent initializes,
updates and disposes child instances. A local snippet shares its enclosing
state and has no independent lifecycle. Nesting native elements and reusing
row markup both belong in v0.1. Cross-file component composition can wait.

### Addressing the tree

Add `id` and **only one lookup method**, `doc.getElementById(id) ?Node`.
Use the existing document operations on the returned handle. A linear walk
of the mounted tree is sufficient. No generated reference fields, class or
tag queries, selector engine or permanent index are required.

- Use unique, case-sensitive IDs on persistent controls and sections.
  Diagnose duplicate literal IDs in the root template. Keep fixed IDs out
  of repeatable rows. Reject a duplicate at attachment before changing the
  visible tree if the document receives one dynamically.
- A missing ID returns `null`. A detached subtree disappears from lookup.
  Reinserting it restores lookup with the same identity. Destruction and
  slot reuse must never return a stale handle. Documents are independent.

### Input, events and bubbling

Use one author-facing handler shape,
`fn handler(self: *Self, doc: *ui.Document, event: ui.Event) !void`.
An unused parameter may be `_`. Event attributes name methods. The compiler
generates the context conversion and registration against the native API.
Keep familiar DOM names in markup and translate the native payload once.

| Markup | Meaning for the todo app | Required behavior |
| --- | --- | --- |
| `onclick` | Activate a button | Mouse and keyboard activation each invoke the command once. |
| `oninput` | User edits a field | Deliver the current UTF-8 text. The handler writes the document value explicitly. |
| `onchange` | User changes a checkbox | Deliver the new boolean. The handler updates the check state and moves the row. |
| `onkeydown` | Handle a key in a field | Enter in the Add field submits once. Ordinary typing must still work. |

The current host encodes entry activation as a click. If adding key delivery,
ensure the same Enter press cannot also submit through that path. A GTK
activation alone does not supply a general key event. Keep the key and its
source explicit. For `onfocus` and `onblur`, reserve the familiar names for
direct focus notifications. Require them when the app consumes focus events.
Preserving native focus during a reorder is required either way.

**Bubble the four events above through the logical document.** This allows
one section listener to handle input from rows added later. Keep the first
version small enough to reason about.

1. Validate the target, generation, attachment and enabled state. Record
   the path from the target to the mounted root before invoking user code.
2. Deliver to the target first, then its ancestors in order. `event.target`
   stays fixed. `event.currentTarget` names the node whose listener is running.
   Preserve registration order on each node. A parent can listen even if it
   cannot originate that event.
3. Support `event.stopPropagation()` for the remaining ancestors. Listeners
   already eligible on the current node still run. Defer capture and
   cancellation of native default actions. Focus and blur stay target-only.
4. Skip removed listeners and retired handles. A listener added mid-event
   waits for the next event. Moving a row must never deliver the same event
   into its new section. Stop the old delivery if the target is destroyed
   or loses its original attachment, even if Undo immediately restores it.
5. Flush one batch after successful delivery, including bubbling. Queue
   nested input until that batch returns. A programmatic widget write must
   never echo as a second application edit. Preserve the [existing failure
   and shutdown rules](native-todo.md#first-interaction-contract).

ID lookup, key delivery and bubbling are proposed document or host changes.
The current native API has click, edit and toggle input and target listeners.
Implement shared behavior there so handwritten Zig can use it too.

## How the program runs

1. Build a native Zig compiler tool for the build host. Use `Step.Run` with
   a tracked input and `addOutputFileArg` to generate an inspectable Zig
   module from `examples/todo/Todo.zui`. Ordinary Zig dependencies go directly
   to Zig. Keep parsing out of application `comptime`.
2. Wire the generated module into the [build](../build.zig) as the todo
   application used by the portable tests, GTK tests and normal executable.
   Preserve [the startup code](../examples/todo/main.zig) as a thin owner
   of the document, state and host. Adapt its call to the generated mount.
3. Keep the concrete document and the existing GTK host. The platform runs
   the event loop. The document commits one borrowed `ZvOp` buffer through
   `apply_ops` per commit. Maintain ABI checks for any input changes.
   Keep GTK behind Linux build guards. The compiler and portable tests
   must work without GTK or a display.
4. Report malformed markup, unknown events, missing handlers and unsupported
   constructs at the original `.zui:line:column`. Make Zig type errors in
   expressions and handler signatures traceable to the authored source.
   Never silently ignore syntax or fall back to the handwritten application.

## Definition of done

**Completion requires building, opening, using and closing the generated
todo application.** A compiler demo, passing tree tests or a screenshot
alone leaves the milestone open.

### Prove the source and the build

- [ ] The root layout, toolbar, scroll area, both sections, repeated row
  markup, event registrations and handler bodies live in `Todo.zui`.
  Ordinary Zig helpers may handle domain operations. The generated module
  must run independently of the old `app.zig` tree builder and handlers.
- [ ] Build from a clean output directory. Change a visible caption only
  in `Todo.zui`, rebuild and observe the changed caption in the window.
  Restore the caption and rerun. No manual generation or generated edits.
- [ ] Run `zig build test --summary all` on Zig 0.17.1 on Linux and macOS.
  Record platforms actually run. Require zero warnings and zero leaks
  under `std.testing.allocator`. Cover failed allocations and teardown.
- [ ] Test two independent counter instances, a state-only change that leaves
  the displayed text untouched, typed attribute errors, invalid markup,
  handler diagnostics, ID lifetime and repeated row construction.
- [ ] Record a child → section → root event trace with fixed target,
  changing current target and one commit. Repeat with propagation stopped,
  a removed listener, a moved row and a destroyed target. Assert no duplicate
  delivery or stale events after Undo and slot reuse.

### Run the actual GTK application

On Linux with GTK 4 development files, pkg-config and a desktop display,
run the normal command with no test flags or automatic exit.

```sh
zig build run-todo
```

Exercise the window with the keyboard and pointer. The [existing
walkthrough](native-todo.md#application-walkthrough) gives the baseline.

| Action | What must be visible or independently verified |
| --- | --- |
| Open | Two active rows, one completed row, 2 remaining, empty Add field, Undo disabled and Clear completed enabled. Long lists scroll below the fixed controls. |
| Add | Type “Buy milk” and click Add. The field clears and the count becomes 3. Submit another title with Enter and get exactly one additional row. Whitespace alone adds nothing. |
| Rename and reorder | Rename to “Buy oat milk”. Move it to the top and back. Preserve its title and editor. Disable Up and Down at the appropriate ends of both sections. |
| Complete and reopen | Check and uncheck the same task. Preserve its identity and title across sections. The remaining count drops by one and recovers. |
| Delete and Undo | Restore the same detached row at its prior position when possible. Edit it and move it once with one click. Delete twice. Only the latest deletion is recoverable. |
| Clear completed | Permanently destroy completed rows, preserve active titles and count, and disable Clear completed. Add and edit another task successfully. |
| Close | Close the window normally. The process exits successfully and releases application resources. |

### Verify identity and report the run

Run the existing [native test commands](native-todo.md#test-commands)
against the generated module. Include `zig build test-gtk` and
`zig build test-gtk-keys` plus the Undo and cross-section probes.
Selecting `ell` in `hello`, reordering within a section and typing `X`
must produce `hXo` with caret 2 and one accepted edit. Test both moving
the focused row and moving its neighbor. Reject a queued pre-delete edit
after Undo and accept fresh typing. Report cross-section focus separately.
The existing GTK host can lose focus on that move.

Repeat 10,000 row destruction and recreation cycles. Verify bounded node,
listener and GTK mapping storage after warm-up and reject the first retired
field's event. Record the tested revision, toolchain, display environment,
commands, observed results, exit status and any gaps. Identify the generated
module used by the run. Mark any unexecuted check explicitly.

## Outside this milestone

Automatic dependency tracking, signals, reactive proxies, automatic
recomputation, keyed reconciliation, two-way binding, cross-file component
composition, CSS, additional platform hosts and hot reload can wait.

**When reactivity arrives, it uses the runtime that already exists.**
[`packages/reactive_graph`](../packages/reactive_graph/README.md) and
[`packages/reactive_stores`](../packages/reactive_stores/README.md) are the
official Z-Kit Native reactive runtime. Generated code will call their public
APIs. State lives in a caller-owned `Runtime` with no garbage collector.
Each component instance, conditional branch and repeated row gets an `Owner`
scope, and closing that scope stops its effects and releases what it owns in
a fixed order. Repeated rows reuse the keyed semantics of `reactive_stores`.
Do not add a separate signal store to the compiler or the document.
The compiler's file layout and parallel lanes are in
[PARTITIONING.md](PARTITIONING.md#day-1-for-examplessheets-and-srczui).
The first release earns its keep if authors can write the full application
in one readable ZUI file and predict every document change from its handlers.
