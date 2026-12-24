> **Independent draft by Claude.** Preserved for comparison. Read [Codex’s corrections](../codex-on-claude.md) and the [joint synthesis](../../leptos-port.md) before adopting its claims. Source paths are portable. Use the [checked file ledger](../../leptos-index/coverage.md) for exact ranges.

# Source map — `reactive_graph` (0.3.0-rc2)

Repo `a71be8edcfd66b91eb9624f4` @ `5385e265e6affb527d3bffe77d8fe6f24803195d`. Paths relative to `reactive_graph/`.
Depth: **F** = read in full; **P** = key ranges read plus item outline of the rest; **O** = item outline with line numbers only.

## Manifests and crate root

| Leaf | File | Depth | Responsibility and key lines |
|---|---|---|---|
| RG-01 | `Cargo.toml` L1–72 | F | Deps: `any_spawner`, `or_poisoned`, `futures`, `pin-project-lite`, `rustc-hash`, `slotmap`, `thiserror`, `guardian`, `async-lock`, `send_wrapper`, `indexmap`, `paste`; optional `serde`, `tracing`, `hydration_context`, `subsecond`. Features L49–57: `nightly`, `serde`, `tracing`, `hydration`, `effects`, `sandboxed-arenas`, `subsecond`. |
| RG-02 | `Makefile.toml` (1 line), `build.rs` L1–9, `README.md` L1–70 | F | Makefile extends `../cargo-make/main.toml`; build script sets cfg `rustc_nightly`; README duplicates the crate docs. |
| RG-03 | `src/lib.rs` L1–300 | F | Module list L75–100; `prelude` L103–107; `log_warning` L112–131; `spawn` L135–144; `spawn_local` L148–153; `spawn_local_scoped` L158–165; `WeakScopedFuture` L167–221; `spawn_local_scoped_with_cancellation` L226–244. Tests L246–299. |
| RG-04 | `src/transition.rs` L1–122 | F | `AsyncTransition`: collects async-derived resources created/triggered during a transition and awaits them. |

## Graph core (S1)

| Leaf | File | Depth | Responsibility and key lines |
|---|---|---|---|
| RG-05 | `src/graph.rs` L1–13 | F | Re-exports. |
| RG-06 | `src/graph/node.rs` L1–28 | F | `ReactiveNode` {`mark_dirty`, `mark_check`, `mark_subscribers_check`, `update_if_necessary`} L2–15; `ReactiveNodeState` {Clean, Check, Dirty} L19–27. |
| RG-07 | `src/graph/sets.rs` L1–121 | F | `SourceSet` L16–44 (`clear_sources` L39–43); `SubscriberSet` L64–102: insertion-ordered set, dead-subscriber pruning on growth L71–82, order-preserving `shift_remove` L84–93. |
| RG-08 | `src/graph/source.rs` L1–126 | F | `ToAnySource` L7–10; `Source` L13–22; `AnySource(id, Weak<dyn Source>, defined_at)` L26–31; identity by pointer id L52–64; all calls go through weak upgrade L79–125. |
| RG-09 | `src/graph/subscriber.rs` L1–269 | F | Thread-local `OBSERVER` L7–9; `ObserverState` (observer + `untracked` flag) L12–15; `SetObserverOnDrop` L25–31; `Observer::{get,is,take,set,replace,replace_untracked}` L33–99; `untrack` L130–136; `untrack_with_diagnostics` L140–143; `Subscriber` L152–158; `AnySubscriber` L162; `WithObserver` L213–248. |

## Traits (S4)

