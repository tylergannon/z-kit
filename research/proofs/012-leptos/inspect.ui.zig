const domain = @import("domain");

pub fn rowOnly(model: *const domain.Model, _: usize) u16 {
    return model.tasks[model.selected].title;
}

pub fn inspector(model: *const domain.Model, _: usize) u16 {
    const task = &model.tasks[model.selected];
    return if (task.present) task.title else 0;
}

pub fn member(model: *const domain.Model, i: usize) u16 {
    return if (model.tasks[i].present) 1 else 0;
}

pub fn select(model: *domain.Model, i: usize) void {
    model.selected = i;
}

pub fn insert(model: *domain.Model, i: usize) void {
    model.tasks[i].present = true;
}

pub fn remove(model: *domain.Model, i: usize) void {
    model.tasks[i].present = false;
}

pub fn rename(model: *domain.Model, i: usize) void {
    model.tasks[i].title = model.tasks[i].title +| 1;
}

pub fn edit(model: *domain.Model, i: usize) void {
    reopen(&model.tasks[i]);
}

// As ordinary Zig this takes a pointer. The component build specializes it
// for a tracked task. The field assignments remain ordinary source.
fn reopen(item: *domain.Task) void {
    item.present = true;
    item.title = item.title +| 1;
}

pub fn editPrevious(model: *domain.Model, i: usize) void {
    const previous = &model.tasks[model.selected];
    model.selected = i;
    reopen(previous);
}

pub fn compareSnapshot(model: *domain.Model, i: usize) void {
    const before = model.tasks[i];
    reopen(&model.tasks[i]);
    model.tasks[i].title = domain.score(before);
}

pub fn throughHelper(model: *const domain.Model, i: usize) u16 {
    return titleOf(model.tasks[i]);
}

fn titleOf(task: domain.Task) u16 {
    return task.title;
}
