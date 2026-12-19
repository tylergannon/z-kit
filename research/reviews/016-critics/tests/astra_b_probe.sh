#!/bin/sh
set -eu
d=research/proofs/016-handles
export ZIG_GLOBAL_CACHE_DIR="$PWD/.critic-global" ZIG_LOCAL_CACHE_DIR="$PWD/.critic-local" TMPDIR="$PWD"
ulimit -c 0
zig test "$@" --dep store --dep views -Mroot=probe.zig --dep store --dep domain -Mviews="$d/views.zig" -Mstore="$d/store.zig" -Mdomain="$d/domain.zig"