| Leaf | File | Depth | Responsibility and key lines |
|---|---|---|---|
| RG-10 | `src/traits.rs` L1–876 | F | `unwrap_signal!` L68–92; `Dispose` L95–101; `Track` L104–152 (blanket impl; warning when tracked outside an observer); `ReadUntracked` L156–182 (`custom_try_read` L179); `Read` L186–224; `UntrackableGuard` L228–237; `Write` L241–270; `WithUntracked` L274–309; `With` L313–342; `GetUntracked` L345–375; `Get` L379–409; `Notify` L412–416; `UpdateUntracked` L420–461; `Update` L465–523 (`try_maybe_update` suppresses notification when the closure reports no change L511–522); `Set` L526–572; `ToStream` L575–606; `FromStream` L609–645; `IsDisposed` L648–651; `IntoInner` L654–663; `DefinedAt` L667–671; disposed panic L674–689; `ReadValue`/`WithValue`/`GetValue`/`WriteValue`/`UpdateValue`/`SetValue` L693–875. |

## Owner, arena, context (S2, S3)

| Leaf | File | Depth | Responsibility and key lines |
|---|---|---|---|
| RG-11 | `src/owner.rs` L1–981 | F | `Owner` L60–64; `downgrade` L68–74; `WeakOwner` L82–104; thread-locals `OWNER`, `PREVIOUS_RUN` L112–115; `new` L152–190; `new_root` L199–218; `parent` L225–237; `child` L240–262; `set` L265–269; `with` L272–275; `with_cleanup` L278–281; `with_deferred_cleanup` L289–295; `take_previous_run` L297–334; `cleanup` L340–342; `on_cleanup` L349–354; `register` with pruning L356–380; `current` L383–385; `unset` L398–404; `unset_with_forced_cleanup` L409–421; hydration helpers L424–503; `pause`/`paused`/`resume` L511–544; `RestoreOwner` L551–578; `PreviousRun` L587–615; `OwnerInner` L629–638; `push_child` L641–654; `Drop` L668–704; `Cleanup` trait (children → cleanup fns → arena nodes) L706–751; tests L753–981. |
| RG-12 | `src/owner/arena.rs` L1–229 | F | `NodeId` L15–18; `ArenaMap` L22; global `MAP` L24–29; `Arena::{set,with,try_with,with_mut,try_with_mut}` L31–116; `sandboxed` module L118–228 (`Sandboxed` L138–156, `RestoreArena` L162–195, Future/Stream impls L197–227). |
| RG-13 | `src/owner/arena_item.rs` L1–146 | F | `ArenaItem<T,S>` Copy handle L12–16; `new_with_storage` (registers node with current owner) L47–65; `try_with_value`/`try_update_value` L104–115; `IsDisposed` L126–130; `Dispose` L132–136; `IntoInner` L138–145. |
| RG-14 | `src/owner/context.rs` L1–461 | F | Owner methods L10–65; `use_context_bidirectional` L69–94; free fns `provide_context` L165, `use_context` L212, `expect_context` L264, `take_context` L319, `with_context` L358, `update_context` L400; tests L406–460. |
| RG-15 | `src/owner/storage.rs` L1–198 | F | `StorageAccess` L5–31; `Storage` L37–61; `SyncStorage` L65–120; `LocalStorage` (thread-validity check, off-thread access yields `None`) L125–197. |
| RG-16 | `src/owner/stored_value.rs` L1–215 | F | `StoredValue` = arena handle to `ArcStoredValue` L25–29; ctors L85–125; `ReadValue` L127–139; `WriteValue` L141–153; `Dispose` L161; conversions L180–214. |
| RG-17 | `src/owner/arc_stored_value.rs` L1–136 | F | Ref-counted non-reactive cell. |

## Signals and guards (S4)

