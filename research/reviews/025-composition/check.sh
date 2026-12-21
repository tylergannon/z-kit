#!/bin/sh
set -eu
cd "$(dirname "$0")"
proof=../../proofs/025-compiled-reductions
out=../../../.zig-cache/composition
mkdir -p "$out"
export ZIG_GLOBAL_CACHE_DIR="${ZIG_GLOBAL_CACHE_DIR:-$PWD/$out/global}"
export ZIG_LOCAL_CACHE_DIR="$PWD/$out/local"

# Keep the same edits and row type. Give each separate compilation one reader.
sed '/^pub fn countUrgentDone/,/^}/d' counts.zui.zig > "$out/done.zig"
sed '/^pub fn countDone/,/^}/d' counts.zui.zig > "$out/urgent.zig"
for strategy in handles addresses; do
    driver="$out/lower-$strategy"
    zig build-exe "$proof/$strategy/driver.zig" -femit-bin="$driver"
    case "$strategy" in
        handles) expected=InvalidReduction ;;
        addresses) expected=ExpectedOneReduction ;;
    esac
    echo "$strategy"
    if "$driver" counts.zui.zig "$out/both.zig" 2>"$out/$strategy.log"; then
        echo "Combined input now accepted. Revisit this negative control." >&2
        exit 1
    fi
    grep -Fx "error: $expected" "$out/$strategy.log" || { cat "$out/$strategy.log" >&2; exit 1; }
    for name in done urgent; do
        "$driver" "$out/$name.zig" "$out/$name-$strategy.zig"
    done
    zig test --dep plain --dep done --dep urgent -Mroot=check.zig \
        -Mplain=counts.zui.zig \
        --dep plain --dep runtime -Mdone="$out/done-$strategy.zig" \
        --dep plain --dep runtime -Murgent="$out/urgent-$strategy.zig" \
        --dep plain -Mruntime="$proof/$strategy/runtime.zig"
done
