# Reactive native components in ZUI

A `.zui` file describes one component. Lowercase tags create native
[Document](../src/native/document.zig) elements. Capitalized tags name
imported components. An optional leading `<script lang="zig">` contains
ordinary Zig declarations. Element expressions subscribe to the signals
they read.

## A working component

The [reactive example](../tests/zui/props/reactive/input.zui) accepts two
read-only handles from its parent.

```svelte
<script lang="zig">
const g = @import("reactive_graph");
pub const Props = struct {
    title: g.ReadSignal([]const u8),
    locked: g.ReadSignal(bool),
};
</script>
<heading>{try props.title.get()}</heading>
<field disabled={try props.locked.get()} />
```

Each expression above runs synchronously at mount in its own `RenderEffect`.
Changing the title updates the existing text node when the executor runs.
Changing the lock updates the field independently. Quoted strings and
boolean flags are set once. Text expressions produce UTF-8 byte slices.
Use Zig to format other values.

Run the example in memory and inspect the generated module and map.

```sh
zig build test-zui -Dzui-filter=props/reactive
cat zig-out/zui/tests/zui/props/reactive/input.zig
cat zig-out/zui/tests/zui/props/reactive/input.map
```

### Native elements

- `column`, `row`, `heading`, `scroll`, `button`, `field` and `checkbox`,
  plus `label`, `toggle`, `separator`, `spinner`, `icon`, `overlay`, `split`,
  `popover`, `header` and `surface`. The [Tier-2 example](../tests/zui/syntax/tier-two/input.zui)
  covers `switch`, `select`, `number`, `search`, `progress`, `link`, `grid`,
  `list`, `list_item` and `window`. Use self-closing tags, comments,
  static text and [braced Zig expressions](../tests/zui/syntax/braced-zig/input.zui).
  The parser balances nested delimiters and skips braces in comments,
  strings and character literals. Indentation between elements is ignored.
- Use the names and types in [Document](../src/native/document.zig).
  Strings, booleans, decimal sizes and enum tags can be quoted. A bare
  boolean means true. For example, `<label selectable wrap="word_char">`
  allows selection and wrapping. `align` is vertical, `justify` horizontal,
  and `grow` follows the parent axis. IDs are unique among attached nodes.
- The [Tier-1 example](../tests/zui/syntax/tier-one/input.zui) combines
  `class="editor"` and `class:active={try props.active.get()}` into one
  attribute. Mixed captions in buttons, headings, links and toggles update a
  single text node. Labels accept several text nodes.
- A `grid` lays out its children in a positive number of `columns`.
  A `list` takes `list_item` rows. Each `list_item` or `link` accepts at
  most one child.
