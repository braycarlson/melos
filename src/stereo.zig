const std = @import("std");

const assert = std.debug.assert;

const Stereo = @This();

left: [frame_samples]f32,
right: [frame_samples]f32,

pub const Gains = struct {
    left: f32,
    right: f32,

    pub const centre: Gains = .{ .left = 1, .right = 1 };
};

pub const Ramp = struct {
    end: Gains,
    start: Gains,
};

const Lanes = @Vector(lane_count, f32);

pub const frame_samples: u32 = 480;
pub const gain_max: f32 = std.math.sqrt2;
const chunk_count: u32 = @divExact(frame_samples, lane_count);
const lane_count: u32 = std.simd.suggestVectorLength(f32) orelse 4;

pub const silent: Stereo = .{
    .left = @splat(0),
    .right = @splat(0),
};

pub const shares = shares: {
    const count: f32 = @floatFromInt(frame_samples);
    var result: [frame_samples]f32 = undefined;

    for (&result, 0..) |*share, index| share.* = @as(f32, @floatFromInt(index + 1)) / count;

    break :shares result;
};

comptime {
    assert(frame_samples == 480);
    assert(gain_max > 1);
    assert(chunk_count * lane_count == frame_samples);
}

pub fn gains_of(pan: f32) Gains {
    assert(std.math.isFinite(pan));
    assert(@abs(pan) <= 1);

    const angle: f32 = (pan + 1) * std.math.pi / 4.0;

    const result: Gains = .{
        .left = gain_max * @cos(angle),
        .right = gain_max * @sin(angle),
    };

    assert(result.left >= -1e-6);
    assert(result.right >= -1e-6);

    return result;
}

pub fn fill(stereo: *Stereo, mono: *const [frame_samples]f32) void {
    assert(mono.len == frame_samples);
    assert(stereo.left.len == frame_samples);

    stereo.left = mono.*;
    stereo.right = mono.*;
}

pub fn add(stereo: *Stereo, mono: *const [frame_samples]f32, gains: Gains) void {
    assert(gains.left >= -1e-6);
    assert(gains.right >= -1e-6);
    assert(disjoint(stereo, mono));

    const gain_left: Lanes = @splat(gains.left);
    const gain_right: Lanes = @splat(gains.right);

    for (0..chunk_count) |chunk| {
        const first = chunk * lane_count;
        const sample: Lanes = mono[first..][0..lane_count].*;
        const left = stereo.left[first..][0..lane_count];
        const right = stereo.right[first..][0..lane_count];

        left.* = @as(Lanes, left.*) + gain_left * sample;
        right.* = @as(Lanes, right.*) + gain_right * sample;
    }
}

pub fn add_ramp(stereo: *Stereo, mono: *const [frame_samples]f32, ramp: Ramp) void {
    assert(ramp.start.left >= -1e-6);
    assert(ramp.end.right >= -1e-6);

    assert(disjoint(stereo, mono));

    const start_left: Lanes = @splat(ramp.start.left);
    const start_right: Lanes = @splat(ramp.start.right);
    const delta_left: Lanes = @splat(ramp.end.left - ramp.start.left);
    const delta_right: Lanes = @splat(ramp.end.right - ramp.start.right);

    for (0..chunk_count) |chunk| {
        const first = chunk * lane_count;
        const sample: Lanes = mono[first..][0..lane_count].*;
        const share: Lanes = shares[first..][0..lane_count].*;
        const left = stereo.left[first..][0..lane_count];
        const right = stereo.right[first..][0..lane_count];

        left.* = @as(Lanes, left.*) + (start_left + delta_left * share) * sample;
        right.* = @as(Lanes, right.*) + (start_right + delta_right * share) * sample;
    }
}

fn disjoint(stereo: *const Stereo, mono: *const [frame_samples]f32) bool {
    assert(@intFromPtr(stereo) != 0);
    assert(@intFromPtr(mono) != 0);

    const stereo_first = @intFromPtr(stereo);
    const mono_first = @intFromPtr(mono);

    if (mono_first + @sizeOf([frame_samples]f32) <= stereo_first) return true;

    return stereo_first + @sizeOf(Stereo) <= mono_first;
}

pub fn finite(stereo: *const Stereo) bool {
    assert(stereo.left.len == frame_samples);
    assert(stereo.right.len == frame_samples);

    for (stereo.left, stereo.right) |left, right| {
        if (!std.math.isFinite(left)) return false;
        if (!std.math.isFinite(right)) return false;
    }

    return true;
}

const testing = std.testing;

test "the pan law keeps the power constant and puts unity gain in the centre" {
    const centre = gains_of(0);

    try testing.expectApproxEqAbs(@as(f32, 1), centre.left, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1), centre.right, 1e-6);

    const hard_left = gains_of(-1);

    try testing.expectApproxEqAbs(gain_max, hard_left.left, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0), hard_left.right, 1e-6);

    var previous = gains_of(-1);

    for (1..41) |step| {
        const pan: f32 = -1 + @as(f32, @floatFromInt(step)) / 20;
        const gains = gains_of(@min(pan, 1));
        const power = gains.left * gains.left + gains.right * gains.right;

        try testing.expectApproxEqAbs(@as(f32, 2), power, 1e-5);
        try testing.expect(gains.left <= previous.left);
        try testing.expect(gains.right >= previous.right);

        previous = gains;
    }
}

test "a centred voice added to silence matches the voice filled into both channels" {
    var mono: [frame_samples]f32 = undefined;

    for (&mono, 0..) |*sample, index| sample.* = @sin(0.01 * @as(f32, @floatFromInt(index)));

    var added = silent;
    var filled: Stereo = undefined;

    added.add(&mono, gains_of(0));
    filled.fill(&mono);

    for (added.left, filled.left) |left, expected| {
        try testing.expectApproxEqAbs(expected, left, 1e-6);
    }

    for (added.right, filled.right) |right, expected| {
        try testing.expectApproxEqAbs(expected, right, 1e-6);
    }

    try testing.expect(added.finite());
}

test "a ramp between equal gains matches a plain add and ends on its end gains" {
    var mono: [frame_samples]f32 = undefined;

    for (&mono, 0..) |*sample, index| sample.* = @cos(0.02 * @as(f32, @floatFromInt(index)));

    const gains = gains_of(-0.4);
    var ramped = silent;
    var plain = silent;

    ramped.add_ramp(&mono, .{ .end = gains, .start = gains });
    plain.add(&mono, gains);

    try testing.expectEqualSlices(f32, &plain.left, &ramped.left);
    try testing.expectEqualSlices(f32, &plain.right, &ramped.right);

    var moving = silent;
    const start = gains_of(-1);
    const end = gains_of(1);
    const last = frame_samples - 1;
    const middle = @divExact(frame_samples, 2) - 1;

    moving.add_ramp(&mono, .{ .end = end, .start = start });

    try testing.expectApproxEqAbs(end.left * mono[last], moving.left[last], 1e-6);
    try testing.expectApproxEqAbs(end.right * mono[last], moving.right[last], 1e-6);

    const halfway = (start.left + end.left) / 2.0 * mono[middle];

    try testing.expectApproxEqAbs(halfway, moving.left[middle], 1e-6);
}
