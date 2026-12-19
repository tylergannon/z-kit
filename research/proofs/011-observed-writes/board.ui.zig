const domain = @import("domain");

pub fn badge(model: *const domain.Model, i: usize) u16 {
    return if (model.tasks[i].flags.done) 2 else 0;
}

pub fn alert(model: *const domain.Model, i: usize) u16 {
    const flags = &model.tasks[i].flags;
    return if (!flags.done and flags.urgent) 1 else 0;
}

pub fn summary(model: *const domain.Model, i: usize) u16 {
    return domain.score(model.tasks[i].flags);
}

pub fn inspector(model: *const domain.Model, _: usize) u16 {
    return if (!model.open) 0 else model.tasks[model.selected].owner orelse 42;
}

pub fn points(model: *const domain.Model, i: usize) u16 {
    return model.tasks[i].points;
}

pub fn select(model: *domain.Model, i: usize) void {
    model.selected = i;
}

pub fn fold(model: *domain.Model, _: usize) void {
    model.open = !model.open;
}

pub fn toggle(model: *domain.Model, i: usize) void {
    const flags = &model.tasks[i].flags;
    flags.urgent = !flags.urgent;
}

pub fn complete(model: *domain.Model, i: usize) void {
    model.tasks[i].flags.done = true;
    model.tasks[i].points = model.tasks[i].points +| 1;
}

pub fn assign(model: *domain.Model, i: usize) void {
    model.tasks[i].owner = 7;
}

pub fn release(model: *domain.Model, i: usize) void {
    model.tasks[i].owner = null;
}

pub fn useFlags(model: *domain.Model, i: usize) void {
    model.tasks[i].flags = model.tasks[model.selected].flags;
}

pub fn replace(model: *domain.Model, i: usize) void {
    model.tasks[i] = model.tasks[model.selected];
}

pub fn swap(model: *domain.Model, i: usize) void {
    const old = model.tasks[i];
    model.tasks[i] = model.tasks[model.selected];
    model.tasks[model.selected] = old;
}

pub fn advance(model: *domain.Model, i: usize) void {
    const old = &model.tasks[model.selected];
    model.selected = i;
    old.flags.done = !old.flags.done;
}