- A `window` accepts at most one content child and one direct `header`,
  in either order. That header becomes the title bar. Elsewhere a header
  stays in the layout. The [main window](#mounting-from-zig) opens by
  default. A nested `window` or `popover` floats outside the layout of its
  column, row, grid, button, toggle or overlay. Use `open` to show it.
- The controls `switch`, `select`, `number`, `search` and `progress` take
  no children. Use `choices={"Miles\nKilometres"}` for newline-separated
  options and `selected_index="0"` for the first choice. A number accepts
  signed, finite `min`, `max` and `amount` values and a positive `step`.
  Use `fraction` for progress and `max_bytes` to limit field or search input.
- A `scroll` normally requires the width of its content. With
  `<scroll min_width="360">`, the viewport can shrink to 360 pixels
  and clip wider content horizontally. On a `label`, `max_width` gives
  an approximate line width in pixels. GTK converts it to a character
  count using the current font.
- A leaf `<surface kind="canvas" />` selects a registered drawing surface.
  The compiler maps `kind` to `surface_kind` and accepts that spelling too.
  Put controls and status labels in siblings inside an overlay.

### Events

- For `<button onclick={add}>Add</button>`, declare
  `fn add(self: *State, event: ui.Event) !void` with
  `const ui = @import("z_kit").native;`. The handler runs on delivery.
  `onclick`, `oninput` and `onkeydown` select click, edit and keydown.
  They bubble through the logical Document tree. Use `event.preventDefault()`
  to consume a key or prevent a link from opening.
  `event.target` stays fixed, `event.currentTarget` follows the listener
  and `event.stopPropagation()` stops further ancestors. Copy any
  borrowed event payload needed after the call.
  [Focus and blur](../tests/zui/bindings/field-focus/input.zui) use
  `onfocus` and `onblur` on buttons, fields, checkboxes, toggles, switches,
  selects, numbers, searches, links and list items. They run only on the target.
- `onactivate` handles activation of a field, search, number or list item.
  `onreject` handles an input refused by a field or search. Both bubble.
  A list can handle activation and selection on behalf of its rows.
- `onpointerenter` and `onpointerleave` run only on the target. If a
  [hovered row](../examples/maps/src/shell/PlaceRow.zui) can be destroyed,
  clear shared hover state in its Owner cleanup too.
- For [drag and drop](../tests/zui/bindings/pointer-drop/input.zui), set
  `draggable` to a UTF-8 string, as in `draggable="item:7"`. An empty
  string disables dragging. The GTK host uses a private in-process format
  so dropping an item on a field or search box does not paste its text.
  `ondrop` bubbles. Validate `event.data.drop.payload` before using it.

| Listener | Event payload |
| --- | --- |
| `onchange` on `select` or `split` | `event.data.change.index` holds the selected index or divider position. |
| `onchange` on `number` | `event.data.change.amount` is an `f64`. |
| `onchange` on `list` or `list_item` | `event.data.change.selected` gives the new state of the row in `event.target`. |
| `onchange` on `checkbox`, `switch` or `toggle` | `event.data.toggle` gives the checked state. |
| `ontoggle` on `popover` or `window` | `event.data.toggle` gives the open state. |

For a manual `ontoggle` close handler on a window or popover, check
`event.target == event.currentTarget` so a child's bubbling toggle cannot
close its parent. [Using `bind:open`](../tests/zui/bindings/bind-open/input.zui)
does this check for you.

### Two-way element bindings

Pass a writable handle to `bind:attribute={target}`. The control follows
the model and writes user changes back to it without echoing unchanged
values. Each binding handles only events targeting its own node. Setting
the same attribute twice, as in `open="true" bind:open`, is an error.

| Binding | Elements | Model value |
| --- | --- | --- |
| `bind:value` | `field`, `search` | UTF-8 text |
| `bind:checked` | `checkbox`, `toggle`, `switch` | `bool` |
| `bind:open` | `window`, `popover` | `bool` |
| `bind:position` | `split` | `u32` divider position |
| `bind:selected_index` | `select` | `u32` zero-based index |
| `bind:amount` | `number` | `f64` |
| `bind:group` | `toggle`, `checkbox` | One choice shared by the controls |

When the handle has the same name as the attribute, omit the assignment.
For example, `bind:position` means `bind:position={position}` in these
[bound controls](../tests/zui/bindings/bind-controls/input.zui).

```svelte
<split bind:position>
    <select choices={"Miles\nKilometres"} bind:selected_index />
    <number bind:amount />
</split>
```

For scalar and group bindings, use a writable signal or store field with
`get() !T`, `getUntracked() !T` and `set(T) !void`. The runtime also accepts
`read()` and `readUntracked()` guards in place of the two getters.

[Text bindings](../tests/zui/bindings/bind-value/input.zui) use guards
whose value exposes `slice()`. A custom text target supplies `read()`,
`readUntracked()` and `setSlice(bytes)`. Copy any input bytes you keep.

**Bind a value. Call back an intent.** To edit a derived value, pair a
`ReadSignal(T)` or `Memo(T)` with a `zui_rt.Callback(T)` that updates the
underlying model. Use `zui_rt.Bound(T).fromSignal(signal, sink)` or
`zui_rt.Bound(T).fromMemo(memo, sink)` as the writable handle. The
[amount setter](../tests/zui/bindings/bind-controls/run.zig) rejects
negative input with `error.BindingRejected` and caps large values at 10.
The control rereads the model after a write. If the callback's Owner
closes while the source remains readable, edits snap back to the current
value. For an action such as deleting a row, use an explicit callback.

[`bind:this={props.node.*}`](../tests/zui/bindings/bind-this/input.zui)
assigns the Document node at mount. It requires a braced destination
and works only on native elements.

### Choosing one value

Give each option the same writable handle and one braced `value={choice}`.
Here the `theme` handle stores an enum.

```svelte
<toggle bind:group={theme} value={.light}>Light</toggle>
<toggle bind:group={theme} value={.dark}>Dark</toggle>
```

Selecting an option writes its choice. Turning it off leaves the model
unchanged. Each option is checked when its choice equals the model, so
two options with equal choices are both checked. This is single choice
only. There is no Svelte-style array form for checkboxes.

The [choice expression](../tests/zui/bindings/bind-group/input.zui)
is reactive and runs again on selection, even in a reused keyed row.
Its value type must contain no pointers or slices, including in nested
fields. On these controls `value` belongs to `bind:group`. Do not combine
the binding with `checked`, `bind:checked` or a native `group` attribute.
GTK exposes a bound `<checkbox>` to assistive technology as a checkbox.
For radio button semantics, use `group="name"` with explicit handlers
instead of `bind:group`.

## Composition and lifetime contract

- Declare `pub const Props` in the script or omit it for an empty struct.
  The compiler reserves the `zui_` prefix, `State`, `mount` and, for a
  single window, `mountRoot`. The instance state contains `props`.
- A capitalized call such as `<SaveNotice {...props.notice} />` resolves an
  import. Component props receive explicit values or typed handles such
  as `ReadSignal`, `Memo` or `Field`. No implicit memo is created.
  Callback props carry component events. `bind:prop` opts into a writable
  child prop.
- Script initialization can call `owner.provideContext(value)` and
  `owner.useContext(T)` by exact Zig type. Instance fields, `props` and
  lexical row or snippet parameters are visible in markup. Free-name
  resolution must preserve member selectors, captures and shadowing.
- [`{@const name = expr}`](../tests/zui/blocks/const-tag/input.zui) binds
  a name for the rest of the current markup scope. For example,
  `{@const status = try sig.get()}` lets a button use `{status.text}`
  and `disabled={!status.active}`. Each consuming effect or handler
  evaluates the bindings it needs once per run, in dependency order.
  The tag adds no node, effect or memo.
- Deferred expressions such as
  `onclick={try remove(todo.id)}` execute at event time and capture the
  row's live handles. Never capture positions or pointers into movable
  storage.
- `{#if condition}…{:else if other}…{:else}…{/if}` and
  `{#each items as item, index (item.id)}…{:else}…{/each}` use comment
  anchors. The index is optional. The key is required. Reuse surviving
  row Owners and move attached nodes with same-parent `insert`. A stable
  block Owner owns each branch or row alongside its controller effect.
  Close the outgoing scope before destroying its range. Mount the new
  body untracked.
- `{#snippet name(args)}…{/snippet}` declares a reusable body.
  [`{@render name(args)}`](../tests/zui/blocks/live-arguments/input.zui)
  passes a thunk that reevaluates the argument list in the caller's scope
  when a dynamic parameter is read. Effects track those reads and
  deferred handlers get current values at dispatch. Keep arguments pure
  and use borrowed slices only during the current call.
- Merge `class="a b"`, `class={expr}` and `class:name={condition}` into a
  single class string. Keep GTK stylesheets in the host. Inline `style`,
  `style:` directives and `<style>` are diagnosed.

### Forwarding props

On components and native elements, [`{name}`](../tests/zui/syntax/shorthand/input.zui)
means `name={name}` and `bind:name` means `bind:name={name}`. Shorthand
requires a single plain Zig identifier. For a member access, write the
assignment explicitly, as in `title={props.card.title}`.

Use `{...expr}` to spread a struct into a component. Native elements
reject spreads. The struct can be the child's full `Props` or a subset
of its fields. Here `full` supplies [all props](../tests/zui/props/spread/input.zui).
The remaining arguments replace the ID, writable handle and callback.

```svelte
<Child {...full} id="preview" bind:selected {on_click} />
```

- Props apply from left to right. A later spread or named prop wins.
  Each explicit name may appear only once, including shorthand and
  bindings. A spread that would overwrite an earlier `bind:prop` is an
  error. Put the binding last to keep it.
- A component body supplies `children` last, overriding any spread
  `children`. Passing explicit `children` together with a body is an error.
  Spread `on_*` fields must already hold typed callbacks.
- Zig checks every spread field at compile time, even one later overridden.
  An [unknown field](../tests/zui/props/spread-unknown/zig-error.txt) error maps
  to the spread expression. After applying defaults, Zig reports
  [all missing required props](../tests/zui/props/spread-missing/zig-error.txt)
  at the component tag. Use the [source map](#build-and-diagnostics)
  to resolve the generated location.

**Each spread expression runs once at mount.** In a keyed `{#each}`,
replacing a row with the same key keeps the child mounted. A copied
title stays at its original value and borrowed slices can expire.
Spread stable handles so the child can read current values as the row
changes. The [row example](../tests/zui/props/spread/run.zig) shows
how a copied prop and a live body behave after replacement.

### Mounting from Zig

Generated modules import one concrete renderer via `@import("z_kit").native`
and share the application's [graph](../packages/reactive_graph/README.md)
and [stores](../packages/reactive_stores/README.md). If the only top-level
output is a [`<window>`](../tests/zui/syntax/window-root/input.zui),
`Component.mountRoot` makes it the root of an empty Document.
Top-level snippet declarations and `{@const}` bindings are allowed.
Commit before presenting the window.

```zig
try Component.mountRoot(try owner.child(), doc, props);
try doc.commit();
```

To insert a component into an existing tree, including a secondary
window, pass a parent and an optional insertion anchor.

```zig
const instance = try owner.child();
errdefer instance.deinit();
try Component.mount(instance, doc, parent, before, props);
```

The caller owns the tree. Supply a fresh Owner to either entry point.
Close the component Owner before destroying the corresponding nodes.
The compiler stages a single window as a detached tree and other components
in a fragment. On error the mount closes the Owner before discarding the
staged tree. A terminal cleanup failure is recorded in `doc.failure`.
Keep the Document alive through listener cleanup, then release the host
and Document before the Runtime. An in-flight named
handler pins its state until return. The registration owns its context
through the end of dispatch. Owner cleanup retires the exact listener.
Install `doc.hooks = @import("zui_rt").hooks(&runtime);` once per Document.
For a custom hook context call `zui_rt.settle(&runtime)` in your own settle
hook. Document flushes after the hook returns. Outside event dispatch,
call `doc.commitPending()` after the executor turn.

Callback props use `zui_rt.Callback(T)`, where `T` is the event payload
type. Pass a value capture and a function to `.init(owner, capture, handler)`.
The receiver calls `try callback.call(event)`. A `zui_rt.Snippet` uses
the same initialization pattern with a function taking the capture and
a `zui_rt.Mount`. Calling `try snippet.render(at)` mounts untracked under
`at.owner`. Both handles expire when the authoring owner cleans up or
closes. Calls then return `error.Disposed`. Capture handles by value and
keep the Runtime alive for the entire period of use.

## Build and diagnostics

`zig build zui` installs the native compiler. A build host runs it once
per input. [Build wiring](../src/zui/build_steps.zig) tracks the input
and two output files and stages them under `zui/<authored stem>.{zig,map}`
relative to the install prefix. Call `component.depend(&consumer.step)`
on **every** consuming compilation and import `component.module`. This
keeps the module path stable across watch updates. State, Props, mount,
effects and handlers are separate top-level declarations.

Both Maps builds discover `.zui` files recursively under `examples/maps/src`.
A file `src/shell/SaveNotice.zui` is available as `@import("shell/SaveNotice.zui")`
to the executable, tests and other components. Components in `shell/`
can also use `@import("SaveNotice.zui")`. Bare names select siblings first,
then files at the source root. The standalone build depends on the portable
`src` package so each graph owns its Maps build script exactly once.

By default, watch mode rediscovers components when you add, rename or
delete files. For faster edits to an existing set of components, run
`zig build --watch -fincremental -Dzui-watch-fixed` from either build
directory. It watches each known `.zui` input and keeps the incremental
compiler running. Restart the command after adding, renaming or deleting
a component. Test fixture discovery stays automatic.

Front-end errors use `path.zui:line:column: error: message` followed by
the source line and caret. Lines and UTF-8 byte columns start at one.
Zig type errors still name the generated file. Use the paired map to
resolve a generated position.

```sh
zig build zui test-zui -Dzui-filter=props/bad-text
zig-out/bin/zui --resolve zig-out/zui/tests/zui/props/bad-text/input.map 18:43
```

A `zui-map 1` header and authored path precede records of the form
`line:col-line:col line:col exact|start`. Generated ranges exclude their
end. The innermost range wins. An exact range preserves copied bytes.
A start range names the source responsible for synthesized code.
Unmapped scaffolding has no authored location.

### Adding a compiler case

Add a directory under `tests/zui/{syntax,props,bindings,blocks}/<case>/`
with `input.zui` and exactly one expected outcome.

| File | What runs |
| --- | --- |
| `expected.zig` | Byte comparison and compilation of the generated module. The default runner mounts with empty props. Supply `run.zig` with a Zig test importing `component` for custom props or behavior. Optional `expected.map` checks the sidecar. |
| `error.txt` | Exact front-end stderr and exit status 1. |
| `zig-error.txt` | A real failing Zig compilation with a reachable mount. Compare mapped error and note headers from the generated file. Foreign primary errors fail the case. |

For compilation and mapped type-error cases, add child files beside
`input.zui` or in subdirectories. The case directory acts as the source
root. The test runner imports `component` for the entry point and can
import children by their paths, for example `@import("Child.zui")`.

`zig build test-zui` discovers cases in sorted order. A filter matches
a substring of `<lane>/<case>` and must select at least one case.
`zig build test` runs the portable suite without GTK. The
[partitioning rules](PARTITIONING.md) require a concurrent two-worktree
trial before opening the compiler lanes. Application acceptance also
requires running Maps and checking the visible controls, scrolling,
zooming and reactivity.
