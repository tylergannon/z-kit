> **Independent draft by Claude.** Preserved for comparison. Read [Codex’s corrections](../codex-on-claude.md) and the [joint synthesis](../../leptos-port.md) before adopting its claims. Source paths are portable. Use the [checked file ledger](../../leptos-index/coverage.md) for exact ranges.

# Source map — `reactive_stores` (0.5.0-rc2) and `reactive_stores_macro` (0.5.0-rc2)

Repo `a71be8edcfd66b91eb9624f4` @ `5385e265e6affb527d3bffe77d8fe6f24803195d`.
Depth: **F** full; **P** key ranges + outline; **O** outline only.

## `reactive_stores/`

| Leaf | File | Depth | Responsibility and key lines |
|---|---|---|---|
| RS-01 | `Cargo.toml` L1–42 | F | Features `serde`, `slotmap`. Deps: `guardian`, `itertools`, `or_poisoned`, `paste`, `reactive_graph`, `rustc-hash`, `reactive_stores_macro`, `send_wrapper`, `indexmap`. |
| RS-02 | `Makefile.toml` (1 line) | F | Extends shared cargo-make config. |
| RS-03 | `README.md` L1–16 | F | "Changes to parents will notify their children, but changing one sibling field will not notify any of the others, nor will it require diffing" (L10–12). |
| RS-04 | `src/lib.rs` L1–1540 | F | Docs L4–240 (implementation notes on index paths L204–240); `TriggerMap` L294–326; `StoreFieldTrigger {this, children}` L298–309; `FieldKeys` L329–446 (`new` L340, `get` L370, `slot` L375, `slot_or_insert` L382, `update` L398–435); `KeyMap` L451–580 (`with_field_keys` — initialises outside the write lock — L505–545; `with_existing_field_keys` L557); `ArcStore` L588–701 (`Write` L669–687, `Track` L689, `Notify` L695–701); `Store` L712–896; tests L898–1539. |
| RS-05 | `src/store_field.rs` L1–262 | F | `StoreField` trait L17–133: `track_field` L51–66 (track `this` + `children` at own path, and `this` of every ancestor); `triggers_for_path` L86–112 (own `this` + `children`, plus each ancestor's `children`, returned root-first); `ArcStore` impl L135–204 (`get_trigger_unkeyed` L151–176, `writer` L194–198); `Store` impl L206–261. |
| RS-06 | `src/path.rs` L1–89 | F | `StorePath`: growable sequence of path segments with `push`, `pop`, `replace_last`; hashable key for the trigger map. |
| RS-07 | `src/subfield.rs` L1–275 | F | `Subfield` L21–31 (parent, segment, read lens, write lens as plain fn pointers); `new` L56; `new_variant` (adds `is_present` predicate) L78; `StoreField` L92–157 (writer takes parent writer *untracked* so only this path notifies, L141); `Notify` L184; conversions to `Signal`/`MaybeProp` L243–274. |
| RS-08 | `src/keyed.rs` (~1500 lines) | P | `KeyedIterable` L29–71; `KeyedAccess` L84–133; `KeyedSubfield` L140–151; `StoreField` L203–255; `latest_keys` L266; `path_at_key` L272; `at_key` L294; `KeyedSubfieldWriteGuard` L300–399 (**drop order: release inner guard → `update_keys` → notify** L383–398); `AtKeyed` L511; `resolve_index` L594–615; `index_is_current` L619–638; `StoreField for AtKeyed` L641–751; `update_keys` L869–886; `IntoIterator` L889–923; `StoreFieldKeyedIter` L926–962. Read: L138–399, L556–751, L856–963. In-file tests: L1082, L1171, L1208, L1306, L1420, L1442, L1493. |
| RS-09 | `src/iter.rs` | P | `AtIndex` L26; `StoreField` L65–137 (out-of-bounds reads as `None`, L105 and L123); `StoreFieldIterator` L223–261; `StoreFieldIter` L264–305. Read L60–138, L220–309. Tests L321, L343. |
| RS-10 | `src/option.rs` | P | `OptionSubfield` L28; `StoreField` L67–133; `OptionStoreExt` {`unwrap`, `invert`, `map`, `map_untracked`} L215–289. Read L64–133, L213–290. Tests L320, L386, L457, L579. |
| RS-11 | `src/deref.rs` | O | `DerefField` L19–40; `DerefedField` L52; impls L58–167. |
| RS-12 | `src/len.rs` L1–218 | F | `Len` trait: reactive length of a collection field. |
| RS-13 | `src/patch.rs` L1–788 | F | `Patch` L27–57; keyed patch L59–104; `PatchNotification {Value, Structure}` L108; `PatchNotifications` L122–162; `PatchField` L165; `PatchFieldKeyed` L193; primitive impls L222–304 (floats compared with total ordering L241–264); `Option` L306; `Vec` L336; keyed `Vec` L390; `HashMap` L491; `BTreeMap` L582; tuples L678–759; test L774. |
| RS-14 | `src/field.rs` | O | `Field` (arena handle to erased field) L26; `StoreField` L48–95; conversions L97–209; test L315. |
| RS-15 | `src/arc_field.rs` | P | `ArcField` L26–44 (ten ref-counted closures capturing the concrete field); `StoreFieldReader` L58; `StoreFieldWriter` L74; `from_field` L143–196; conversions L199–258; trait impls L296–345. Read L20–199. Tests L376, L394, L414, L450. |
| RS-16 | `src/slotmap.rs` | O | `KeyedIterable`/`KeyedAccess` for slotmap containers L4–78; tests from L83. Optional feature. |
| RS-17 | `src/serde.rs` | O | L8–34; optional feature. |
| RS-18 | `src/signal_or_fn.rs` | O | L14–126; store fields participate in the graph crate's "signal or fn" abstraction. |

### Unit tests inside `src/lib.rs` (RS-04, names and lines)

`mutating_field_triggers_effect` L981 · `other_field_does_not_notify` L1014 · `parent_does_notify` L1045 · `changes_do_notify_parent` L1074 · `iterator_tracks_the_field` L1107 · `patching_only_notifies_changed_field` L1144 · `…_with_custom_patch` L1192 · `notifying_all_descendants` L1255 · `changing_parent_notifies_subfield` L1345 · `changing_parent_notifies_unkeyed_child` L1408 · `writing_unkeyed_element_does_not_notify_sibling` L1448 · `untracked_write_on_subfield_shouldnt_notify` L1483 · `subfield_converts_into_maybe_prop` L1519.

### Unit tests inside other `src/` files

| File | Tests (line) |
|---|---|
| `keyed.rs` | `keyed_fields_can_be_moved` L1082; `untracked_write_on_keyed_subfield_shouldnt_notify` L1171; `btree_keyed_fields_can_be_moved` L1208; `hashmap_keyed_fields_can_be_moved` L1306; `non_usize_keys_work_for_vec` L1420; `nested_keyed_subfields_dont_deadlock_on_first_iter` L1442; `patching_keyed_field_only_notifies_changed_keys` L1493 |
| `iter.rs` | `out_of_bounds_index_reads_as_none_without_panicking` L321; `in_bounds_index_still_reads` L343 |
| `option.rs` | `substores_reachable_through_option` L320; `mapping_over_optional_store_field` L386; `patch` L457; `unwrap_reads_as_none_after_option_is_cleared` L579 |
| `arc_field.rs` | `arc_field_reports_disposal_of_underlying_store` L376; `local_store_with_non_send_payload_can_be_erased` L394; `conversions_preserve_caller_location` L414; `erased_guards_preserve_notifications_and_untracking` L450 |
| `field.rs` | `write_is_available_for_non_default_storage` L315 |
| `patch.rs` | one test L774 |

### Integration tests (`reactive_stores/tests/`) — names and lines only; bodies not read

| Leaf | File | Tests (line) |
|---|---|---|
| RST-01 | `enum_patch.rs` | `same_variant_patch_only_notifies_changed_field` L38; `cross_variant_patch_replaces_and_notifies` L99; `unnamed_variant_patches_in_place` L142 |
| RST-02 | `enum_subfield_paths.rs` | `writing_one_variant_field_does_not_wake_sibling` L36 |
| RST-03 | `enum_variant_absent.rs` | `named_payload_is_absent_until_its_variant_returns` L19; `refused_old_payload_write_does_not_wake_the_store_reader` L34 |
| RST-04 | `iter_unkeyed_whole_set.rs` | `iter_unkeyed_follows_a_whole_set` L18; `keyed_iter_unkeyed_follows_a_whole_set` L36; `iter_unkeyed_follows_its_own_field_but_not_a_sibling` L54 |
| RST-05 | `parent_patch_removal.rs` | `removing_a_row_does_not_rerun_another_rows_reader` L34; `reordering_rows_does_not_rerun_row_readers` L46; `inserting_a_row_does_not_rerun_existing_row_readers` L66; `removing_a_row_does_not_rerun_its_own_reader` L85; `collection_readers_still_see_structural_changes` L98; `a_changed_row_still_reruns_its_reader_alongside_a_removal` L137 |
| RST-06 | `parent_write_keyed.rs` | `parent_write_removing_earlier_sibling` L75; `parent_write_reordering_keeps_handles_pointing_at_right_element` L92; `parent_write_then_write_through_keyed_handle` L109; `parent_write_removing_the_item_itself` L125; `grandparent_write_with_nested_keyed_fields` L140; `parent_write_under_effects` L158; `parent_set_notifies_nested_keyed_field` L192; `parent_write_on_map_keyed_field` L227 |
| RST-07 | `patch_keyed.rs` | `patch_updates_keyed_rows_that_were_read` L61; `patch_updates_keyed_rows_never_read` L73; `patch_runs_only_the_readers_of_the_row_that_changed` L88 |
| RST-08 | `patch_keyed_added.rs` | `a_row_that_leaves_and_returns_reads_its_new_value` L49; `…through_a_keyed_patch…` L61; `a_row_that_returns_after_its_list_was_iterated_reads_its_new_value` L73; `a_key_that_arrives_wakes_the_reader_waiting_for_it` L87; `a_row_removed_by_a_write_and_returned_by_a_patch_reads_its_new_value` L98; `a_new_key_does_not_take_over_a_removed_keys_slot` L111; `adding_a_key_does_not_rerun_readers_of_other_keys` L128; `a_map_entry_that_leaves_and_returns_reads_its_new_value` L150 |
| RST-09 | `patch_keyed_key_map.rs` | `parent_patch_changes_a_row_read_only_by_key` L27; `keyed_patch_changes_a_row_read_only_by_key` L42; `parent_patch_moving_a_keyed_row_keeps_its_inner_rows_reachable` L78; `parent_patch_changing_a_moved_rows_inner_row` L104; `parent_patch_reaches_inner_rows_when_segments_and_indices_differ` L128; `keyed_patch_reaches_the_nested_list_of_a_row_added_by_set` L184; `…added_by_patch` L189 |
| RST-10 | `patch_keyed_order.rs` | `removed_row_that_reads_an_earlier_sibling_field_does_not_run` L95; `removed_rows_of_two_lists_that_read_the_whole_store_do_not_run` L113; `row_removed_by_patching_the_list_itself_does_not_run` L139; `changed_row_is_notified_if_keys_update_while_notifying` L159 |
| RST-11 | `patch_skip.rs` | `skip_field_is_not_patched` L19 |
| RST-12 | `track_ancestors.rs` | `deref_field_follows_a_whole_set` L24; `deref_field_follows_a_parent_set` L47; `deref_field_does_not_follow_a_sibling` L67; `arc_field_iter_unkeyed_follows_a_whole_set` L90; `field_iter_unkeyed_follows_a_whole_set` L102 |

These test names are the most precise statement available of the keyed/patch contract. They read as regression tests for subtle bugs; each is a candidate acceptance case.

## `reactive_stores_macro/`

| Leaf | File | Depth | Responsibility and key lines |
|---|---|---|---|
| RM-01 | `Cargo.toml` L1–23 | F | Proc-macro crate; deps `convert_case`, `proc-macro2`, `quote`, `syn`. |
| RM-02 | `README.md` (1 line) | F | Title only. |
| RM-03 | `Makefile.toml` (1 line) | F | Extends shared config. |
| RM-04 | `src/lib.rs` L1–986 | F | See below. |

### What the derives generate (RM-04)

**`#[derive(Store)]`** (`derive_store` L13–20; `Model::expand` L204–264)

* Emits a trait named `<Type>StoreFields` (L214) and a blanket impl of it for *every* `StoreField` whose value is `<Type>` (L250–261). So accessors work on the root store, on any subfield, and on erased fields alike.
* **Struct field** (`field_to_tokens` L364–443): method named after the field (tuple fields: `field0`, `field1`… L376–381) returning `Subfield<Parent, Type, FieldTy>` built with `Subfield::new(self, idx.into(), |p| &p.f, |p| &mut p.f)` (L427–436). **Path segment = declaration index of the field.**
* `#[store(key: K = |item| …)]` (parsed L187–202): method returns `KeyedSubfield<Parent, Type, K, FieldTy>` built with the key function plus the same two lenses (L393–412).
* `#[store(skip)]`: no accessor emitted (L414). More than one mode on a field is a compile error (L416–423).
* **Enum variant** (`variant_to_tokens` L446–650): method named the snake_case of the variant (L458–459) returning `bool`; it reads the field, *tracks it*, and matches the variant (L468–476, L490–498, L570–578). For each payload field, a method `<variant>_<field>` (named) or `<variant>_<index>` (unnamed) returning `Option<Subfield<…>>`: tracks, checks the variant, and if matched builds `Subfield::new_variant(self, segment, is_present, read, write)` (L524–553, L609–638). **Segment = index of the field within its variant** (L511–513, L593) so sibling payload fields have distinct paths. The lenses panic with "accessed an enum field that is no longer matched" if called on the wrong variant (L540, L547); the `is_present` predicate exists so the library can refuse instead of reaching that panic.
* Unit structs and unions are rejected (L145–149, L164–169).

**`#[derive(Patch)]`** (`derive_patch` L22–29; `PatchModel::expand` L705–932)

* Emits `impl PatchField for <Type>` with `patch_field(&mut self, new, path, notify, keys)` (L917–929).
* **Struct:** clone path, push segment 0, then for each field in declaration order apply one of four behaviours and advance with `replace_last(idx + 1)` (L801–805):
  * `#[store(skip)]` → field untouched, only the segment advances (L735–740).
  * `#[patch(|this, new| …)]` → if `new != old`, run the user closure and notify `Value` on that field path (L741–753). Exactly one closure with exactly two parameters (L934–972).
  * `#[store(key …)]` → `PatchFieldKeyed::patch_field_keyed` with a path resolver that consults *existing* field keys only (`with_existing_field_keys`, L768–774) — the comment at L763–767 explains that creating an empty key set here would later be mistaken for a complete one; if structure changed, notify `Structure` on the field path (L780–785).
  * default → recurse via `PatchField::patch_field` (L789–798).
* **Enum:** match `(self, new)`; same variant → patch each payload field with segment = index within variant (L832–848, L866–881), mirroring the `Store` derive numbering (comment L808–811); unit same-variant → nothing (L815–820); different variant → replace whole value and notify `Value` on the enum's own path (L898–904).

## Coverage checklist

- [x] reactive_stores manifests + README
- [x] src/{lib,store_field,path,subfield,patch,len}.rs (full)
- [~] src/{keyed,iter,option,arc_field}.rs (partial); src/{field,deref,slotmap,serde,signal_or_fn}.rs (outline)
- [~] tests/: all 12 files indexed by test name/line; bodies not read
- [x] reactive_stores_macro: all four files full
