# Native navigation and lifetimes

**Proposal.** Give each navigation context a reactive, typed destination.
Layouts observe that state and decide which children to mount. The application
can keep working while every view of a particular document is closed.

## Follow an unsaved document

An editor has an unsaved document open in the left pane. The user opens the
same document in the right pane, changes its title, starts a save, then
switches the right pane to project activity.

| Step | Application | Navigation | Presentation |
| --- | --- | --- | --- |
| Open in a second pane | Keep one live document and undo history | Set the right pane's destination to the document handle | Mount a second editor with its own cursor and scroll position |
| Rename | Apply the rename once | Keep both destinations | Update both titles through subscriptions |
| Save | The workspace owns the pending write | Keep both destinations | Both panes observe progress |
| Switch the right pane | Continue saving | Push activity onto that pane's history | Dispose the right editor's scope and mount activity |
| Save completes | Record the saved revision | No navigation required | The left editor observes completion |
| Go back | Resolve the handle against the current store | Restore the previous destination if still valid | Mount an editor against the current document |

This case gives us a useful test. The entire navigation sequence should work
with an in-memory store, a controllable save operation, and a recording renderer.
The only I/O in a real run is whatever the save implementation requires.

## Who owns what?

| Owner | Examples | Release policy |
| --- | --- | --- |
| Application or workspace | Documents, undo history, database, synchronization, pending saves | Domain policy decides when a document may close or a service may stop |
| Navigation context | Selected destination, history, pane configuration, optional scroll restoration | Closing a pane releases its navigation state |
| Presentation scope | Bindings, effects, renderer nodes, focus, private buffers | Removing the mounted subtree tears down that scope |

A history entry can hold a non-owning handle. Going back must detect a closed
document even if its slot has since been reused. A durable ID can support
reopening a saved document. An unsaved buffer may have only a live handle.
Deep links and session restoration encode the destinations that have a stable
external identity.

## Layouts and identity

Start with a typed union per context. A build tool could later derive these
types from a directory of layouts and pages.

```zig
const Destination = union(enum) {
    files: ProjectId,
    activity: ProjectId,
    editor: DocumentHandle,
    settings,
};
```

An outlet observes its context and matches the requested layout chain against
the mounted one. Compare both the layout type and its instance key. Preserve
the common prefix, dispose the outgoing suffix, and mount the new suffix.

- **Files to Activity in project 42.** Keep the project layout, sidebar, and
  subscriptions. Replace the page scope.
- **Activity in project 42 to Activity in project 57.** A layout keyed by
  project ID gets a fresh scope. Its local selections belong to the old project.
- **Open project 42 in another window.** Give the window its own layout
  instance, focus, and history. Both windows can observe the same project.

Choose a key for each piece of state that should reset together. A filter
change can update a signal inside a retained page. A tab that promises to
preserve a live editor must deliberately retain its scope or store enough
state to reconstruct it.

The navigation context handles history, guards, and destination changes. Each
host maps its own inputs to those actions, such as terminal keys, desktop menu
commands, or an OS deep link. A rejected navigation leaves the current
destination and history intact.

## Where data comes from

For resident data, a derived computation can read a project ID from navigation
and look up the corresponding entry in an observable store. Both reads must
participate in tracking. A rename in another window then updates the title
even when the destination stays fixed.

For asynchronous work, a resource can expose an observable state such as
`idle`, `loading`, `ready`, or `failed`. The resource owner chooses when to
fetch, deduplicate, cache, retry, or cancel. Tag each completion with the
resource identity and revision so an old result cannot overwrite a newer edit.

Disposing a view releases its subscription. A private preview can cancel
its pending decode. A workspace save can finish with zero observers. Test
both cases, including a completion that arrives after its original view has
been destroyed.

This gives us the useful part of nested route loading, where a parent can
provide data to its children. The [signals runtime](zig-ui.md) already
supplies observation and cleanup. The [Web application](shared-code.md)
handles its own network, session, and browser lifecycle.
