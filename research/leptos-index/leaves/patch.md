# Store derivation and selective patches

Start here when an imported trip changes some fields while leaving local state intact. The Rust derives specify how to find and update fields. Their generated behavior is part of the comparison even if the Zig application uses no macros.

**Boundary.** The adjacent crate supplies two procedural derives and uses workspace build tasks. See `reactive_stores_macro/README.md:L1-L1`, `reactive_stores_macro/Cargo.toml:L12-L19`, `reactive_stores_macro/Makefile.toml:L1-L1` and `reactive_stores_macro/src/lib.rs:L13-L29`.

## Field derivation and schema agreement

Store generates accessors for compatible StoreField receivers, including nested models. Field ordinals come from declaration order. Named and tuple fields use the same numbering. A key selector produces a keyed projection, skip suppresses an accessor, and multiple modes are rejected. See `reactive_stores_macro/src/lib.rs:L237-L261`, `reactive_stores_macro/src/lib.rs:L275-L297` and `reactive_stores_macro/src/lib.rs:L376-L436`.

- [ ] **Maps review** — Use the same stop editor on a standalone search preview and a nested itinerary stop. Edit each title, reorder the itinerary and import changed coordinates. Compare the accessor path and patch path for each field in the debugger. Both must target the same reader using the library’s model description. A second per-screen list of paths could conceal a derivation error.
- **Zig risks** — Layout offsets can differ from declaration ordinals. Keep one description of projection and patch policy. Review generated types for accidental per-path duplication.

## Value changes, structure changes and publication

Patch silences the broad writer and records narrower notifications while the value is mutable. After the guard exits, structural triggers for the collections run first, then their ancestors, then value triggers. A direct keyed patch explicitly refreshes keys after notification. This specifies order, without promising a rollback transaction or one callback per field. See `reactive_stores/src/patch.rs:L42-L56`, `reactive_stores/src/patch.rs:L75-L103` and `reactive_stores/src/patch.rs:L129-L161`.

- [ ] **Maps review** — Import a shared revision that changes the trip title, drops a stop and moves another. Watch the list rebuild and its surviving details panel. Inspect the first subscriber to confirm it can already read the complete new model. Check that the list gets its structural notification before the title and row readers. Compare with applying the change directly to the stop list.
- **Zig risks** — Allocate notification storage safely while mutating owned values. Avoid retaining borrowed triggers across reentrant callbacks. Make error cleanup explicit where Rust drops a guard.

## Primitive values and floating point

Ordinary scalar and string patches notify on inequality. Float patches compare in total order. Distinct signs of zero differ while identical NaN bit patterns compare equal. See `reactive_stores/src/patch.rs:L222-L260`, `reactive_stores/src/patch.rs:L264-L284` and `reactive_stores/src/patch.rs:L774-L786`.

- [ ] **Maps review** — Open an elevation profile from a local track with missing samples. Reimport identical data using fresh string storage. Then change a zero elevation from positive to negative zero. Confirm the sample reader stays idle on identical missing samples and runs on the sign change even when the rounded label looks identical. Inspect the decoded values first. A loader that normalizes them leaves this behavior unproven.
- **Zig risks** — String slice identity is insufficient for content comparison. Preserve float bits through the chosen import path. Keep replaced text alive until dependent borrows end.

## Option, tuple and positional sequence patches

Presence changes notify the optional path. Two present values recurse at segment zero. Tuple elements and vector items recurse by position. A vector length change also notifies the containing path. See `reactive_stores/src/patch.rs:L317-L332`, `reactive_stores/src/patch.rs:L347-L385` and `reactive_stores/src/patch.rs:L691-L703`.

- [ ] **Maps review** — Import a route with an optional elevation profile. Change only the height in one distance-height pair while keeping length constant, append a sample, then remove the profile. Inspect the recorded patch paths. The first change should identify one tuple component, the second should include the vector and the third should reach the presence reader. Check the visible cursor, sample count and empty state after each step.
- **Zig risks** — Reallocation invalidates interior pointers. Dispose a removed optional payload exactly once. Own any path retained beyond traversal of a mutable scratch path.

## Keyed reconciliation of imported data

A vector patch rebuilds in incoming order and recursively patches matched items at known key paths. A previously unseen path can take the incoming value outright. Added keys with waiting readers receive a value notification. Hash and ordered maps have corresponding keyed implementations. Parent derivation consults existing key tables under the field’s own path. See `reactive_stores/src/patch.rs:L410-L449`, `reactive_stores/src/patch.rs:L452-L487`, `reactive_stores/src/patch.rs:L536-L578`, `reactive_stores/src/patch.rs:L632-L674` and `reactive_stores_macro/src/lib.rs:L756-L786`.

- [ ] **Maps review** — Merge a reordered itinerary containing a renamed stop and a new stop, then merge two saved-place collections, one keyed by ID and one ordered by name. Check preserved selection, changed labels and order appropriate to each container. Inspect whether an already observed stop recurses through its reserved path, while an unobserved trip also loads correctly. Credit only the container variants actually used.
- **Zig risks** — Move old values into new order without double-free on failure. Ensure keys outlive both collections. Duplicate visit keys are ambiguous, so make any rejection an explicit application policy.

## Skipped fields and custom patch policies

Skipped fields retain their old value and advance the ordinal. A custom patch closure runs only when incoming and current fields differ, then emits a value notification even if the closure normalizes the result back to the old value. The derive expects one closure with two parameters. See `reactive_stores_macro/src/lib.rs:L720-L754`, `reactive_stores_macro/src/lib.rs:L947-L971` and `reactive_stores/tests/patch_skip.rs:L11-L37`.

- [ ] **Maps review** — Import a saved trip with a different local preview handle and a padded name. Verify the open preview keeps its original resource, the name is normalized and the next field still updates. Import the normalized name again. Inspect the library patch policy to confirm equal input bypasses the custom action and that neither the importer nor the window manually restored the skipped handle.
- **Zig risks** — A skipped incoming resource may still require destruction. Avoid a normalized slice pointing into released import storage. Keep skipped ordinals in the path numbering.

## Enum variants and payload lifetimes

Variant accessors test the active tag and return optional projections. Same-variant patches recurse by field ordinal within the variant. A different tag replaces the whole value and notifies the enum path. Captured projections must recheck the tag, including for writes. See `reactive_stores_macro/src/lib.rs:L524-L552`, `reactive_stores_macro/src/lib.rs:L609-L637`, `reactive_stores_macro/src/lib.rs:L807-L848` and `reactive_stores_macro/src/lib.rs:L866-L905`. Compare `reactive_stores/tests/enum_patch.rs:L80-L96`, `reactive_stores/tests/enum_patch.rs:L120-L154`, `reactive_stores/tests/enum_subfield_paths.rs:L51-L82` and `reactive_stores/tests/enum_variant_absent.rs:L19-L54`.

- [ ] **Maps review** — In driving mode keep separate readers on toll preference and vehicle height. Patch only the height and inspect the toll reader for silence. Switch to walking and attempt an edit through the old height projection. Confirm no value changes or parent notification. Return to driving with a different vehicle. The saved path should resolve the new height. Separately verify the application rejects any previously queued edit from the retired panel.
- **Zig risks** — Never retain a pointer into a union across a tag change. Release only the formerly active payload. A refused write must silence its parent guard before returning.
