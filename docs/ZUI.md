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
  A `list` takes `list_item` rows, each with one child at most.
  A `link` or `window` also accepts one child at most. A `window` or
  `popover` floats outside the normal layout and can belong to a column,
  row, grid, button, toggle or overlay. Use `open` to show it.
- The controls `switch`, `select`, `number`, `search` and `progress` take
  no children. Use `choices={"Miles\nKilometres"}` for newline-separated
  options and `selected_index="0"` for the first choice. A number accepts
  signed, finite `min`, `max` and `amount` values and a positive `step`.
  Use `fraction` for progress and `max_bytes` to limit field or search input.
- A `scroll` is at least as wide as its content. Give it a `min_width` to let
  it, and the window around it, become that narrow whatever is inside.
- A leaf `<surface kind="canvas" />` selects a registered drawing surface.
  The compiler maps `kind` to `surface_kind` and accepts that spelling too.
  Put controls and status labels in siblings inside an overlay.
- File-scope Zig declarations including an optional `pub const Props`.
  With no declaration, the compiler supplies an empty struct. Generated
  names use the reserved `zui_` prefix. The compiler owns `State` and
  `mount`. The current instance state contains `props`.
- Named event handlers such as `<button onclick={add}>Add</button>`.
  Declare `fn add(self: *State, event: ui.Event) !void` with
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

| Listener | Event payload |
| --- | --- |
| `onchange` on `select` or `split` | `event.data.change.index` holds the selected index or divider position. |
| `onchange` on `number` | `event.data.change.amount` is an `f64`. |
| `onchange` on `list` or `list_item` | `event.data.change.selected` gives the new state of the row in `event.target`. |
| `onchange` on `checkbox`, `switch` or `toggle` | `event.data.toggle` gives the checked state. |
| `ontoggle` on `popover` or `window` | `event.data.toggle` gives the open state. |

The compiler reports unsupported features at their authored sites. The
remaining language contract below guides the implementation lanes.

## Composition and lifetime contract

- A capitalized call such as `<SaveNotice saving={saving} />` resolves an
  import. Component props receive explicit values or typed handles such
  as `ReadSignal`, `Memo` or `Field`. No implicit memo is created.
  Callback props carry component events. `bind:prop` opts into a writable
  child prop. `bind:value` and `bind:checked` synchronize editable elements
  without echoing native changes. `bind:this` exposes a Document node.
- Script initialization can call `owner.provideContext(value)` and
  `owner.useContext(T)` by exact Zig type. Instance fields, `props` and
  lexical row or snippet parameters are visible in markup. Free-name
  resolution must preserve member selectors, captures and shadowing.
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
  body untracked. `{#snippet name(args)}…{/snippet}` declares a reusable
  body and `{@render name(args)}` invokes one.
- Merge `class="a b"`, `class={expr}` and `class:name={condition}` into a
  single class string. Keep GTK stylesheets in the host. Inline `style`,
  `style:` directives and `<style>` are diagnosed.

### Mounting from Zig

Generated modules import one concrete renderer via `@import("z_kit").native`
and share the application's [graph](../packages/reactive_graph/README.md)
and [stores](../packages/reactive_stores/README.md). The entry point takes
a fresh component Owner, Document, parent, optional insertion anchor and
typed props.

```zig
const instance = try owner.child();
errdefer instance.deinit();
try component.mount(instance, doc, parent, before, props);
```

Only the outer shell mounts the document root. The caller owns the tree.
Close the component Owner before destroying the corresponding nodes.
Mount stages nodes in a fragment. On error it closes the supplied fresh
Owner before discarding the staged tree. A terminal cleanup failure is
recorded in `doc.failure`. Keep the Document alive through listener cleanup,
then release the host and Document before the Runtime. An in-flight named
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
