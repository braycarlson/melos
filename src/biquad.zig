const std = @import("std");

const assert = std.debug.assert;

const Biquad = @This();

feedback_first: f32,
feedback_second: f32,
forward_first: f32,
forward_second: f32,
forward_zero: f32,
state_first: f32,
state_second: f32,

pub const Kind = enum {
    band_pass,
    high_pass,
    low_pass,
};

pub const Design = struct {
    frequency: f32,
    kind: Kind,
    quality: f32,
};

const Coefficients = struct {
    feedback_first: f64,
    feedback_second: f64,
    feedback_zero: f64,
    forward_first: f64,
    forward_second: f64,
    forward_zero: f64,
};

const Polynomial = struct {
    first: f64,
    omega: f64,
    second: f64,
    zero: f64,
};

pub const flush_level: f32 = 1e-15;
pub const sample_rate: u32 = 48000;

comptime {
    assert(sample_rate % 100 == 0);
}

pub fn design(request: Design) Biquad {
    const nyquist: f32 = @floatFromInt(@divExact(sample_rate, 2));

    assert(request.frequency > 0);
    assert(request.frequency < nyquist);
    assert(request.quality > 0);

    var result: Biquad = switch (request.kind) {
        .band_pass => normalized(&band_coefficients(request)),
        .high_pass => normalized(&high_pass_coefficients(request)),
        .low_pass => low_pass_design(request),
    };

    result.state_first = 0;
    result.state_second = 0;

    assert(!std.math.isNan(result.forward_zero));

    return result;
}

pub fn retune(biquad: *Biquad, request: Design) void {
    assert(!std.math.isNan(biquad.state_first));
    assert(!std.math.isNan(biquad.state_second));
    assert(request.frequency > 0);
    assert(request.quality > 0);

    const state_first = biquad.state_first;
    const state_second = biquad.state_second;

    biquad.* = design(request);
    biquad.state_first = state_first;
    biquad.state_second = state_second;
}

pub fn process(biquad: *Biquad, sample: f32) f32 {
    assert(!std.math.isNan(sample));
    assert(!std.math.isNan(biquad.state_first));

    const result = biquad.forward_zero * sample + biquad.state_first;
    const recursion_first = biquad.feedback_first * result;
    const recursion_second = biquad.feedback_second * result;

    biquad.state_first = biquad.forward_first * sample - recursion_first + biquad.state_second;
    biquad.state_second = biquad.forward_second * sample - recursion_second;

    assert(!std.math.isNan(result));

    return result;
}

pub fn residue(biquad: *const Biquad) f32 {
    assert(!std.math.isNan(biquad.state_first));
    assert(!std.math.isNan(biquad.state_second));

    const result = @abs(biquad.state_first) + @abs(biquad.state_second);

    assert(result >= 0);

    return result;
}

pub fn flush(biquad: *Biquad) void {
    const residue_before = biquad.residue();

    assert(std.math.isFinite(residue_before));

    if (residue_before >= flush_level) return;

    biquad.state_first = 0;
    biquad.state_second = 0;

    assert(biquad.residue() == 0);
}

fn low_pass_design(request: Design) Biquad {
    assert(request.kind == .low_pass);
    assert(request.quality > 0);

    const rate: f32 = @floatFromInt(sample_rate);
    const cycles: f32 = std.math.tau * request.frequency;
    const omega = cycles / rate;
    const cosine = @cos(omega);
    const sine: f32 = @sin(omega);
    const quality_double: f32 = 2 * request.quality;
    const alpha = sine / quality_double;
    const norm: f32 = 1 + alpha;
    const shared: f32 = (1 - cosine) * 0.5;
    const middle: f32 = 1 - cosine;

    return .{
        .feedback_first = -2 * cosine / norm,
        .feedback_second = (1 - alpha) / norm,
        .forward_first = middle / norm,
        .forward_second = shared / norm,
        .forward_zero = shared / norm,
        .state_first = 0,
        .state_second = 0,
    };
}

fn band_coefficients(request: Design) Coefficients {
    assert(request.kind == .band_pass);
    assert(request.quality > 0);

    const omega = omega_of(request.frequency);
    const alpha: f64 = @sin(omega) / (2 * @as(f64, request.quality));

    const result: Coefficients = .{
        .feedback_first = -2 * @cos(omega),
        .feedback_second = 1 - alpha,
        .feedback_zero = 1 + alpha,
        .forward_first = 0,
        .forward_second = -alpha,
        .forward_zero = alpha,
    };

    assert(result.feedback_zero > 1);

    return result;
}

