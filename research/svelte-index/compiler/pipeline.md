# Compiler entry points and phase boundaries

Start at `compile` to follow a component from source to generated code. Use `compileModule` for a script containing runes without template markup.

- **Optional preprocessing.** The caller can run the asynchronous `preprocess` API first. Each group transforms markup, script, then style, consuming the previous result. The accumulator tracks dependencies, recalculates locations and combines source maps. `packages/svelte/src/compiler/preprocess/index.js:L340-L369` and `packages/svelte/src/compiler/preprocess/index.js:L67-L87`.
- **Parsing.** The component parser keeps stacks for open nodes and their child fragments. Its current parser function returns the next one, defaulting to the fragment reader. An unfinished stack can be recovered in loose mode. `packages/svelte/src/compiler/phases/1-parse/index.js:L100-L127` and `packages/svelte/src/compiler/phases/1-parse/index.js:L167-L186`.
- **Policy.** `compile` resets diagnostics, validates options and parses. File options enter before analysis. TypeScript nodes are removed before the analyzer runs. The module path has separate validation, analysis and transformation. `packages/svelte/src/compiler/index.js:L45-L57` and `packages/svelte/src/compiler/index.js:L85-L132`.
- **Output.** `transform_component` dispatches client or server generation, prints the program with source locations and merges maps. Setting `generate` to false still permits analysis and warnings. `packages/svelte/src/compiler/phases/3-transform/index.js:L19-L61`.

**Parser fixture.** Check how comments and a typed script retain distinct source spans in `packages/svelte/tests/parser-modern/samples/comment-before-script/input.svelte:L1-L4` and `packages/svelte/tests/parser-modern/samples/comment-before-script/output.json:L1-L35`.

**Porting caution.** The public modern AST discards internal metadata. For a Zig frontend, compare the tree handed to analysis separately from the public parser result. `packages/svelte/src/compiler/index.js:L202-L225`.
