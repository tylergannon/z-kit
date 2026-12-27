//! Owns range aggregation rules independently of the order in which cells are fetched.
//!
//! Numbers are dealt round-robin onto four compensated lanes, so the result is
//! defined by the sequence of numbers alone. Blanks, batch boundaries and the
//! kernel cannot change it: scalar and SIMD agree bit for bit. Each lane keeps
//! the exact rounding error of every addition (TwoSum), so 1e16 + 1 - 1e16 is 1.
//! This is about twice f64 precision, not exact: cancellation spanning more than
//! some 32 digits can still lose a small term, equally in both kernels.
//! A sum that overflows f64 on the way is #NUM!, even if a later term would
//! have brought it back in range.
const std = @import("std");
const ast = @import("ast.zig");
const t = @import("../types.zig");

const lane_count = 4;
const Vec = @Vector(lane_count, f64);

/// `scalar` is the unaccelerated reference that `simd` is measured against.
pub const Kernel = enum { scalar, simd };

/// Input is in row-major order. Never silently treat unsupported data as zero.
/// Blanks, text and booleans are skipped; dates count as their day serial.
/// SUM, MIN and MAX of nothing are 0, AVERAGE of nothing is #DIV/0!.
pub fn reduce(function: ast.Function, values: []const t.Value) !t.Value {
    var reducer = try Reducer.init(function, .simd);
    for (values) |value| reducer.add(value);
    return reducer.finish();
}

/// SUM, AVERAGE, MIN, MAX and COUNT over plain numbers, without vectors.
/// A non-finite input is #NUM!, and COUNT leaves it out.
pub fn reduceNumbersScalar(function: ast.Function, numbers: []const f64) !t.Value {
    return reduceNumbers(function, numbers, .scalar);
}

/// Same values and errors as `reduceNumbersScalar`, four numbers at a time.
pub fn reduceNumbersSimd(function: ast.Function, numbers: []const f64) !t.Value {
    return reduceNumbers(function, numbers, .simd);
}

fn reduceNumbers(function: ast.Function, numbers: []const f64, kernel: Kernel) !t.Value {
    const fold = Fold.of(function) orelse return error.Unsupported;
    var lanes = Lanes.init(fold);
    lanes.absorb(fold, kernel, numbers);
    return conclude(function, lanes.combine(fold), numbers.len);
}

/// Streams a range of any size through a fixed buffer.
pub const Reducer = struct {
    function: ast.Function,
    fold: ?Fold,
    kernel: Kernel,
    lanes: Lanes,
    /// A multiple of the lane count, so only the last flush has a tail.
    buffer: [64 * lane_count]f64 = undefined,
    buffered: usize = 0,
    numbers: u64 = 0,
    dates: u64 = 0,
    nonblank: u64 = 0,
    first_error: ?t.Value = null,

    pub fn init(function: ast.Function, kernel: Kernel) error{Unsupported}!Reducer {
        const fold = Fold.of(function);
        if (fold == null and function != .COUNTA) return error.Unsupported;
        return .{ .function = function, .fold = fold, .kernel = kernel, .lanes = .init(fold orelse .count) };
    }

    pub fn add(self: *Reducer, value: t.Value) void {
        if (value != .blank) self.nonblank += 1;
        switch (value) {
            .blank, .text, .boolean => {},
            .number => |x| if (std.math.isFinite(x)) self.push(x) else self.fail(.{ .err = .{ .code = .num } }),
            .date => {
                self.dates += 1;
                self.push(@floatFromInt(serialFromDate(value.date)));
            },
            .err => self.fail(value),
        }
    }

    pub fn finish(self: *Reducer) t.Value {
        const fold = self.fold orelse return .{ .number = @floatFromInt(self.nonblank) };
        self.flush(fold);
        if (self.function != .COUNT) if (self.first_error) |err| return err;
        const result = conclude(self.function, self.lanes.combine(fold), self.numbers);
        // The earliest or latest of a column of dates is itself a date.
        const extreme = fold == .min or fold == .max;
        if (extreme and self.dates > 0 and self.dates == self.numbers) {
            if (dateFromSerial(@trunc(result.number))) |date| return .{ .date = date };
        }
        return result;
    }

    fn fail(self: *Reducer, value: t.Value) void {
        if (self.first_error == null) self.first_error = value;
    }

    fn push(self: *Reducer, x: f64) void {
        const fold = self.fold orelse return;
        self.numbers += 1;
        self.buffer[self.buffered] = x;
        self.buffered += 1;
        if (self.buffered == self.buffer.len) self.flush(fold);
    }

    fn flush(self: *Reducer, fold: Fold) void {
        self.lanes.absorb(fold, self.kernel, self.buffer[0..self.buffered]);
        self.buffered = 0;
    }
};

fn conclude(function: ast.Function, total: f64, count: u64) t.Value {
    if (function == .COUNT) return .{ .number = total };
    if (count == 0) return if (function == .AVERAGE) .{ .err = .{ .code = .div_zero } } else .{ .number = 0 };
    const result = if (function == .AVERAGE) total / @as(f64, @floatFromInt(count)) else total;
    return if (std.math.isFinite(result)) .{ .number = result } else .{ .err = .{ .code = .num } };
}

const Fold = enum {
    sum,
    min,
    max,
    count,

    fn of(function: ast.Function) ?Fold {
        return switch (function) {
            .SUM, .AVERAGE => .sum,
            .MIN => .min,
            .MAX => .max,
            .COUNT => .count,
            else => null,
        };
    }
};

