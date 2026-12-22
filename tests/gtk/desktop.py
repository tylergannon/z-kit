#!/usr/bin/env python3
"""Drive the normal, already-open todo window through GTK desktop accessibility."""
import argparse
import subprocess
import time

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, GLib


def children(node):
    return [child for i in range(node.get_child_count()) if (child := node.get_child_at_index(i))]


def tree(node):
    yield node
    for child in children(node):
        yield from tree(child)


def frame():
    desktop = Atspi.get_desktop(0)
    frames = [node for app in children(desktop) for node in children(app)
              if node.get_name() == "Z-Kit Todo"]
    if len(frames) > 1:
        raise AssertionError("Open exactly one Z-Kit Todo window")
    return frames[0] if frames else None


def find(node, role, name=None):
    return next(w for w in tree(node) if w.get_role_name() == role
                and (name is None or w.get_name() == name))


def sections():
    window = frame()
    active = find(window, "label", "Active").get_parent()
    completed = find(window, "label", "Completed").get_parent()
    return ([find(row, "text") for row in children(active.get_parent().get_child_at_index(
                active.get_index_in_parent() + 1))],
            [find(row, "text") for row in children(completed.get_parent().get_child_at_index(
                completed.get_index_in_parent() + 1))])


def value(field):
    return Atspi.Text.get_text(field, 0, -1)


def titles():
    return tuple([value(field) for field in section] for section in sections())


def field(title):
    return next(node for section in sections() for node in section if value(node) == title)


def control(title, button):
    return find(field(title).get_parent(), "button", button)


def toolbar(name):
    return find(frame(), "button", name)


def entry():
    return find(frame(), "text")


def enabled(node):
    return node.get_state_set().contains(Atspi.StateType.SENSITIVE)


def checked(node):
    return node.get_state_set().contains(Atspi.StateType.CHECKED)


def checkbox(title):
    return find(field(title).get_parent(), "check box")


def edit(editor, text):
    assert Atspi.EditableText.set_text_contents(editor, text)
    assert value(editor) == text


def action(node, name=None):
    choices = [Atspi.Action.get_action_name(node, i) for i in range(Atspi.Action.get_n_actions(node))]
    index = choices.index(name) if name is not None else 0
    assert Atspi.Action.do_action(node, index), choices


def wait_for(predicate, timeout=4):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            if predicate():
                return
        except (GLib.Error, StopIteration):
            # A cross-container move can replace an AT-SPI proxy between queries.
            pass
        time.sleep(0.03)
    raise AssertionError("GTK state did not reach the expected post-action condition")


def verify(active, completed):
    wait_for(lambda: titles() == (active, completed))
    assert find(frame(), "label", f"{len(active)} remaining")
    for section in (active, completed):
        if section:
            assert not enabled(control(section[0], "Up"))
            assert not enabled(control(section[-1], "Down"))


def add(title):
    edit(entry(), title)
    action(toolbar("Add"))
    wait_for(lambda: value(entry()) == "")


def report(step):
    print(f"{step} | active={titles()[0]} | completed={titles()[1]}", flush=True)