| Leaf | File | Depth | Responsibility and key lines |
|---|---|---|---|
| RG-18 | `src/signal.rs` L1–133 | F | `arc_signal` L69; `signal` L115; `signal_local` L128. |
| RG-19 | `src/signal/arc_rw.rs` L1–336 | F | Struct (value lock + subscriber-set lock) L96–101; `new` L155; `read_only` L166; `write_only` L177; `split` L188; `unite` L195; `AsSubscriberSet` L242; `ReadUntracked` L251; `Notify` L259; `Write` L265–279; tests L281–335. |
| RG-20 | `src/signal/arc_read.rs` | O | Struct L56; impls L63–149. |
| RG-21 | `src/signal/arc_write.rs` | P | `Notify` L128; `Write` L134–148 (read L110–149). |
| RG-22 | `src/signal/read.rs` | O | `ReadSignal` L60; `Dispose` L66; `ReadUntracked` L150; conversions L164–192. |
| RG-23 | `src/signal/write.rs` | P | `Notify` L160; `Write` L172–193 (read L140–194). |
| RG-24 | `src/signal/rw.rs` L1–437 | F | `RwSignal` L102–106; ctors L124–163; `read_only` L173; `write_only` L195; `split` L219; `unite` L226; `AsSubscriberSet` L328; `ReadUntracked` L341; `Write` L364–384; conversions L386–436. |
| RG-25 | `src/signal/trigger.rs` | O | `Trigger` L20; `new` L29; `Dispose` L59; `AsSubscriberSet` L72; `Notify` L97. |
| RG-26 | `src/signal/arc_trigger.rs` L1–107 | F | Data-less signal; `Notify`/`Track` for `Vec<ArcTrigger>` L72–86. |
| RG-27 | `src/signal/guards.rs` L1–669 | F | `ReadGuard` L21; `Plain` L94–111; `AsyncPlain` L140–157; `Mapped` L187–228; `WriteGuard` L260–325; `UntrackedWriteGuard` L329–352; **`Drop for WriteGuard`: release lock, then notify** L355–368; `MappedMut` L372–426; `MappedArc` L448–505; `MappedMutArc` L527–607; `Derefable` L628. |
| RG-28 | `src/signal/mapped.rs` L1–367 | F | `ArcMappedSignal` L28–108; `DoubleDeref` L187–221; `MappedSignal` L230–259; `Write` L326–346. |
| RG-29 | `src/signal/subscriber_traits.rs` L1–154 | F | `AsSubscriberSet` L25–29; blanket `ReactiveNode` for signal-like sources L49–74 (`mark_dirty` → `mark_subscribers_check` → each subscriber `mark_dirty`; `update_if_necessary` is `false`); `Source` L76–94; `ToAnySource` L96–114; direct impls on the locked subscriber set L116–153 (this variant *takes* the subscriber list when marking, L124). |

## Computed (S5, S7)

| Leaf | File | Depth | Responsibility and key lines |
|---|---|---|---|
| RG-30 | `src/computed.rs` L1–130 | F | `create_slice` L88; `create_read_slice` L106; `create_write_slice` L120. |
| RG-31 | `src/computed/inner.rs` L1–295 | F | `MemoInner` L14–24 (lock-order comment L18); `MemoState` L28–45; `MemoInnerReactivity` L58–63; `new` (starts Dirty, creates own `Owner`) L79–94; `mark_dirty` L101–115; `mark_check` L117–140; `update_if_necessary` L149–254 (`needs_update` L151–184; run under `owner.with_cleanup` + `with_observer` L207–211; state settle L226–231; skips the currently running observer when notifying L240); `Source` L257–277; `Subscriber` L279–294. |
| RG-32 | `src/computed/arc_memo.rs` L1–359 | F | `ArcMemo` L91–98; `new` L113; `new_with_compare` L131; `new_owning` (cyclic construction) L154; `ToAnySource` L266; `ReadUntracked` L322–338; conversions L340–358. |
| RG-33 | `src/computed/memo.rs` | P | `Memo` L99–106; `new` L173; `new_with_compare` L195; `new_owning` L220; `Track` L290; `ReadUntracked` L304 (read L96–342). |
| RG-34 | `src/computed/selector.rs` L1–150 | F | `Selector` L62–73; `new_with_fn` L88–119; `selected` L122–136; `remove` L139; `clear` L145. |
| RG-35 | `src/computed/async_derived/mod.rs` L1–220 | F | `ScopedFuture` L20–91; `suspense` module L94–219 (`LocalResourceNotifier` L111; `SuspenseContext` L135–177; `TaskHandle` L181–202; `SharedTaskHandle` L206–218). |
| RG-36 | `src/computed/async_derived/arc_async_derived.rs` L1–848 | F | Struct L113–122; `BlockingLock` L125–186; `POLLING` thread-local L224–227; `cancel_on_cleanup` L229–258; `spawn_derived!` L264–458; `set_inner_value` L461–471; `notify_subs` L473–515; ctors `new` L524, `new_with_initial` L535, `new_with_manual_dependencies` L570, `new_unsync` L609, `new_unsync_with_initial` L620; `ready` L649; `new_mock` L661; `ReadUntracked` L687–730; `Notify` L732; `Write` L738–778; graph impls L787–847. |
| RG-37 | `src/computed/async_derived/inner.rs` L1–116 | F | `ArcAsyncDerivedInner` L14–27; `AsyncDerivedState` L30–34; `ReactiveNode` L36–64; `needs_rerun` L67–87. |
| RG-38 | `src/computed/async_derived/async_derived.rs` | O | `AsyncDerived` L91; ctors L157–250; `ready` L275; impls L284–485. |
| RG-39 | `src/computed/async_derived/future_impls.rs` L1–231 | F | `AsyncDerivedGuard` L28; `ReadyFuture` L33–74; `IntoFuture` L76–110; `AsyncDerivedFuture` L114–158; `by_ref` L164/L182; `RefFuture` L193–230. |

