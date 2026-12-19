//! Run against the pinned Leptos crates. This file belongs to the experiment.
use reactive_graph::{
    computed::ArcMemo,
    traits::{Get, GetUntracked, Set, Update, Write},
};
use reactive_stores::{ArcStore, OptionStoreExt, Patch, Store};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering::Relaxed},
};

#[derive(Clone, Store, Patch, PartialEq)]
struct Task {
    id: usize,
    done: bool,
    urgent: bool,
    owner: Option<u16>,
}

fn task(id: usize) -> Task {
    Task {
        id,
        done: false,
        urgent: false,
        owner: Some(7),
    }
}

// Neither helper knows anything about reactivity.
fn toggle(flag: &mut bool) {
    *flag = !*flag;
}
fn complete(t: &mut Task) {
    t.done = true;
}

fn counted<T: Send + Sync + PartialEq + 'static>(
    f: impl Fn() -> T + Send + Sync + 'static,
) -> (ArcMemo<T>, Arc<AtomicUsize>) {
    let runs = Arc::new(AtomicUsize::new(0));
    let count = Arc::clone(&runs);
    (
        ArcMemo::new(move |_| {
            count.fetch_add(1, Relaxed);
            f()
        }),
        runs,
    )
}

fn spelling() {
    let task = ArcStore::new(task(1));
    let done = task.clone().done();
    done.set(true);
    assert!(done.get_untracked());
    done.update(toggle);
    assert!(!done.get_untracked());
    *done.write() = true;
    assert!(done.get_untracked());
    task.update(complete);
}

fn guards() {
    let s = ArcStore::new(task(42));
    let flag = s.clone().urgent();
    let done = s.clone().done();
    let (alert, a) = counted(move || flag.get());
    let (badge, b) = counted(move || done.get());
    let downstream = alert.clone();
    let (text, c) = counted(move || if downstream.get() { "urgent" } else { "normal" });
    let sample = |label: &str| {
        let status = (alert.get(), badge.get(), text.get());
        let calls = [a.load(Relaxed), b.load(Relaxed), c.load(Relaxed)];
        println!("{label}: {status:?}, cumulative runs {calls:?}");
        calls
    };
    assert_eq!(sample("initial"), [1, 1, 1]);
    toggle(&mut s.clone().urgent().write());
    assert_eq!(sample("leaf"), [2, 1, 2]);
    drop(s.clone().urgent().write());
    assert_eq!(sample("no change"), [3, 1, 2]);
    complete(&mut s.write());
    assert_eq!(sample("whole task"), [4, 2, 2]);
    let captured = OptionStoreExt::unwrap(s.clone().owner());
    assert_eq!(captured.try_get_untracked(), Some(7));
    s.clone().owner().set(None);
    assert_eq!(captured.try_get_untracked(), None);
    assert!(captured.try_write().is_none());
    s.clone().owner().set(Some(8));
    assert_eq!(captured.try_get_untracked(), Some(8));
    println!(
        "old field after restoration: {:?}",
        captured.try_get_untracked()
    );
}

static KEYS: AtomicUsize = AtomicUsize::new(0);
fn key(t: &Task) -> usize {
    KEYS.fetch_add(1, Relaxed);
    t.id
}
#[derive(Store, Patch)]
struct Board {
    #[store(key: usize = |t| key(t))]
    tasks: Vec<Task>,
}

fn keyed(n: usize) {
    let board = ArcStore::new(Board {
        tasks: (0..n).map(task).collect(),
    });
    let list = board.clone().tasks();
    let handle = list.at_key(n - 1);
    let sample = |label: &str| {
        KEYS.store(0, Relaxed);
        let id = handle.try_get_untracked().map(|t| t.id);
        println!("{n} {label}: id={id:?}, key calls={}", KEYS.load(Relaxed));
        id
    };
    assert_eq!(sample("cold"), Some(n - 1));
    assert_eq!(KEYS.load(Relaxed), n + 1);
    assert_eq!(sample("warm"), Some(n - 1));
    assert_eq!(KEYS.load(Relaxed), 1);
    KEYS.store(0, Relaxed);
    toggle(&mut handle.clone().urgent().write());
    println!("{n} leaf toggle: key calls={}", KEYS.load(Relaxed));
    assert_eq!(KEYS.load(Relaxed), 1);
    board.write().tasks.swap(0, n - 1);
    assert_eq!(sample("moved via parent"), Some(n - 1));
    assert_eq!(KEYS.load(Relaxed), n + 1);
    assert!(handle.get_untracked().urgent);
    KEYS.store(0, Relaxed);
    let mut removed = list.write().remove(0);
    println!("{n} remove: key calls={}", KEYS.load(Relaxed));
    assert_eq!(sample("absent"), None);
    assert_eq!(sample("absent again"), None);
    assert_eq!(KEYS.load(Relaxed), n - 1);
    removed.urgent = false;
    list.write().push(removed);
    assert_eq!(sample("restored"), Some(n - 1));
    assert!(!handle.get_untracked().urgent);
}
fn main() {
    spelling();
    guards();
    removal(true);
    removal(false);
    for n in [32, 2048, 10000] {
        keyed(n);
    }
}

// A list-bound row and a persistent inspector have different lifetimes.
// Try to read the selected task after deletion, before any reinsertion.
fn removal(patch: bool) {
    let board = ArcStore::new(Board {
        tasks: vec![task(1), task(2)],
    });
    let list = board.clone().tasks();
    let row = list.at_key(1);
    let selected = row.clone();
    let (memo, runs) = counted(move || selected.try_get().map(|item| item.urgent));
    let collection = list.clone();
    let (members, _) = counted(move || {
        collection
            .clone()
            .into_iter()
            .map(|item| item.key())
            .collect::<Vec<_>>()
    });
    let ids = members.clone();
    let item = row.clone();
    let (inspector, _) = counted(move || {
        if ids.get().contains(&1) {
            item.try_get().map(|t| t.urgent)
        } else {
            None
        }
    });
    assert_eq!(members.get(), vec![1, 2]);
    assert_eq!(inspector.get(), Some(false));
    assert_eq!(memo.get(), Some(false));
    if patch {
        board.patch(Board {
            tasks: vec![task(2)],
        });
    } else {
        list.write().remove(0);
    }
    let cached = memo.get();
    let actual = row.try_get_untracked().map(|item| item.urgent);
    let live = members.get();
    println!(
        "removed via {}: memo={cached:?} actual={actual:?} members={live:?} runs={}",
        if patch { "patch" } else { "write" },
        runs.load(Relaxed)
    );
    assert_eq!(inspector.get(), None);
    // Pin the counterexample too. Revisit it if Leptos changes behavior.
    assert_eq!(cached, if patch { Some(false) } else { None });
    assert_eq!(actual, None);
    assert_eq!(live, vec![2]);
    let mut restored = task(1);
    restored.urgent = true;
    board.patch(Board {
        tasks: vec![task(2), restored],
    });
    assert_eq!(memo.get(), Some(true));
    assert_eq!(inspector.get(), Some(true));
    assert_eq!(members.get(), vec![2, 1]);
}
