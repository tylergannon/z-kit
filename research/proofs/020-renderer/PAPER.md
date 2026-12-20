# Preserving keyboard focus across native row moves

*An experimental evaluation of Svelte’s renderer interface in Zig and GTK 4*

## Abstract

A list can display every item in the correct order and still send the next keystroke to the wrong place. We investigated whether Svelte’s custom renderer interface could express native updates while preserving an ongoing edit. One handwritten Zig application exercised five interactions through an in-memory tree and a GTK 4 host. Moving an existing row in place preserved editor identity, text, selection bounds and keyboard focus. Detaching and reinserting the row in one batch preserved selection bounds but lost focus. For these examples, the existing insertion operation carried enough information. The results suggest that the host’s translation matters for focus.

## Research question

Z-Kit aims to let developers describe an interface once and use native controls on each platform. A consequential design decision is whether the shared renderer needs explicit operations for moving rows and managing the text cursor. Each addition would impose obligations on future platform implementations and on the compiler that produces application code.

Svelte already assigns meaning to node identity. Its experimental renderer contract says that inserting a node already present in the tree moves that node.[1] We asked whether a Zig application could rely on this distinction while leaving native editing behaviour to the host. We considered the design insufficient for the examples if application code needed a GTK branch, a dedicated move command or a cursor adjustment to pass the interaction checks.

## Implementation

We represented all 19 required operations in Svelte’s public renderer type.[2] The Zig implementation stores elements, text, comments and fragments in a logical tree. Each node receives a stable integer identifier. Queries read that tree synchronously, including changes awaiting delivery. Comments mark insertion points without creating widgets. Inserting a fragment transfers its children in order and empties the fragment. We used explicit property updates and event handlers, leaving automatic dependency tracking and template compilation outside the scope of the study.

With no host attached, this tree serves as the reference implementation. With GTK attached, the same code sends one batch of visible changes per commit through a C interface. The host converts a placement before an anchor into a placement after the preceding visible sibling. For an existing child of the same box, GTK provides an operation that changes position in place.[3]

## Experimental design

We ran Zig 0.17.1 and GTK 4.24.2 on x86-64 Linux. A private headless Sway compositor hosted the window. We used Cairo for rendering and disabled accessibility during these runs. A shared script specified the actions and expected results in both configurations.[4] The reference adapter inspected logical nodes. The GTK adapter read text, widget addresses, child order, visibility and control sensitivity directly from GTK after drawing. This distinction let us detect disagreement between the application’s bookkeeping and the displayed controls.

The script incremented a counter twice, edited and cleared a live preview, toggled a conditional panel and checked a nested summary after updates made while visible and hidden. It also edited the last of three keyed tasks, moved it to the front in two steps and wrapped it back to the end. We checked each intermediate order and compared the editor address and task titles after the round trip.

A separate test inserted “Fresh ” before “Wash apples” in the second editor, focused it and selected characters at offsets one through three. We activated the move button by emitting its signal, avoiding a pointer click that might itself transfer focus. The comparison run prepared the same row and selection, then explicitly removed and reinserted the row at the front. Both operations in the comparison reached GTK together.[5]

## Findings

All five examples passed in both configurations. Seven reference tests passed in debug and optimized builds, including allocation failure checks. Five native tests passed with GLib warnings configured as fatal. The Zig testing allocator reported no leaks. GTK’s internal allocations were outside that measurement.

The two ways of moving a row produced the same first item. Only the in-place move retained keyboard focus. The detached editor still reported the expected selection bounds. Checking the selection alone would therefore have missed the failure. The comparison also shows why collecting operations into one batch cannot by itself preserve editing behaviour. GTK still executes the individual instructions inside that batch.

## Text editing

A separate keyboard experiment sent “red pear” through Wayland using wtype, moved the cursor left four times and inserted “x”. The entry and preview both displayed “red xpear”, with the cursor at position five. The host skipped writing a value already present in the field.

We then replaced the entry’s contents with “RED XPEAR” from code. In the initial implementation, GTK moved the cursor to zero. After we restored character offsets for replacements of equal character count, the cursor stayed at five. GTK emitted two synchronous change notifications during replacement. The host suppressed both before they reached application handlers. A further test preserved selection bounds when replacing “cafe” with “café”, whose UTF-8 encoding occupies an additional byte.[5]

## Interpretation and limits

The experiment establishes feasibility for a small vocabulary of controls. We restricted attribute values to strings, booleans, signed integers and explicit null in the reference tree. GTK accepts a smaller set of properties. It rejected a second direct child on a button at commit time. Event handlers receive a target, name and string payload. The prototype omits capture, passive listeners and mixing renderers.

Both configurations share the logical tree and handwritten application. They can therefore share errors. The comparison used separate runs with different preceding interactions. We tested three persistent rows in a box. A scrolling list that assigns the same widget to different records introduces a separate identity problem. Detached nodes remain allocated until teardown. We measured neither long-running memory consumption nor latency. Equal character counts also provide no general rule for preserving edits during input method composition.

## Conclusion

Retain Svelte’s insertion semantics for the next prototype. Require native tests to check focus separately from order and selection. The next experiment should repeat the focused move on a recycled row and verify which record receives the next keystroke. That observation would help determine whether widget reuse requires additional information at the renderer boundary.

## References

1. Svelte. [Custom renderers, The tree](https://svelte.dev/docs/svelte/custom-renderers#Writing-a-renderer-The-tree).
2. Svelte. [The Renderer type](https://svelte.dev/docs/svelte/svelte-renderer#Renderer).
3. GTK Project. [GtkBox.reorder_child_after](https://docs.gtk.org/gtk4/method.Box.reorder_child_after.html).
4. Z-Kit Q020. [Shared scenario](scenario.zig) and [reference tests](tests.zig).
5. Z-Kit Q020. [GTK probes](gtk.zig), [native host](gtk.c) and [keyboard driver](headless.py).
