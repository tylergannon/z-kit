//! Negative control. The last write would occur after notification.
use reactive_graph::traits::Write;
use reactive_stores::ArcStore;

fn main() {
    let flag = ArcStore::new(false);
    let mut guard = flag.write();
    let borrowed = &mut *guard;
    drop(guard);
    *borrowed = true;
}
