#!/bin/sh
set -eu
cd "$(dirname "$0")"
export ZIG_GLOBAL_CACHE_DIR="$PWD/.zig-cache/global"
export ZIG_LOCAL_CACHE_DIR="$PWD/.zig-cache/local"
helpers=../../../proofs/021-reactive-helpers
text=../../../proofs/023-owned-text
mkdir -p .zig-cache
for strategy in handles addresses
do
    echo "$strategy"
    zig run --dep lower -Mroot="$helpers/driver.zig" -Mlower="$helpers/$strategy/lower.zig" -- filter.zui.zig ".zig-cache/$strategy.zig"
    zig test --dep domain --dep app --dep plain -Mroot=check.zig \
        --dep domain --dep runtime -Mapp=".zig-cache/$strategy.zig" \
        --dep domain -Mplain=filter.zui.zig --dep domain -Mruntime="$helpers/$strategy/runtime.zig" \
        -Mdomain="$text/domain.zig"
done
