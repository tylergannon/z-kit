# Browser input selection and caret restoration during a validated edit

Use the DOM `bind:value` implementation to design a native editing test. Its selection policy lives in the browser binding helper.

- **Compile the assignment.** `BindDirective` accepts an explicit getter and setter or visits a synthesized assignment. It dispatches select and input bindings separately. Attribute updates normally precede binding setup. `packages/svelte/src/compiler/phases/3-transform/client/visitors/BindDirective.js:L21-L67` `packages/svelte/src/compiler/phases/3-transform/client/visitors/BindDirective.js:L173-L187` `packages/svelte/src/compiler/phases/3-transform/client/visitors/BindDirective.js:L276-L286`
- **Track the edit's origin.** The input listener clears reactive context, sets the parsed value and remembers the active batch. A render effect avoids echoing that batch into a focused field. It also handles equivalent numbers and incomplete dates. `packages/svelte/src/internal/client/dom/elements/bindings/shared.js:L41-L76` `packages/svelte/src/internal/client/dom/elements/bindings/input.js:L18-L39` `packages/svelte/src/internal/client/dom/elements/bindings/input.js:L80-L116`
- **Recheck after a tick.** If validation changed the value, save selection offsets, write the replacement and restore the selection with a bounded end. A collapsed caret at the end follows a longer replacement to its new end. This path has no explicit IME composition guard. `packages/svelte/src/internal/client/dom/elements/bindings/input.js:L39-L63`
- **Follow row identity.** When `bind:this` changes position, clear the previous binding only if it still references this instance. `packages/svelte/src/internal/client/dom/elements/bindings/this.js:L42-L57`

Start with the fixture that clamps 101 to 100. Add a composing input method, a middle selection and a subsequent keystroke on each native host. `packages/svelte/tests/runtime-runes/samples/bind-value-state/_config.js:L8-L26`
