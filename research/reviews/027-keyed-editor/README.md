# Q027 second opinion

[Claude Fable 5.2 review](fable-5-2.md) · [Request](request.md) · [Q027](../../proofs/027-keyed-editor/README.md)

Claude Code reported `claude-fable-5-2` for the single review turn.
The response is preserved verbatim. The reviewer received the Q027 source,
README, tests, generated JS, fixture and driver, Q020 renderer, C host and
header, and excerpts from Svelte 5.62.0. It had no tools.

## Follow-up checks by Codex

I ran the three suggested [Zig regression cases](cases.zig) against a
disposable copy with Zig 0.17.1 in debug mode. The original five tests
passed. Two new cases failed and one aborted as predicted. These cases
are outside the Q027 build. The implementation remains unchanged.

| Case | Observation | Interpretation |
| --- | --- | --- |
| Mount a second list on the same model | The second list's first flush trips the reader assertion in [signals.zig](../../proofs/027-keyed-editor/signals.zig#L105). | The immediate conflict is on the collection source, before any title reads. The proof specializes each source to one reader. |
| Replace task 20, deliver an edit to its original field, then flush | Zig returns `error.StaleTask` from [setTitle](../../proofs/027-keyed-editor/signals.zig#L120). [Svelte](same-flush.mjs) retained the field and showed `New apples` in the model, field and label for both operation orders. | This deliberately steps outside the demo's flush-before-next-event assumption. The divergence is real. It does not establish that ordinary GTK input can trigger that ordering. |
| Remove and restore task 20 in separate flushes 10,000 times | The logical node table went from 15 to 40,015 entries. Seven signals remained live. Dispatch to the old field still failed correctly. | IDs reserve four more entries per restored row. This measures retained table size while running, not leaked widget allocations after shutdown. |

One correction to the review. Q027 already tests a pending edit followed by
removal in the same flush in [exercise](../../proofs/027-keyed-editor/tests.zig).
What it omitted was the same-key replacement ordering above.

## Repeat the checks

From the repository root, use a fresh scratch directory. The last command
intentionally exits unsuccessfully until the three cases are addressed.

```sh
work=$(mktemp -d)
review=research/reviews/027-keyed-editor
proof=research/proofs/027-keyed-editor
mkdir -p "$work/020-renderer" "$work/027-keyed-editor/reference"
cp research/proofs/020-renderer/{renderer.zig,zvelte_sdk.h} "$work/020-renderer/"
cp "$proof"/*.zig "$work/027-keyed-editor/"
cp "$proof"/reference/{moves.txt,editable-component.mjs,host.mjs,package*.json} "$work/027-keyed-editor/reference/"
cp "$review/same-flush.mjs" "$work/027-keyed-editor/reference/"
cat "$review/cases.zig" >> "$work/027-keyed-editor/tests.zig"
cd "$work/027-keyed-editor"
(cd reference && npm ci --ignore-scripts && node --conditions=browser same-flush.mjs)
(ulimit -c 0 && zig build test --summary all)
```
