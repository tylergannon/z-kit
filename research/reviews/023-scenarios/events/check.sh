#!/bin/sh
set -eu
cd "$(dirname "$0")"
export ZIG_GLOBAL_CACHE_DIR="$PWD/.zig-cache/global"
export ZIG_LOCAL_CACHE_DIR="$PWD/.zig-cache/local"
mkdir -p .zig-cache
compiler=../../../proofs/021-reactive-helpers
fixture=../../../proofs/023-owned-text
result=0
for strategy in handles addresses; do
    echo "$strategy"
    zig run --dep lower -Mroot="$compiler/driver.zig" -Mlower="$compiler/$strategy/lower.zig" \
        -- "$fixture/edits.zui.zig" ".zig-cache/$strategy.zig"
    zig test --dep host --dep domain -Mroot=autosave.zig \
        --dep domain --dep app -Mhost="$fixture/host.zig" \
        -Mdomain="$fixture/domain.zig" \
        --dep domain --dep runtime -Mapp=".zig-cache/$strategy.zig" \
        --dep domain -Mruntime="$compiler/$strategy/runtime.zig" || result=1
done
exit "$result"
