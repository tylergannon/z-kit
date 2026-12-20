# Supplement to Q022 · Transparent preparation

The pilot recorded five observations from the console run of
[swap.py](swap.py), timed from just before terminating the old process. Each timestamp marks
a Sway query result. Subtracting them would not yield the duration of a
visible gap. The supervisor waited for the old process to exit before it
sent the reveal signal to the replacement. The polling script printed
observations for manual inspection. It did not assert equivalence.

All five replacements used the same executable and the same input arguments
(`pear`, item 500, `red xpear`, character 5, offset 1000). The final key
produced `red xypear`. This pilot did not exercise compilation or transfer
a live draft. See [the main experiment](../../README.md) for those checks.

To reproduce with the dependencies of the main proof, start in this directory.
The patch applies to a disposable copy. Leave the main experiment unchanged.

```sh
scratch=$(mktemp -d)
cp ../*.zig ../gtk.h ../desktop.py ../watch.py swap.py "$scratch/"
patch -d "$scratch" -p1 < transparent.patch
(cd "$scratch" && zig build && python3 swap.py)
```