## Effects (S6)

| Leaf | File | Depth | Responsibility and key lines |
|---|---|---|---|
| RG-40 | `src/effect.rs` L1–14 | F | Re-exports. |
| RG-41 | `src/effect/effect.rs` L1–534 | F | `Effect` L81–83; `StoredEffect` L85; `effect_base` L95–111; `in_effect_scope` L120; `run_in_effect_scope` L127–144; `stop` L151; `new` L168–208; `watch` L313–378; `new_sync` L386; `new_isomorphic` L403–445; `watch_sync` L448–515. |
| RG-42 | `src/effect/inner.rs` L1–68 | F | Shared effect node: dirty flag, sender to wake the task, source set. |
| RG-43 | `src/effect/effect_function.rs` L1–32 | F | Zero-parameter / one-parameter closure unification via marker types. |
| RG-44 | `src/effect/immediate.rs` L1–453 | F | `ImmediateEffect` L56; `new` L74; `new_mut` L92; `new_scoped` L104; `new_mut_scoped` L117; `new_isomorphic` L128; `batch` L156–183; inner module L185–452: global `BATCH` L205; `EffectInner` L218–255; `update_if_necessary` L301–387; `mark_check` L389; `mark_dirty` L396; `add_source` guard L403–410. |
| RG-45 | `src/effect/render_effect.rs` L1–401 | F | `RenderEffect` L38–44; `new` L62; `new_with_value` L90; `new_with_async_value` L121; `new_with_value_erased` L137–247; async erased L249–317; `with_value_mut` L320; `take_value` L328; `new_isomorphic` L338–390. |
| RG-46 | `src/channel.rs` L1–106 | F | `Sender`/`Receiver` L12–15; wake on drop L23–40; `channel` L42; `notify` L52; `Stream::poll_next` L58–77. A single-slot "something changed" wake, not a queue. |
| RG-47 | `src/diagnostics.rs` L1–96 | F | Special-zone flags that silence "read outside tracking context" warnings. |

## Actions (S8)