const Lanes = struct {
    total: [lane_count]f64,
    /// Rounding error of a sum. For MIN and MAX, NaN once an input was not finite.
    carry: [lane_count]f64 = @splat(0),

    fn init(fold: Fold) Lanes {
        return .{ .total = @splat(switch (fold) {
            .sum, .count => 0,
            .min => std.math.inf(f64),
            .max => -std.math.inf(f64),
        }) };
    }

    /// Every call but the last must pass a multiple of the lane count.
    fn absorb(self: *Lanes, fold: Fold, kernel: Kernel, numbers: []const f64) void {
        switch (fold) {
            inline else => |f| switch (kernel) {
                .scalar => self.absorbScalar(f, numbers),
                .simd => self.absorbSimd(f, numbers),
            },
        }
    }

    fn absorbScalar(self: *Lanes, comptime fold: Fold, numbers: []const f64) void {
        for (numbers, 0..) |x, i| {
            const lane = i % lane_count;
            const total = self.total[lane];
            switch (fold) {
                .sum => {
                    const next = total + x;
                    self.carry[lane] += twoSumError(f64, total, x, next);
                    self.total[lane] = next;
                },
                .min => {
                    self.carry[lane] += x * 0;
                    self.total[lane] = if (x < total) x else total;
                },
                .max => {
                    self.carry[lane] += x * 0;
                    self.total[lane] = if (x > total) x else total;
                },
                .count => self.total[lane] = total + @as(f64, if (x - x == 0) 1 else 0),
            }
        }
    }

    fn absorbSimd(self: *Lanes, comptime fold: Fold, numbers: []const f64) void {
        const whole = numbers.len - numbers.len % lane_count;
        var total: Vec = self.total;
        var carry: Vec = self.carry;
        var i: usize = 0;
        while (i < whole) : (i += lane_count) {
            const x: Vec = numbers[i..][0..lane_count].*;
            switch (fold) {
                .sum => {
                    const next = total + x;
                    carry += twoSumError(Vec, total, x, next);
                    total = next;
                },
                .min => {
                    carry += x * @as(Vec, @splat(0));
                    total = @select(f64, x < total, x, total);
                },
                .max => {
                    carry += x * @as(Vec, @splat(0));
                    total = @select(f64, x > total, x, total);
                },
                .count => total += @select(f64, x - x == @as(Vec, @splat(0)), @as(Vec, @splat(1)), @as(Vec, @splat(0))),
            }
        }
        self.total = total;
        self.carry = carry;
        self.absorbScalar(fold, numbers[whole..]);
    }

    fn combine(self: Lanes, fold: Fold) f64 {
        var total = self.total[0];
        switch (fold) {
            .sum => {
                var carry: f64 = 0;
                for (self.total[1..] ++ self.carry[0..]) |x| {
                    const next = total + x;
                    carry += twoSumError(f64, total, x, next);
                    total = next;
                }
                return total + carry;
            },
            .count => {
                for (self.total[1..]) |x| total += x;
                return total;
            },
            .min, .max => {
                for (self.total[1..]) |x| if (if (fold == .min) x < total else x > total) {
                    total = x;
                };
                for (self.carry) |x| if (std.math.isNan(x)) return x;
                return total + 0.0; // -0 becomes 0.
            },
        }
    }
};

/// What rounding dropped from `sum = a + b`, exact unless the sum overflows.
fn twoSumError(comptime T: type, a: T, b: T, sum: T) T {
    const b_part = sum - a;
    return (a - (sum - b_part)) + (b - b_part);
}

pub const Date = @FieldType(t.Value, "date");

/// Days since 1899-12-30 in the proleptic Gregorian calendar, the day numbers
/// Calc uses for every date since 1582.
pub fn serialFromDate(date: Date) i64 {
    // Years start in March so the leap day comes last.
    const month: i64 = date.month;
    const year = @as(i64, date.year) - @intFromBool(month <= 2);
    const day_of_year = @divFloor(153 * @mod(month - 3, 12) + 2, 5) + date.day - 1;
    const leap_days = @divFloor(year, 4) - @divFloor(year, 100) + @divFloor(year, 400);
    return year * 365 + leap_days + day_of_year - 693_899;
}

/// Null outside years 1 to 9999.
pub fn dateFromSerial(serial: i64) ?Date {
    if (serial < serialFromDate(.{ .year = 1, .month = 1, .day = 1 }) or
        serial > serialFromDate(.{ .year = 9999, .month = 12, .day = 31 })) return null;
    const days = serial + 693_899;
    const era = @divFloor(days, 146_097);
    const day_of_era = @mod(days, 146_097);
    const year_of_era = @divFloor(day_of_era - @divFloor(day_of_era, 1460) + @divFloor(day_of_era, 36_524) - @divFloor(day_of_era, 146_096), 365);
    const day_of_year = day_of_era - (365 * year_of_era + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100));
    const shifted = @divFloor(5 * day_of_year + 2, 153);
    const month = if (shifted < 10) shifted + 3 else shifted - 9;
    return .{
        .year = @intCast(era * 400 + year_of_era + @intFromBool(month <= 2)),
        .month = @intCast(month),
        .day = @intCast(day_of_year - @divFloor(153 * shifted + 2, 5) + 1),
    };
}
