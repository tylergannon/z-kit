"""Compile new code during a live GTK session. Verify behavior outside the host."""
import argparse
import csv
from pathlib import Path
import shutil
import subprocess as sp
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / '022-restart'))
from desktop import desktop, type_text, windows
from watch import await_line, require

HEADER = ('run event report generation left right label runs edges accepted dropped '
          'a_press a_compute b_press b_compute back_press back_compute').split()


def build(root, generation):
    source = 'guest_b.zig' if generation == 2 else 'guest.zig'
    shutil.copyfile(HERE / source, root / 'app.zig')
    image = f'app_{generation}.so'
    require(not (root / image).exists(), image)
    sp.run(['zig', 'build-lib', '-dynamic', '-lc', 'app.zig', '-femit-bin=' + image],
           cwd=root, check=True, timeout=90)


def only_window(env, pid):
    tree = windows(env)
    require(list(tree) == [pid] and tree[pid][-1], tree)
    return tree[pid]


def sequence(run, root, env, record):
    shutil.copyfile(HERE / 'abi.zig', root / 'abi.zig')
    build(root, 1)
    proc = sp.Popen([HERE / 'zig-out/bin/live-host'], cwd=root, env=env,
                    stdin=sp.PIPE, stdout=sp.PIPE, bufsize=0)
    generation = 1
    left, right = 4, 9
    presses, computes = [0]*3, [1, 0, 0]
    accepted = dropped = edges = 0
    placement = None

    def step(op, event):
        nonlocal generation, left, right, accepted, dropped, edges, placement
        active = generation - 1
        tag = op
        if op == 'k':
            type_text(env, '-k', 'space')
        elif op != 'i':
            require(proc.stdin.write(op.encode()) == 1, 'command write')

        if op in 'kd':
            if op == 'd':
                accepted += 1
            presses[active] += 1
            if generation == 2:
                right += 3
            else:
                left += 2
            edges += 1
            computes[active] += 1
        elif op in 'lrLR':
            if op.lower() == 'l':
                left += 1
            else:
                right += 1
            wakes = op.lower() == ('r' if generation == 2 else 'l')
            edges += int(wakes)
            if op.isupper():
                require(wakes, 'swap must queue the outgoing reader')
                generation += 1
                computes[generation - 1] += 1
                dropped += 1
                tag = 'x'
            elif wakes:
                computes[active] += 1
        elif op == 'z':
            dropped += 1
            tag = 'x'

        label = right * 3 + 1 if generation == 2 else left * 2
        want = [tag, generation, left, right, label, sum(computes), edges, accepted, dropped]
        for pair in zip(presses, computes):
            want.extend(pair)
        got = await_line(proc).split()
        record([run, event, *got])
        require(got == list(map(str, want)), dict(run=run, event=event, expected=want, observed=got))
        actual = only_window(env, proc.pid)
        if placement is None:
            placement = actual
        require(placement == actual, (placement, actual))

    try:
        step('i', 'mount')
        for _ in range(run):
            step('l', 'seed_left')
        for _ in range(6-run):
            step('r', 'seed_right')
        for gen in (1, 2, 3):
            if gen > 1:
                require(proc.poll() is None, 'host exited')
                build(root, gen)
                require(only_window(env, proc.pid) == placement, 'changed during build')
                step('L' if gen == 2 else 'R', 'swap')
            if gen == 3:
                step('z', 'replay_first')
            step('l', 'probe_left')
            step('r', 'probe_right')
            step('k', 'keyboard')
            step('d', 'current_idle')
        proc.stdin.write(b'q')
        require(proc.wait(timeout=5) == 0, 'host teardown failed')
        require(proc.stdout.read() == b'', 'unexpected trailing report')
        print(f'run {run}: one host, three images, {presses} presses, {computes} evaluations, {dropped} rejected events', flush=True)
    finally:
        if proc.poll() is None:
            proc.terminate()
            proc.wait(timeout=5)
        proc.stdin.close()
        proc.stdout.close()


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--csv', type=Path, required=True)
    args = parser.parse_args()
    sp.run(['zig', 'build'], cwd=HERE, check=True)
    with args.csv.open('x', newline='') as out:
        writer = csv.writer(out, lineterminator='\n')
        writer.writerow(HEADER)
        for i in range(1, 6):
            with desktop('tiled') as env, tempfile.TemporaryDirectory(prefix='zk26-') as tmp:
                sequence(i, Path(tmp), env, writer.writerow)
                out.flush()
