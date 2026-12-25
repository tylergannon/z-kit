//! Locks the portable test roster for the six-lane contract's non-GTK code.
test {
    _ = @import("types.zig");
    _ = @import("model/grid.zig");
    _ = @import("model/history.zig");
    _ = @import("model/tests.zig");
    _ = @import("formula/ast.zig");
    _ = @import("formula/lexer.zig");
    _ = @import("formula/parser.zig");
    _ = @import("formula/syntax_tests.zig");
    _ = @import("formula/eval.zig");
    _ = @import("formula/reduce.zig");
    _ = @import("formula/eval_tests.zig");
    _ = @import("recalc/engine.zig");
    _ = @import("recalc/jobs.zig");
    _ = @import("recalc/tests.zig");
    _ = @import("io/csv.zig");
    _ = @import("io/workbook.zig");
    _ = @import("io/tests.zig");
}

test {
    try @import("discovery.zig").check();
}
