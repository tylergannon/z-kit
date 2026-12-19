"""Change one unused domain field at a time in an isolated copy of Relay."""
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def run(cwd, *cmd, fails_with=None):
    result = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=120)
    if fails_with is None and result.returncode:
        raise RuntimeError(result.stderr[-3000:])
    if fails_with:
        if not result.returncode or fails_with not in result.stderr:
            raise RuntimeError(f"expected {fails_with}\n{result.stderr[-3500:]}")
        return fails_with
    return result.stdout


def check(tmp):
    for name in ("003-mutator-escape", "004-list-identity", "006-compiled-list",
                 "007-checked-helper", "008-relay"):
        dest = tmp / name
        dest.mkdir()
        for f in (HERE.parent / name).iterdir():
            if f.suffix in (".zig", ".zui", ".py", ".c"):
                shutil.copyfile(f, dest / f.name)
    board = tmp / "008-relay"
    model = tmp / "004-list-identity/model.zig"
    source = model.read_text()
    marker = "points: u8 = 0"
    assert source.count(marker) == 1
    reference = run(board, "zig", "build", "trace", "--", "uf+")
    assert reference.splitlines()[-1].endswith("| Open Done")
    print("PASS baseline Relay trace")

    # Plain Zig author code exercises the original mutable helper unchanged.
    plain = board / "plain.zig"
    plain.write_text('''const Task = @import("list").Task;
const edits = @import("actions.zig");
test "ordinary writers still work" {
    var record: Task = .{};
    edits.toggle(&record);
    edits.increment(&record);
    if (!record.done or record.points != 1) return error.WrongResult;
}
''')
    closed = "replacement requires a self-contained value, found "
    for name, extra, reason in [
        ("boolean", "archived: bool = false", "switch must handle all possibilities"),
        ("nested", "flags: struct { done: bool = false } = .{}", "operator == not allowed for type"),
        ("fixed text", "title: [48]u8 = @splat(0)", "operator == not allowed for type"),
        ("optional", "owner: ?u32 = null", closed + "?u32"),
        ("state machine", "save: union(enum) { clean, saving: u32 } = .clean", closed + "model.Task__union"),
        ("borrowed text", 'title: []const u8 = ""', closed + "[]const u8"),
    ]:
        model.write_text(source.replace(marker, marker + ", " + extra))
        run(board, "zig", "test", "--dep", "list", "-Mroot=plain.zig", "-Mlist=" + str(model))
        # Only the model declaration changed. No UI reads the new field.
        errors = run(board, "zig", "build", "trace", "--color", "off", "--", "uf+",
                     fails_with=reason)
        print(name, "plain passed, Relay rejected with", errors)
        if name == "boolean":
            model.write_text(model.read_text().replace(".done => @intFromBool(s.task.done),",
                            ".done => @intFromBool(s.task.done),\n                    .archived => @intFromBool(s.task.archived),"))
            if run(board, "zig", "build", "trace", "--", "uf+") != reference:
                raise RuntimeError("manual sampler edit failed to restore the baseline")
            print("PASS adding one manual sampler arm restores the identical trace")
            # Add the second developer's badge, making no owner changes.
            component = board / "relay.zui"
            original = component.read_text()
            component.write_text(original + '\nconst archiveBadge = if (model.tasks[model.sel_id].archived) "archived" else "active";\n')
            probe = board / "tests.zig"
            before = probe.read_text()
            probe.write_text(before + '''
test "new binding exists but the existing application has no new subscriber" {
    const owner = try App.create(t.allocator, .values);
    defer owner.destroy();
    const initial = try owner.commit(null);
    try t.expectEqual(18, initial.attached);
    const selected = owner.model.sel_id.?;
    try owner.model.set(selected, "archived", true);
    const after = try owner.commit(null);
    try t.expectEqual(0, after.evaluated);
    for (after.text) |patch| try t.expect(patch == null);
    var extra: list.Sink = .{};
    _ = try owner.model.mount(@import("ui").archiveBadge, &extra);
    try t.expectEqualStrings("archived", extra.last);
    try owner.model.set(selected, "archived", false);
    try owner.model.flush();
    try t.expectEqualStrings("active", extra.last);
}
''')
            build = board / "build.zig"
            old_build = build.read_text()
            build.write_text(old_build.replace('suite.addImport("app", app);',
                'suite.addImport("app", app);\n    suite.addImport("ui", ui.module);'))
            run(board, "zig", "build", "test")
            build.write_text(old_build)
            component.write_text(original)
            probe.write_text(before)
            print("PASS new badge compiled but had no subscriber until explicitly mounted")
    model.write_text(source.replace(marker, marker + ", flags: struct { done: bool = false } = .{}"))

    # Today's frontend also rejects the nested badge itself, before Zig type checking.
    component = board / "relay.zui"
    component.write_text(component.read_text().replace("model.sel_pos].done", "model.sel_pos].flags.done", 1))
    run(board, "zig", "build", "generate", "--color", "off", fails_with="error: ExpectedIndexedTask")
    print("PASS nested selected flag rejected by the actual component generator")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        check(Path(folder))
