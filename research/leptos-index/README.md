# Leptos graph and stores · Codex source index

Start with the [independent implementation sketch](plan.md) for the sequence or pick the question that brought you here.

| Entry | Use it when |
|---|---|
| [What does this subsystem do?](topics.md) | You know the Rust concept or want to investigate a Zig lifetime, thread or allocation risk. |
| [What should happen on the map?](themes.md) | You have an interaction to review, such as switching origin at equal coordinates or closing a window during a load. |
| [Where is this file covered?](coverage.md) | An upstream change names a file. Jump to the source and the note that explains it. |
| [Retrieval and limits](audit.md) | You need to check how the index was verified or maintain it after a release. |

## Scope

This scratch index is for [Leptos at the selected commit](https://github.com/leptos-rs/leptos/tree/5385e265e6affb527d3bffe77d8fe6f24803195d). All 107 files in the three directories are represented. The graph and stores comprise 71 source files, 25 separate test files and seven other files. Four more files cover the store derive companion. A citation within a note gives the path under the following project token-cache snapshot and an inclusive line range.

`repos/a71be8edcfd66b91eb9624f4/5385e265e6affb527d3bffe77d8fe6f24803195d/`

Use the main Z-Kit checkout’s local token-cache pointer to resolve that path, or open the matching version via the file ledger. The index targets the graph and stores themselves. Dependencies such as the executor and the rendering engine have their own implementations outside this inventory.

After [reciprocal review](../leptos-reviews/claude-on-codex.md), the source notes clarify stream cleanup, watch execution, batch scope, interrupted searches and consuming reads. The [final report](../leptos-port.md) supersedes the original implementation order.

The nine source notes each separate upstream observations, proposed Maps exercises and translation risks. Checkboxes in the ledger mean **source indexed**. Open review boxes mean **application evidence required**. No app or port has been built by this study. The [research goal](GOAL.md) records completion criteria and the [common brief](brief.md) fixes the independent assignments.