def toggle(title, click_command):
    node = checkbox(title)
    if Atspi.Action.get_n_actions(node):
        action(node)
    elif click_command:
        bounds = Atspi.Component.get_extents(node, Atspi.CoordType.WINDOW)
        assert bounds.width > 0 and bounds.height > 0
        subprocess.run([click_command, str(bounds.x + bounds.width // 2),
                        str(bounds.y + bounds.height // 2)], check=True, timeout=5)
    else:
        print(f"Click the checkbox beside {title!r} in the Z-Kit Todo window.", flush=True)


def run(click_command):
    wait_for(frame)
    active, completed = ["hello", "Plan the week"], ["Set up the list"]
    verify(active, completed)
    assert value(entry()) == "" and not enabled(toolbar("Undo")) and enabled(toolbar("Clear completed"))
    for title in active + completed:
        assert checked(checkbox(title)) == (title in completed)
        assert enabled(control(title, "Delete"))
    report("Open: samples, headings, remaining count, row controls and empty entry")

    add("Buy milk")
    task = "Buy oat milk"
    edit(field("Buy milk"), task)
    active += [task]
    verify(active, completed)
    edit(entry(), "  \u2003 ")
    action(toolbar("Add"))
    time.sleep(0.4)
    verify(active, completed)
    assert value(entry()) == "  \u2003 "
    report("Add clears entry; rename persists; Unicode whitespace adds no row")

    action(control(task, "Up"))
    verify(["hello", task, "Plan the week"], completed)
    action(control(task, "Up"))
    verify([task, "hello", "Plan the week"], completed)
    action(control(task, "Down"))
    verify(["hello", task, "Plan the week"], completed)
    action(control(task, "Down"))
    verify(active, completed)
    report("Reorder up twice and down twice; first/last controls disabled in both sections")

    toggle(task, click_command)
    wait_for(lambda: titles() == (active[:-1], completed + [task]), timeout=120)
    verify(active[:-1], completed + [task])
    assert checked(checkbox(task))
    report("Complete: checkbox set, count drops to 2")
    toggle(task, click_command)
    wait_for(lambda: titles() == (active, completed), timeout=120)
    verify(active, completed)
    assert not checked(checkbox(task))
    report("Reopen: checkbox clear, count returns to 3")

    action(control(task, "Delete"))
    verify(active[:-1], completed)
    assert enabled(toolbar("Undo"))
    action(toolbar("Undo"))
    verify(active, completed)
    assert not enabled(toolbar("Undo"))
    edited = "Buy oat milk and tea"
    edit(field(task), edited)
    action(control(edited, "Up"))
    verify(["hello", edited, "Plan the week"], completed)
    report("Undo restores row; rename and one Up action move it exactly one position")

    action(control("hello", "Delete"))
    verify([edited, "Plan the week"], completed)
    action(control(edited, "Delete"))
    verify(["Plan the week"], completed)
    action(toolbar("Undo"))
    verify([edited, "Plan the week"], completed)
    assert not enabled(toolbar("Undo"))
    report("Two deletes: only the second is restored")

    active = [edited, "Plan the week"]
    action(toolbar("Clear completed"))
    verify(active, [])
    assert not enabled(toolbar("Clear completed"))
    add("After Clear")
    edit(field("After Clear"), "Still editing")
    active.append("Still editing")
    verify(active, [])
    report("Clear preserves active titles and count; another task can be added and edited")

    for i in range(1, 22):
        title = f"Scroll task {i:02}"
        add(title)
        active.append(title)
    verify(active, [])
    window = frame()
    scroll = find(window, "scroll pane")
    scrollbar = max((node for node in tree(scroll) if node.get_role_name() == "scroll bar"),
                    key=Atspi.Value.get_maximum_value)
    last = field(active[-1])
    viewport = Atspi.Component.get_extents(scroll, Atspi.CoordType.WINDOW)
    before = Atspi.Component.get_extents(last, Atspi.CoordType.WINDOW)
    old = Atspi.Value.get_current_value(scrollbar)
    assert before.y + before.height > viewport.y + viewport.height
    assert Atspi.Value.set_current_value(scrollbar, Atspi.Value.get_maximum_value(scrollbar))
    wait_for(lambda: Atspi.Value.get_current_value(scrollbar) > old)
    wait_for(lambda: Atspi.Component.get_extents(last, Atspi.CoordType.WINDOW).y < before.y)
    after = Atspi.Component.get_extents(last, Atspi.CoordType.WINDOW)
    assert viewport.y <= after.y and after.y + after.height <= viewport.y + viewport.height
    edit(last, "Edited after scrolling")
    active[-1] = "Edited after scrolling"
    verify(active, [])
    print(f"Scroll: adjustment {old:g} -> {Atspi.Value.get_current_value(scrollbar):g}; "
          f"last row y={before.y} -> {after.y}, viewport y={viewport.y} height={viewport.height}; "
          f"edited last row, {len(active)} remaining", flush=True)

    action(frame(), "window.close")
    wait_for(lambda: frame() is None)
    print("Close: normal GTK window close action removed the frame", flush=True)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--click-command", help="Command accepting window-local x and y for real pointer clicks")
    run(cli.parse_args().click_command)
