"""Compare Relay's --trace output with a plain Python task list."""

import argparse
from dataclasses import dataclass
from itertools import zip_longest
from pathlib import Path
import random
import shlex
import subprocess
import sys


@dataclass
class Task:
    ticket: int
    done: bool = False
    points: int = 0


def label(task):
    if task is None:
        return "missing"
    return "Done" if task.done else "Open"


def expected_trace(commands):
    lines = []
    for action in "r" + commands:
        if action == "r":
            tasks = [Task(ticket, ticket == 3) for ticket in range(1, 5)]
            cursor, pin, visible, next_ticket = 1, 2, True, 5
            queued = None
        elif action == "b" and visible:
            queued = next((task for task in tasks if task.ticket == pin), queued)
        elif action == "v":
            # Python object identity is independent of the Zig slot allocator.
            if any(task is queued for task in tasks):
                queued.done = not queued.done
            queued = None
        elif action in "12345678" and int(action) <= len(tasks):
            cursor = int(action) - 1
        elif action == "j":
            cursor = min(cursor + 1, max(0, len(tasks) - 1))
        elif action == "k":
            cursor = max(0, cursor - 1)
        elif action == "i":
            queued = None
            visible = not visible
        elif action == "a" and len(tasks) < 8:
            tasks.append(Task(next_ticket))
            next_ticket += 1
        elif action == "f" and visible:
            pinned = next((task for task in tasks if task.ticket == pin), None)
            if pinned is not None:
                pinned.done = not pinned.done
        elif tasks:
            selected = tasks[cursor]
            if action in "ud":
                neighbor = cursor + (-1 if action == "u" else 1)
                if 0 <= neighbor < len(tasks):
                    tasks[cursor], tasks[neighbor] = tasks[neighbor], selected
            elif action == "p":
                if pin != selected.ticket:
                    queued = None
                pin = selected.ticket
            elif action == "t":
                selected.done = not selected.done
            elif action == "+":
                selected.points = min(selected.points + 1, 255)
            elif action == "x":
                tasks.pop(cursor)
                cursor = min(cursor, max(0, len(tasks) - 1))

        selected = tasks[cursor] if tasks else None
        pinned = next((task for task in tasks if task.ticket == pin), None)
        fields = [str(cursor), str(pin), str(int(visible))]
        fields.extend(f"{task.ticket}:{int(task.done)}:{task.points}" for task in tasks)
        lines.append(" ".join([*fields, "|", label(selected), label(pinned) if visible else "hidden"]))
    return lines


def first_difference(expected, observed):
    for index, (want, got) in enumerate(zip_longest(expected, observed)):
        if want != got:
            return index, want, got
    return None


def self_test():
    fixture = [
        "1 2 1 1:0:0 2:0:0 3:1:0 4:0:0 | Open Open",
        "1 2 0 1:0:0 2:0:0 3:1:0 4:0:0 | Open hidden",
        "1 2 0 1:0:0 3:1:0 4:0:0 | Done hidden",
        "1 2 0 1:0:0 3:1:0 4:0:0 5:0:0 | Done hidden",
        "1 2 1 1:0:0 3:1:0 4:0:0 5:0:0 | Done missing",
    ]
    stale_pin_corruption = "1 5 1 1:0:0 3:1:0 4:0:0 5:0:0 | Done Open"
    hidden_label_corruption = fixture[1].replace("hidden", "Open")
    checks = [
        (expected_trace("ixai"), None),
        ([fixture[0], hidden_label_corruption, *fixture[2:]], (1, fixture[1], hidden_label_corruption)),
        ([*fixture[:4], stale_pin_corruption], (4, fixture[4], stale_pin_corruption)),
        (fixture[:-1], (4, fixture[4], None)),
        ([*fixture, fixture[-1]], (5, None, fixture[-1])),
    ]
    for observed, expected_difference in checks:
        difference = first_difference(fixture, observed)
        if difference != expected_difference:
            raise AssertionError(f"oracle self-test expected {expected_difference!r}, got {difference!r}")


def cases():
    yield "startup", ""
    yield "live and stale queued edits", "bvbiivb1p2pvbuxavrbxavbiv"
    yield "walkthrough", "ruf+i1tiabxav"
    yield "equal-text position switch", "1df+t2t1t3dtt"
    yield "deleted pin and reused slot", "xaf2f4tpf"
    yield "growth and capacity", "aaaaaa8+fptukd1fa8xdaf"
    yield "hidden updates and reopen", "if+taitfii"
    yield "saturating points", "+" * 260 + "t+x4+"
    yield "empty cursor and stale pin", "xxxx12345678jkudpt+fiifxa+tpiixxxr"
    yield "clamped and unavailable actions", "1kku56784jjdaaaa8jjdaaa"
    yield "reset state and ticket allocation", "iaa2+txa4prarpixrr"
    for seed, bias in enumerate(("", "x", "a", "jkud", "if", "pt+", "aaaxxx", "r"), 804):
        rng = random.Random(seed)
        alphabet = "12345678jkudpt+fiaxxbv" + bias * 4
        yield f"seed={seed}", "".join(rng.choices(alphabet, k=768))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    executable = str(parser.parse_args().executable.absolute())
    self_test()
    actions = 0
    for count, (name, commands) in enumerate(cases(), 1):
        replay = [executable, "--trace", commands]
        try:
            run = subprocess.run(replay, capture_output=True, timeout=10)
        except (OSError, subprocess.TimeoutExpired) as error:
            sys.exit(f"FAIL case {count} ({name}): {error}\nReplay: {shlex.join(replay)}")

        expected = expected_trace(commands)
        observed = [line.decode("ascii", errors="backslashreplace") for line in run.stdout.splitlines()]
        difference = first_difference(expected, observed)
        if difference is not None or run.returncode:
            print(f"FAIL case {count} ({name}), {len(expected)} expected lines, "
                  f"{len(observed)} received, exit {run.returncode}", file=sys.stderr)
            if difference is not None:
                index, want, got = difference
                print(f"First difference at line {index + 1} (startup is line 1)\n"
                      f"Expected {want!r}\nReceived {got!r}\n"
                      f"Prefix: {shlex.join([*replay[:2], commands[:index]])}", file=sys.stderr)
            if run.stderr:
                print(run.stderr.decode(errors="backslashreplace"), file=sys.stderr, end="")
            sys.exit(f"\nReplay: {shlex.join(replay)}")
        actions += len(commands)
    print(f"PASS {count} cases, {actions} commands, {actions + count} trace lines (including startups)")


if __name__ == "__main__":
    main()
