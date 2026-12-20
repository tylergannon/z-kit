"""Run from this folder. Only app.zig changes, in disposable copies."""
from contextlib import contextmanager
import argparse
import csv
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess as sp
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / '022-restart'))
from desktop import desktop, type_text
from watch import await_line, now, ms, require


def edits():
    source = (HERE / 'app.zig').read_text()
    yield 'initial', source
    for name, changes in [
        ('heading', [('"Tasks"', '"My tasks"')]),
        ('handler', [('+= 1;', '+= 3;')]),
        ('reverse', [('reverse = false', 'reverse = true')]),
        ('add', [('points: u32 = 0,', 'points: u32 = 0,\n    bonus: u32 = 7,'),
                 ('s.points += 3;', 's.points += 3;\n    s.bonus += 2;'),
                 ('"Points {d}", .{s.points}', '"Points {d} bonus {d}", .{ s.points, s.bonus }')]),
        ('reorder', [('    bonus: u32 = 7,\n', ''),
                     ('State = struct {', 'State = struct {\n    bonus: u32 = 99,')]),
        ('type', [('points: u32 = 0', 'points: u64 = 100')]),
        ('collision', [('"Home"', '"Work"')]),
        ('version', [('version = 1', 'version = 2')]),
    ]:
        for old, new in changes:
            require(source.count(old) == 1, old)
            source = source.replace(old, new)
        yield name, source


@contextmanager
def compiler(full):
    with tempfile.TemporaryDirectory(prefix='zk24-') as tmp:
        root = Path(tmp)
        for path in [*HERE.glob('*.zig'), HERE / 'gtk.h']:
            shutil.copyfile(path, root / path.name)
        watcher = sp.Popen(['zig', 'build', '--watch', '--debounce', '5', '--color', 'off',
                            '--summary', 'all', '-fno-incremental' if full else '-fincremental', 'publish'], cwd=root,
                           stdout=sp.PIPE, stderr=sp.STDOUT, bufsize=0, start_new_session=True)

        def build(name, source):
            if name != 'initial':
                (root / 'app.zig').write_text(source)
            log = ''
            while True:
                log += await_line(watcher, 90) + '\n'
                found = re.search(r'Build Summary: (\d+)/(\d+) steps succeeded', log)
                if found:
                    require(found[1] == found[2], log)
                    if 'compile exe restart debug native success' in log[found.end():]:
                        return
                    if 'compile exe restart debug native cached' in log[found.end():]:
                        log = ''
        try:
            yield build, root / 'candidate'
        finally:
            if watcher.poll() is None:
                os.killpg(watcher.pid, signal.SIGTERM)
            watcher.wait(timeout=5)
            watcher.stdout.close()


class Window:
    def __init__(self, exe, env, data=b''):
        self.proc = sp.Popen([exe], env=env, stdin=sp.PIPE, stdout=sp.PIPE, bufsize=0)
        require(self.proc.stdin.write(data) == len(data), 'short write')
        self.proc.stdin.close()

    def read(self, fresh=False):
        if not fresh:
            self.proc.send_signal(signal.SIGUSR2)
        return await_line(self.proc).split('\t')

    def snapshot(self):
        self.proc.send_signal(signal.SIGUSR1)
        size = int(await_line(self.proc))
        data = self.proc.stdout.read(size)
        require(len(data) == size > 0, 'short snapshot')
        return data

    def close(self):
        self.proc.terminate()
        self.proc.wait(timeout=5)
        self.proc.stdout.close()


# Expected painted controls. No access to the codec, its schema or snapshot.
def check(got, reason, heading, query, draft, points, bonus, reverse, board):
    ids = range(20, 0, -1) if reverse else range(1, 21)
    fruit = ['pear', 'plum', 'lime', 'kiwi', 'fig'] * 4
    shown = [i for i in ids if query in fruit[i - 1]]
    # Return in the filter selects the second matching task before the edit.
    original = sorted(shown, reverse=reason in ("TypeChanged", "Version") or board == "Work")
    selected = original[1] if query else shown[0]
    rows = ''.join(('*' if i == selected else '') + f'{board} {fruit[i - 1]} {i}|' for i in shown)
    status = f'Points {points}' + ('' if bonus is None else f' bonus {bonus}')
    want = [reason, heading, query, draft, status, rows]
    require(got == want, dict(expected=want, actual=got))


def sequence(env, run, full):
    words = ['pear', 'plum', 'lime', 'kiwi', 'fig']
    with compiler(full) as (build, exe):
        live = None
        try:
            for name, source in edits():
                start = now()
                build(name, source)
                built = ms(start)
                # Both board variants receive exactly the same Home snapshot.
                if name != 'version':
                    data = live.snapshot() if live else b''
                if live:
                    live.close()
                live = Window(exe, env, data)
                first = live.read(fresh=True)
                elapsed = ms(start)
                if name in ('initial', 'type', 'version'):
                    query = draft = ''
                    points, bonus = (0, None) if name == 'initial' else (100, 99)
                if name == 'add':
                    bonus = 7
                reason = {'initial': 'cold', 'type': 'TypeChanged', 'version': 'Version'}.get(name, 'restored')
                title = 'Tasks' if name == 'initial' else 'My tasks'
                rev = name not in ('initial', 'heading', 'handler')
                board = 'Work' if name in ('collision', 'version') else 'Home'

                def verify(view):
                    check(view, reason, title, query, draft, points, bonus, rev, board)

                try:
                    verify(first)
                except Exception:
                    print('input', data, 'output', live.snapshot(), flush=True)
                    raise
                if name in ('initial', 'type', 'version'):
                    query = words[(run + int(name != 'initial')) % 5]
                    draft = f'edit {run} {query}'
                    type_text(env, query, '-k', 'Return', draft, '-k', 'Return')
                else:
                    type_text(env, '-k', 'Return')
                points += 1 if name in ('initial', 'heading') else 3
                if bonus is not None:
                    bonus += 2
                after = live.read()
                verify(after)
                if name == 'reorder':
                    control = Window(exe, env)
                    try:
                        check(control.read(fresh=True), 'cold', title, '', '', 0, 99, True, 'Home')
                    finally:
                        control.close()
                outcome = 'wrong-board' if name == 'collision' else 'pass'
                print(run, name, outcome, elapsed, *first[:5], flush=True)
                yield [run, name, outcome, built, elapsed, len(data), *first, *after[2:]]
        finally:
            if live:
                live.close()


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--runs', type=int, default=10)
    parser.add_argument('--full', action='store_true')
    parser.add_argument('--csv', type=Path, required=True)
    args = parser.parse_args()
    with args.csv.open('x', newline='') as out, desktop('tiled') as env:
        writer = csv.writer(out, lineterminator='\n')
        writer.writerow('run change outcome build_ms paint_ms bytes reason heading query draft status rows after_query after_draft after_status after_rows'.split())
        for i in range(1, args.runs + 1):
            for observation in sequence(env, i, args.full):
                writer.writerow(observation)
                out.flush()