fn high_pass_coefficients(request: Design) Coefficients {
    assert(request.kind == .high_pass);
    assert(request.quality > 0);

    const omega = omega_of(request.frequency);
    const cosine: f64 = @cos(omega);
    const alpha: f64 = @sin(omega) / (2 * @as(f64, request.quality));
    const shared: f64 = (1 + cosine) / 2.0;

    const result: Coefficients = .{
        .feedback_first = -2 * cosine,
        .feedback_second = 1 - alpha,
        .feedback_zero = 1 + alpha,
        .forward_first = -(1 + cosine),
        .forward_second = shared,
        .forward_zero = shared,
    };

    assert(result.feedback_zero > 1);
    assert(result.forward_zero > 0);

    return result;
}

fn normalized(coefficients: *const Coefficients) Biquad {
    assert(coefficients.feedback_zero > 0);
    assert(!std.math.isNan(coefficients.forward_zero));

    const norm = coefficients.feedback_zero;

    return .{
        .feedback_first = @floatCast(coefficients.feedback_first / norm),
        .feedback_second = @floatCast(coefficients.feedback_second / norm),
        .forward_first = @floatCast(coefficients.forward_first / norm),
        .forward_second = @floatCast(coefficients.forward_second / norm),
        .forward_zero = @floatCast(coefficients.forward_zero / norm),
        .state_first = 0,
        .state_second = 0,
    };
}

fn omega_of(frequency: f32) f64 {
    const rate: f64 = @floatFromInt(sample_rate);

    assert(frequency > 0);
    assert(frequency < rate / 2);

    return std.math.tau * @as(f64, frequency) / rate;
}

const testing = std.testing;

const Curve = struct {
    corner: f32,
    frequency: f32,
};

const Tone = struct {
    amplitude: f32,
    frequency: f32,
};

fn magnitude(biquad: *const Biquad, frequency: f32) f32 {
    const nyquist: f32 = @floatFromInt(@divExact(sample_rate, 2));

    assert(frequency > 0);
    assert(frequency < nyquist);

    const rate: f64 = @floatFromInt(sample_rate);
    const cycles: f64 = std.math.tau * @as(f64, frequency);
    const omega: f64 = cycles / rate;

    const numerator: f64 = response_of(&.{
        .first = biquad.forward_first,
        .omega = omega,
        .second = biquad.forward_second,
        .zero = biquad.forward_zero,
    });

    const denominator: f64 = response_of(&.{
        .first = biquad.feedback_first,
        .omega = omega,
        .second = biquad.feedback_second,
        .zero = 1,
    });

    const result: f32 = @floatCast(numerator / denominator);

    assert(result >= 0);

    return result;
}

fn response_of(polynomial: *const Polynomial) f64 {
    assert(polynomial.omega > 0);
    assert(polynomial.omega < std.math.pi);

    const omega = polynomial.omega;

    const real = polynomial.zero + polynomial.first * @cos(omega) + polynomial.second * @cos(
        2 * omega,
    );

    const imaginary = -(polynomial.first * @sin(omega) + polynomial.second * @sin(2 * omega));
    const result = @sqrt(real * real + imaginary * imaginary);

    assert(result >= 0);

    return result;
}

fn gain_measured(biquad: *Biquad, tone: Tone) f32 {
    assert(tone.frequency > 0);
    assert(tone.amplitude > 0);

    const rate: f64 = @floatFromInt(sample_rate);
    var real: f64 = 0;
    var imaginary: f64 = 0;

    for (0..2 * sample_rate) |index| {
        const position: f64 = @floatFromInt(index);
        const angle = std.math.tau * @as(f64, tone.frequency) * position / rate;
        const input: f32 = @floatCast(@as(f64, tone.amplitude) * @sin(angle));
        const output: f64 = biquad.process(input);

        if (index < sample_rate) continue;

        real += output * @cos(angle);
        imaginary += output * @sin(angle);
    }

    const amplitude: f64 = 2 * @sqrt(real * real + imaginary * imaginary) / rate;
    const result: f32 = @floatCast(amplitude / tone.amplitude);

    assert(result > 0);

    return result;
}

fn butterworth_high_of(curve: Curve) f32 {
    assert(curve.frequency > 0);
    assert(curve.corner > 0);

    const rate: f64 = @floatFromInt(sample_rate);
    const warped: f64 = @tan(std.math.pi * @as(f64, curve.frequency) / rate);
    const warped_corner: f64 = @tan(std.math.pi * @as(f64, curve.corner) / rate);
    const ratio = warped_corner / warped;
    const result: f32 = @floatCast(1 / @sqrt(1 + std.math.pow(f64, ratio, 4)));

    assert(result > 0);
    assert(result <= 1);

    return result;
}

