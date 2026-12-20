"""Run from this proof after zig build -Doptimize=fast. JSON lines go to stdout."""
import json
import pathlib
import statistics
import subprocess
import sys

strategies = ("hand", "handles", "addresses")
results = {}
checksums = {}


def record(name, rep):
    exe = pathlib.Path("zig-out/bin") / ("bench-" + name)
    lines = subprocess.check_output([exe], stderr=subprocess.STDOUT, text=True)
    for line in lines.splitlines():
        kind, size, *fields = line.split()
        values = {k: json.loads(v) for k, v in zip(fields[::2], fields[1::2], strict=True)}
        if "checksum" in values:
            key = kind, size
            if checksums.setdefault(key, values["checksum"]) != values["checksum"]:
                raise ValueError(f"checksum mismatch in {key} for {name}")
        print(json.dumps(dict(strategy=name, run=rep, kind=kind, size=int(size), **values)))
        for metric, value in values.items():
            results.setdefault((kind, int(size), metric, name), []).append(value)


def summary(kind, n, metric):
    values = [statistics.median(results[kind, n, metric, name]) for name in strategies]
    print(kind, n, metric, *values, file=sys.stderr)


if __name__ == "__main__":
    for rep in range(3):
        for strategy in strategies[rep:] + strategies[:rep]:
            record(strategy, rep)
    print("Medians of three runs", *strategies, file=sys.stderr)
    for n in (1000, 500000, 1000000):
        for key in ("median_ns_per_edit", "init_ns", "bytes"):
            summary("scatter", n, key)
        summary("hot", n, "median_ns_per_edit")
    for batch in (1, 100, 1000, 10000, 100000, 500000):
        for key in ("median_ns", "plain_scan_ns"):
            summary("batch", batch, key)
