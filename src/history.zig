const std = @import("std");

const assert = std.debug.assert;

const History = @This();

samples: [capacity]f32,
written: u64,

pub const Place = struct {
    fraction: f32,
    index: u64,
};

pub const capacity: u32 = 16384;
pub const start: u64 = capacity;
const fraction_max: f32 = 1 - std.math.floatEps(f32) / 2;
const mask: u64 = capacity - 1;

comptime {
    assert(std.math.isPowerOfTwo(capacity));
    assert(start >= capacity);
    assert(fraction_max < 1);
    assert(fraction_max == std.math.nextAfter(f32, 1, 0));
}

pub fn init(history: *History) void {
    assert(history.samples.len == capacity);
    assert(start == capacity);

    history.samples = @splat(0);
    history.written = start;

    assert(history.oldest() == 0);
}

pub fn append(history: *History, samples: []const f32) void {
    assert(samples.len <= capacity);
    assert(history.written >= start);

    for (samples) |sample| {
        assert(std.math.isFinite(sample));

        history.samples[history.written & mask] = sample;
        history.written += 1;
    }

    assert(history.oldest() + capacity == history.written);
}

pub fn oldest(history: *const History) u64 {
    assert(history.written >= start);
    assert(history.written >= capacity);

    return history.written - capacity;
}

pub fn at(history: *const History, index: u64) f32 {
    assert(index < history.written);
    assert(index >= history.oldest());

    return history.samples[index & mask];
}

pub fn read(history: *const History, first: u64, target: []f32) void {
    assert(target.len <= capacity);
    assert(first >= history.oldest());
    assert(first + target.len <= history.written);

    const offset: usize = @intCast(first & mask);
    const head = @min(target.len, capacity - offset);

    @memcpy(target[0..head], history.samples[offset..][0..head]);
    @memcpy(target[head..], history.samples[0 .. target.len - head]);
}

pub fn interpolated(history: *const History, position: f64) f32 {
    assert(position >= @as(f64, @floatFromInt(history.oldest() + 1)));
    assert(position + 2 < @as(f64, @floatFromInt(history.written)));

    const place = place_of(position);
    const before = history.at(place.index - 1);
    const current = history.at(place.index);
    const after = history.at(place.index + 1);
    const later = history.at(place.index + 2);

    return hermite(.{ before, current, after, later }, place.fraction);
}

pub fn place_of(position: f64) Place {
    assert(position >= 0);
    assert(std.math.isFinite(position));

    const whole: i64 = @intFromFloat(position);
    const narrowed: f32 = @floatCast(position - @as(f64, @floatFromInt(whole)));

    const result: Place = .{
        .fraction = @min(narrowed, fraction_max),
        .index = @intCast(whole),
    };

    assert(result.fraction >= 0);
    assert(result.fraction < 1);

    return result;
}

pub fn hermite(points: [4]f32, fraction: f32) f32 {
    assert(fraction >= 0);
    assert(fraction < 1);
    assert(std.math.isFinite(points[1]));

    const slope = 0.5 * (points[2] - points[0]);
    const curve = points[0] - 2.5 * points[1] + 2 * points[2] - 0.5 * points[3];
    const twist = 0.5 * (points[3] - points[0]) + 1.5 * (points[1] - points[2]);
    const result = ((twist * fraction + curve) * fraction + slope) * fraction + points[1];

    assert(std.math.isFinite(result));

    return result;
}

const testing = std.testing;

test "an appended sample reads back at its index, and the oldest index trails by the capacity" {
    const history = try testing.allocator.create(History);
    defer testing.allocator.destroy(history);

    history.init();

    const values = [_]f32{ 0.25, -0.5, 0.75 };

    history.append(&values);

    try testing.expectEqual(start + 3, history.written);
    try testing.expectEqual(@as(f32, -0.5), history.at(start + 1));
    try testing.expectEqual(@as(f32, 0), history.at(start - 1));
    try testing.expectEqual(history.written - capacity, history.oldest());
}

test "a read across the end of the ring returns the samples that at returns one by one" {
    const history = try testing.allocator.create(History);
    defer testing.allocator.destroy(history);

    history.init();

    var block: [1000]f32 = undefined;

    for (0..17) |round| {
        for (&block, 0..) |*sample, index| sample.* = @floatFromInt(round * 1000 + index);

        history.append(&block);
    }

    var target: [700]f32 = undefined;
    const first: u64 = 2 * capacity - 300;

    try testing.expect((first & mask) + target.len > capacity);
    try testing.expect(first >= history.oldest());

    history.read(first, &target);

    for (target, 0..) |sample, offset| try testing.expectEqual(history.at(first + offset), sample);
}

test "interpolation passes through the samples and follows a line exactly" {
    const history = try testing.allocator.create(History);
    defer testing.allocator.destroy(history);

    history.init();

    var ramp: [64]f32 = undefined;

    for (&ramp, 0..) |*sample, index| sample.* = 0.01 * @as(f32, @floatFromInt(index));

    history.append(&ramp);

    const base: f64 = @floatFromInt(start);

    try testing.expectEqual(ramp[10], history.interpolated(base + 10));
    try testing.expectApproxEqAbs(@as(f32, 0.105), history.interpolated(base + 10.5), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.3125), history.interpolated(base + 31.25), 1e-6);
}

test "a position a rounding step short of the next sample reads that sample" {
    const history = try testing.allocator.create(History);
    defer testing.allocator.destroy(history);

    history.init();

    var ramp: [64]f32 = undefined;

    for (&ramp, 0..) |*sample, index| sample.* = 0.01 * @as(f32, @floatFromInt(index));

    history.append(&ramp);

    const close: f64 = @as(f64, @floatFromInt(start + 11)) - 1e-9;
    const place = place_of(close);
    const narrowed: f32 = @floatCast(close - @floor(close));

    try testing.expectEqual(@as(f32, 1), narrowed);
    try testing.expectEqual(start + 10, place.index);
    try testing.expect(place.fraction < 1);
    try testing.expectApproxEqAbs(ramp[11], history.interpolated(close), 1e-6);
}

test "interpolation of a slow sine stays within a hundredth of a percent of the true value" {
    const history = try testing.allocator.create(History);
    defer testing.allocator.destroy(history);

    history.init();

    var sine: [512]f32 = undefined;
    const step = std.math.tau / 96.0;

    for (&sine, 0..) |*sample, index| sample.* = @sin(step * @as(f32, @floatFromInt(index)));

    history.append(&sine);

    var offset: f64 = 4;

    while (offset < 500) : (offset += 0.37) {
        const truth: f32 = @floatCast(@sin(step * offset));
        const value = history.interpolated(@as(f64, @floatFromInt(start)) + offset);

        try testing.expectApproxEqAbs(truth, value, 1e-4);
    }
}