fn butterworth_of(curve: Curve) f32 {
    assert(curve.frequency > 0);
    assert(curve.corner > 0);

    const rate: f64 = @floatFromInt(sample_rate);
    const warped: f64 = @tan(std.math.pi * @as(f64, curve.frequency) / rate);
    const warped_corner: f64 = @tan(std.math.pi * @as(f64, curve.corner) / rate);
    const ratio = warped / warped_corner;
    const result: f32 = @floatCast(1 / @sqrt(1 + std.math.pow(f64, ratio, 8)));

    assert(result > 0);
    assert(result <= 1);

    return result;
}

test "a band pass peaks at unity on its centre and falls away a decade off" {
    const band = design(.{ .frequency = 1000, .kind = .band_pass, .quality = 4 });

    try testing.expectApproxEqAbs(@as(f32, 1), band.magnitude(1000), 1e-4);
    try testing.expect(band.magnitude(100) < 0.03);
    try testing.expect(band.magnitude(10000) < 0.03);
    try testing.expect(band.magnitude(1130) > 0.7);
}

test "two low pass sections in Butterworth order follow the fourth order Butterworth curve" {
    const corner: f32 = 5000;

    const qualities = [_]f32{
        1.0 / (2.0 * @cos(std.math.pi / 8.0)),
        1.0 / (2.0 * @cos(3.0 * std.math.pi / 8.0)),
    };

    var sections: [qualities.len]Biquad = undefined;

    for (&sections, qualities) |*section, quality| {
        section.* = design(.{ .frequency = corner, .kind = .low_pass, .quality = quality });

        try testing.expectApproxEqAbs(quality, section.magnitude(corner), 1e-4);
    }

    for ([_]f32{ 100, 1000, 3000, 5000, 8000, 12_000, 20_000 }) |frequency| {
        const expected = butterworth_of(.{ .corner = corner, .frequency = frequency });
        const response = sections[0].magnitude(frequency) * sections[1].magnitude(frequency);

        try testing.expectApproxEqAbs(expected, response, 1e-4);
    }

    const tone: Tone = .{ .amplitude = 0.1, .frequency = corner };
    const measured = gain_measured(&sections[1], tone);

    try testing.expectApproxEqAbs(sections[1].magnitude(corner), measured, 1e-3);
}

test "a high pass in Butterworth form follows the second order curve and blocks a constant" {
    const corner: f32 = 200;
    var section = design(.{ .frequency = corner, .kind = .high_pass, .quality = std.math.sqrt1_2 });

    for ([_]f32{ 25, 50, 100, 200, 400, 1000, 10_000 }) |frequency| {
        const expected = butterworth_high_of(.{ .corner = corner, .frequency = frequency });

        try testing.expectApproxEqAbs(expected, section.magnitude(frequency), 1e-4);
    }

    const zero_sum = section.forward_zero + section.forward_first + section.forward_second;
    const pole_sum = 1 + section.feedback_first + section.feedback_second;
    const rounding_bound = 8 * std.math.floatEps(f32) / pole_sum;
    var output: f32 = 1;

    for (0..sample_rate) |_| output = section.process(1);

    try testing.expectEqual(@as(f32, 0), zero_sum);
    try testing.expect(@abs(output) < rounding_bound);

    const tone: Tone = .{ .amplitude = 0.1, .frequency = 100 };

    section = design(.{ .frequency = corner, .kind = .high_pass, .quality = std.math.sqrt1_2 });

    try testing.expectApproxEqAbs(section.magnitude(100), gain_measured(&section, tone), 1e-3);
}

test "a filter left in silence flushes to exact zero without holding a subnormal state" {
    var biquad = design(.{ .frequency = 60, .kind = .band_pass, .quality = 8 });
    var frames_flushed: u32 = 0;

    _ = biquad.process(1);

    for (0..2000) |_| {
        for (0..480) |_| _ = biquad.process(0);

        const residue_kept = biquad.residue();

        biquad.flush();

        if (residue_kept > 0) try testing.expect(residue_kept >= std.math.floatMin(f32));
        if (residue_kept >= flush_level) try testing.expectEqual(residue_kept, biquad.residue());
        if (biquad.residue() == 0) frames_flushed += 1;
    }

    try testing.expect(frames_flushed > 1000);
    try testing.expectEqual(@as(f32, 0), biquad.state_first);
    try testing.expectEqual(@as(f32, 0), biquad.state_second);
}

test "a fresh filter holds no state and a sample leaves some behind" {
    var biquad = design(.{ .frequency = 1000, .kind = .band_pass, .quality = 2 });

    try testing.expectEqual(@as(f32, 0), biquad.residue());

    _ = biquad.process(0.5);

    try testing.expect(biquad.residue() > 0);
}
