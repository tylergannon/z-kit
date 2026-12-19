# What Web and Native should share

**Proposal.** Design Web and Native around their own application lifetimes.
Share a Zig implementation when independent designs would give it the same
inputs, invariants, failure behavior, and ownership rules.

Web has a browser and a server with separate lifetimes and authority. Browser
state can survive many interactions. Server state may belong to a process,
tenant, session, or individual request. Crossing that boundary requires a
protocol and an explicit decision about what the server can trust.

Native can keep a live domain model, multiple windows, and background services
in one process. A local action can call a Zig function on a live value.
Network protocols enter the design when a service actually lives elsewhere.

## One rename, two ways to invoke it

Suppose the editor in the [navigation proposal](native-navigation.md) lets
someone rename a document. Put the rule for valid titles and the transition
from one document revision to the next in the domain. Both callers should
get the same result for an empty title or a stale base revision.

| Responsibility | Web | Native |
| --- | --- | --- |
| Locate the document | Decode a durable ID and revision from a remote call | Resolve a live handle in the workspace |
| Establish authority | Authenticate the session and check access on the server | Apply workspace policy locally. A remote service checks authority again on sync |
| Apply the change | Call the shared Zig rename operation | Call the same Zig operation |
| Commit | Persist within the server's transaction and encode the result | Commit the local edit, record undo, and notify observers |
| Show the result | Reconcile browser state with the server result | Update all subscribed views, including other windows |

The domain can return a typed change or a domain error. Each caller owns
transaction boundaries, recovery, and presentation. A conflict might become
a remote error on Web or open a merge view during native synchronization.

## Where a single implementation earns its keep

| Candidate | Share when | Leave to each platform |
| --- | --- | --- |
| Domain types, validation, calculations, state machines | The same examples and counterexamples define correct behavior | Input acquisition, authorization context, persistence, user feedback |
| Parsers, formatting, codecs, schema generation | Both callers consume the same format and version | Transport, buffering limits, response envelopes |
| Database drivers, queries, synchronization | Schema, protocol, and consistency rules coincide | Connection lifetime, caching, retry and eviction policies |
| Signals and resources | Zig callers need the same dependency tracking, invalidation, and disposal semantics | Scheduling and scope ownership for a request, workspace, or window |
| Build tools | Both need the same source locations, type metadata, diagnostics, or asset processing | Component lowering, route discovery conventions, dev server, hot reload |

Keep `devalue` and the JSON codec as external Zig packages. A native tool can
use a codec whenever it speaks that format. A local domain call can pass a
value directly. Selected portable domain functions can also compile to
`wasm32-freestanding` when the browser benefits from running them locally.

## Where independent implementations fit

- **Components and rendering.** Svelte compiles browser components and owns
  the DOM. [`zig-ui`](zig-ui.md) compiles native bindings and emits operations
  for custom renderers. A Zig service could use the signals library while
  browser reactivity stays with Svelte.
- **Routing and data.** SvelteKit owns browser history, URL matching, server
  loading, and hydration. Native outlets observe typed destinations, preserve
  keyed layouts, and support several independent histories at once. A common
  deep-link grammar can justify a shared parser.
- **Application lifecycle.** Web must manage requests and sessions across a
  trust boundary. Native owns workspace services, thread handoff, view disposal,
  and resource observation. A shared request object would force an unsaved
  document to acquire a wire identity just to open in another pane.
- **Development loop.** Aim for familiar project commands and diagnostics.
  Vite and native host/guest reload each own how code changes reach a running UI.

## A test for future extractions

Write a representative call site for each platform. Can the same Zig tests
specify the result, who owns it, and what happens on cancellation or failure?
Can both callers use the API without fabricating a session, a request, a
window, or a renderer? If so, extract the smallest useful library. If the
answers differ, keep the policies with their callers and revisit the common
mechanism once both implementations exist.