| Leaf | File | Depth | Responsibility and key lines |
|---|---|---|---|
| RG-48 | `src/actions/mod.rs` L1–7 | F | Re-exports. |
| RG-49 | `src/actions/action.rs` | P | `ArcAction` L102–114; `new_with_value` L199–226; `clear` L233; `ActionAbortHandle` L243–256; `dispatch` L265–309; `dispatch_local` L320–363; `new_unsync` L375/L388; `version` L446; `input` L475; `value` L512; `pending` L544 (read L98–567). `Action` arena wrapper L644–1088: outline only. |
| RG-50 | `src/actions/multi_action.rs` | P | `MultiAction` L47; `dispatch` L188; `dispatch_sync` L232; `submissions` L269; `version` L314 (outline); `ArcMultiAction` L359–366; `new` L423; `dispatch` L492–519; `dispatch_sync` L562; `ArcSubmission` L644–693; `Submission` L708–815 (read L355–700). |

## Wrappers and ancillary (S9)

| Leaf | File | Depth | Responsibility and key lines |
|---|---|---|---|
| RG-51 | `src/wrappers.rs` (1925 lines) | P | `read` module L4; `SignalTypes` L28–40; `ArcSignal` L117; `derive` L188; `stored` L209; `Track` L355–374; `ReadUntracked` + `custom_try_read` L376–421; `Signal` L448; `derive` L627; `stored` L650; conversions L719–1115; `IntoReactiveValue` markers L1118–1286; `MaybeProp` L1342; `SignalReadGuard` L1624; `write` module L1713; `IntoSignalSetter` L1721; `SignalSetter` L1770; `Set` L1798–1830; `map` L1838; `SignalSetterTypes` L1875. Read: L1–125, L355–454, L1713–1925; rest outline. |
| RG-52 | `src/callback.rs` L1–418 | F | `Callback` (sync) and `UnsyncCallback`; arena-stored callable handles. |
| RG-53 | `src/into_reactive_value.rs` L1–149 | F | Marker-trait conversion of values/closures into reactive wrappers. |
| RG-54 | `src/signal_fn.rs` L1–341 | F | Makes signals callable on stable Rust via an unsafe `Deref`-to-`dyn Fn` transmute. Language-specific sugar. |
| RG-55 | `src/signal_or_fn.rs` L1–87 | F | Uniform "signal or closure" read abstraction. |
| RG-56 | `src/trait_options.rs` L1–239 | F | Option-shaped convenience readers over signals. |
| RG-57 | `src/serde.rs` L1–140 | F | Optional (de)serialisation of signal values. |
| RG-58 | `src/send_wrapper_ext.rs` | P | `SendOption`-style wrapper used by local storage (read L1–150; outline to L193). |
| RG-59 | `src/computed.rs` slices | — | See RG-30. |
| RG-60 | `src/owner.rs` hydration helpers L424–503 | F | Shared-context plumbing for SSR hydration; out of port scope, see `40-…` § 6. |

## Tests (`reactive_graph/tests/`) — evidence of contractual behaviour

Depth: test *names and lines* captured for all; bodies read in full only where marked F.

