"""Stock Zig watch and a disposable GTK process. All mutations stay in a temporary copy."""
import argparse
import csv
from pathlib import Path
import statistics
import subprocess as sp

from watch import compiler, ms, now, require


def measure_builds(build, runs):
    for rev in range(1, runs + 1):
        start = now()
        build.build(rev)
        elapsed = ms(start)
        launch = now()
        value = sp.check_output([build.exe, "--revision"])
        require(int(value) == rev, f"stale build {value}, wanted {rev}")
        yield dict(rev=rev, build_ms=elapsed, launch_exit_ms=ms(launch))


def summarize(rows):
    for name in rows[0]:
        if name.endswith("_ms"):
            times = sorted(r[name] for r in rows)
            print(f"{name}: median {statistics.median(times):.2f}  "
                  f"p95 {times[(95 * len(times) - 1) // 100]:.2f}  max {max(times):.2f}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sizes", nargs="+", type=int, default=[10, 100, 1000])
    parser.add_argument("--runs", type=int, default=20)
    parser.add_argument("--full", action="store_true", help="watch with -fno-incremental")
    parser.add_argument("--stock-install", action="store_true", help="check stock install for stale outputs")
    parser.add_argument("--windows", choices=["tiled", "floating"], help="measure a private headless GTK handoff")
    parser.add_argument("--csv", type=Path)
    args = parser.parse_args()
    if min(args.sizes + [args.runs]) < 1:
        parser.error("sizes and runs must be positive")
    print("Zig", sp.check_output(["zig", "version"], text=True).strip(), "incremental", not args.full)
    if args.windows:
        from desktop import measure_windows
    data = []
    for size in args.sizes:
        with compiler(size, not args.full, args.stock_install) as build:
            if args.windows:
                rows = list(measure_windows(build, args.runs, args.windows))
                print("First handoff:", rows[0])
            else:
                rows = list(measure_builds(build, args.runs))
            summarize(rows)
            data.extend(dict(handlers=size, **row) for row in rows)
    if args.csv:
        with args.csv.open("w", newline="") as out:
            writer = csv.DictWriter(out, fieldnames=data[0], lineterminator="\n")
            writer.writeheader()
            writer.writerows(data)


if __name__ == "__main__":
    main()