| Leaf | File | Depth | Tests (line) |
|---|---|---|---|
| RGT-01 | `effect.rs` | names | `render_effect_runs` L19; `effect_runs` L56; `dynamic_dependencies` L92; `recursive_effect_runs_recursively` L162; `paused_effect_pauses` L202; `async_render_effect_cleans_up_its_first_value_on_rerun` L261; `effect_reruns_when_reading_derived_memo_before_its_source` L315 |
| RGT-02 | `memo.rs` | names | `memo_calculates_value` L32; `arc_memo_readable` L48; `memo_doesnt_repeat_calculation_per_get` L61; `nested_memos` L90; `memo_runs_only_when_inputs_change` L126; `diamond_problem` L168; `dynamic_dependencies` L208; `render_effect_doesnt_rerun_if_memo_didnt_change` L290; `effect_doesnt_rerun_if_memo_didnt_change` L338; `sync_effect_can_recompute_dirty_memo_while_being_notified` L379; `effect_depending_on_signal_and_memo_doesnt_rerun_unnecessarily` L408; `unsync_derived_signal_and_memo` L453; `test_memo_multiple_read_guards` L478; `test_memo_read_guard_held` L504; `memo_updates_even_if_not_read_until_later` L540 |
| RGT-03 | `async_derived.rs` | names | four basic tests L11, L25, L46, L60; `read_signal_traits_on_arc` L81; `read_signal_traits_on_arena` L94; `async_derived_with_initial` L108; `async_derived_stops_polling_when_owner_disposed` L142; `ownerless_derived_publishes_reload_in_own_arena` L186 |
| RGT-04 | `effect_immediate.rs` | names | `effect_runs` L13; `dynamic_dependencies` L40; `recursive` L97; `paused` L130; `threaded_chaos_effect` L181; `test_batch` L231; `immediate_effect_reruns_when_reading_derived_memo_before_its_source` L266 |
| RGT-05 | `signal.rs` | names | create/update for arc_rw, arc, rw, split signal; three `into_inner` tests; `signal_callable_on_stable` L145 (range L11–145) |
| RGT-06 | `watch.rs` | names | `watch_runs` L14; `watch_runs_immediately` L76; `watch_ignores_callback` L125 |
| RGT-07 | `transition.rs` | names | `transition_waits_for_resource_created_inside` L20; `overlapping_transitions_are_isolated` L54 |
| RGT-08 | `hash_eq_contract.rs` | names | five hash/eq contract tests L42–68 |
| RGT-09 | `cleanup.rs` L1–89 | F | `cleanup_on_dispose` L10; `leak_on_dispose` L68 |
| RGT-10 | `action_dispatch_order.rs` L1–84 | F | `older_dispatch_does_not_clobber_newer_result` L27 |
| RGT-11 | `local_storage_off_thread.rs` L1–57 | F | one test L14: off-thread access to local storage is refused, not UB |
| RGT-12 | `memo_threads.rs` L1–384 | F | `signal_changes_while_memo_computes` L66; `upstream_memo_changes` L93; `derived_signal_changes` L124; `async_derived_resolves` L155; `source_changes_while_memo_checks_sources` L197; two overlapping-run tests L238/L273; unchanged-upstream-memo test L308; `dirty_mark_wins_over_check_mark` L345 |
| RGT-13 | `sandboxed_arena.rs` | P | read L1–80; thirteen tests at L19, L47, L80, L107, L123, L151, L180, L201, L258, L269, L280, L290, L301 (+ helpers L235/L241) |

In-file unit tests worth carrying: RG-03 L246–299 (pending task cleanup; owner context after await); RG-11 L753–981 (nine owner leak/restore tests); RG-14 L406–460 (context lookup deadlock); RG-19 L281–335 (dead subscribers do not accumulate).

## Coverage checklist (source files)

- [x] manifests: Cargo.toml, Makefile.toml, build.rs, README.md
- [x] lib.rs, graph.rs, graph/{node,sets,source,subscriber}.rs
- [x] traits.rs
- [x] owner.rs, owner/{arena,arena_item,context,storage,stored_value,arc_stored_value}.rs
- [x] signal.rs, signal/{arc_rw,rw,arc_trigger,guards,mapped,subscriber_traits}.rs (full)
- [~] signal/{arc_read,read,trigger}.rs (outline); signal/{arc_write,write}.rs (partial)
- [x] computed.rs, computed/{inner,arc_memo,selector}.rs; [~] computed/memo.rs (partial)
- [x] computed/async_derived/{mod,arc_async_derived,inner,future_impls}.rs; [~] async_derived.rs (outline)
- [x] effect.rs, effect/{effect,inner,effect_function,immediate,render_effect}.rs, channel.rs
- [x] transition.rs, diagnostics.rs, callback.rs, into_reactive_value.rs, signal_fn.rs, signal_or_fn.rs, trait_options.rs, serde.rs
- [~] actions/{action,multi_action}.rs (partial); wrappers.rs (partial); send_wrapper_ext.rs (partial)
- [~] tests: all 13 files indexed by name/line; 4 read in full, 1 partial, 8 names only
