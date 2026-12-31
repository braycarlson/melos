const std = @import("std");

const Biquad = @import("biquad.zig");
const Stereo = @import("stereo.zig");

const assert = std.debug.assert;

const Rack = @This();

gain: f32,
modules: [slots_max]Module,

pub const Kind = enum(u2) {
    off,
    filter,
    tube,
    ring,
};

pub const Slot = struct {
    kind: Kind,
    horizontal: f32,
    vertical: f32,
};

pub const Settings = struct {
    gain_db: f32,
    slots: [slots_max]Slot,

    pub const neutral: Settings = .{
        .gain_db = 0,
        .slots = @splat(.{ .kind = .off, .horizontal = 0, .vertical = 0 }),
    };

    pub fn active(settings: *const Settings) bool {
        assert(settings.gain_db >= gain_db_min);
        assert(settings.gain_db <= gain_db_max);

        if (settings.gain_db != 0) return true;

        for (settings.slots) |slot| {
            if (slot.kind != .off) return true;
        }

        return false;
    }
};

const Module = struct {
    filter: Filter,
    ring: Ring,
    slot: Slot,
    tube: Tube,

    const clean: Module = .{
        .filter = .clean,
        .ring = .clean,
        .slot = .{ .kind = .off, .horizontal = 0, .vertical = 0 },
        .tube = .clean,
    };
};

const Filter = struct {
    left: Integrators,
    right: Integrators,

    const clean: Filter = .{ .left = .clean, .right = .clean };
};

const Integrators = struct {
    band: f32,
    low: f32,

    const clean: Integrators = .{ .band = 0, .low = 0 };
};

const Coefficients = struct {
    damping: f32,
    first: f32,
    second: f32,
    third: f32,
};

const Tuning = struct {
    damping: f32,
    warped: f32,
};

const Ring = struct {
    phase: f64,

    const clean: Ring = .{ .phase = 0 };
};

const Tube = struct {
    envelope: f32,
    gain: f32,
    left: Oversampler,
    right: Oversampler,

    const clean: Tube = .{ .envelope = 0, .gain = 1, .left = .clean, .right = .clean };
};

const Oversampler = struct {
    down_first: [4 * wings_first - 1]f32,
    down_second: [4 * wings_second - 2]f32,
    even_input: f32,
    even_output: f32,
    up_first: [2 * wings_first - 1]f32,
    up_second: [2 * wings_second - 1]f32,

    const clean: Oversampler = .{
        .down_first = @splat(0),
        .down_second = @splat(0),
        .even_input = 0,
        .even_output = 0,
        .up_first = @splat(0),
        .up_second = @splat(0),
    };
};

const Shaping = struct {
    compensation: [frame_samples]f32,
    drive: [frame_samples]f32,
};

const Compression = struct {
    envelope: f32,
    slope: f32,
};

const Block = struct {
    left: *[control_samples]f32,
    right: *[control_samples]f32,
};

const Ramp = struct {
    end: Slot,
    start: Slot,
};

const Span = struct {
    end: f32,
    start: f32,
};

const Design = struct {
    beta: f64,
    wings: u32,
};

const Split = struct {
    evens: []f32,
    history: []const f32,
    input: []const f32,
    odds: []f32,
};

const Lane = @Vector(lanes, f32);
const Wholes = @Vector(lanes, i32);

pub const slots_max: u32 = 4;
pub const frame_samples: u32 = 480;
pub const sample_rate: u32 = 48000;
const asymmetry: f32 = 0.2;
const attack_ms: f32 = 5;
const bessel_terms: u32 = 48;
const carrier_hz_max: f32 = 2000;
const carrier_hz_min: f32 = 20;
const compression_slope_max: f32 = 0.9;
const control_samples: u32 = 16;
const cutoff_hz_max: f32 = 8000;
const cutoff_hz_min: f32 = 20;
const drive_max: f32 = 40;
const drive_min: f32 = 0.025;
const even_cutoff_hz: f32 = 20;
const gain_db_max: f32 = 12;
const gain_db_min: f32 = -12;
const knee_db: f32 = 12;
const oversampling: u32 = 4;
const power_floor: f32 = 1e-10;
const quality_max: f32 = 10;
const quality_min: f32 = 0.5;
const reference_amplitude: f32 = 0.25;
const release_ms: f32 = 100;
const saturation_limit: f32 = 10;
const series_magnitude_max: f32 = 0.25;
const threshold_db: f32 = -36;
const wings_first: u32 = 11;
const wings_second: u32 = 7;
const controls: u32 = @divExact(frame_samples, control_samples);
const lanes: u32 = 2 * oversampling;
const rate: f32 = @floatFromInt(sample_rate);
const frame_length: f32 = @floatFromInt(frame_samples);
const attack_coefficient: f32 = 1 - @exp(-1000.0 / (attack_ms * rate));
const release_coefficient: f32 = 1 - @exp(-1000.0 / (release_ms * rate));
const carrier_span: f32 = @log(carrier_hz_max) - @log(carrier_hz_min);
const cutoff_span: f32 = @log(cutoff_hz_max) - @log(cutoff_hz_min);
const drive_span: f32 = @log(drive_max) - @log(drive_min);
const quality_span: f32 = @log(quality_max) - @log(quality_min);
const even_pole: f32 = @exp(-std.math.tau * even_cutoff_hz * (1.0 / (oversampling * rate)));
const nepers_per_decibel: f32 = std.math.ln10 / 20.0;
const reference_db: f32 = 10 * @log10(0.5 * reference_amplitude * reference_amplitude);
const makeup_over_db: f32 = reference_db - threshold_db;
const tube_latency_samples: u32 = 2 * wings_first + wings_second - 1;
const taps_first = half_band_of(.{ .beta = 8.5, .wings = wings_first });
const taps_second = half_band_of(.{ .beta = 8.0, .wings = wings_second });

const control_shares = control_shares: {
    const count: f32 = @floatFromInt(control_samples);
    var result: [control_samples]f32 = undefined;

    for (&result, 0..) |*share, index| share.* = @as(f32, @floatFromInt(index + 1)) / count;

    break :control_shares result;
};

const drive_mask = drive_mask: {
    var result: [lanes]i32 = undefined;

    for (&result, 0..) |*step, lane| step.* = @intCast(@divFloor(lane, oversampling));

    break :drive_mask result;
};

const pole_powers = pole_powers: {
    var result: [lanes]f32 = undefined;
    var power: f64 = 1;

    for (&result) |*value| {
        power *= even_pole;
        value.* = @floatCast(power);
    }

    break :pole_powers result;
};

const deinterleave_even: [lanes]i32 = .{ 0, 2, 4, 6, -1, -3, -5, -7 };
const deinterleave_odd: [lanes]i32 = .{ 1, 3, 5, 7, -2, -4, -6, -8 };
const interleave_low: [lanes]i32 = .{ 0, -1, 1, -2, 2, -3, 3, -4 };
const interleave_high: [lanes]i32 = .{ 4, -5, 5, -6, 6, -7, 7, -8 };
const shift_one: [lanes]i32 = .{ -1, 0, 1, 2, 3, 4, 5, 6 };
const shift_two: [lanes]i32 = .{ -1, -1, 0, 1, 2, 3, 4, 5 };
const shift_four: [lanes]i32 = .{ -1, -1, -1, -1, 0, 1, 2, 3 };

comptime {
    assert(slots_max == 4);
    assert(frame_samples == Stereo.frame_samples);
    assert(sample_rate == 48000);
    assert(oversampling == 4);
    assert(gain_db_min < 0);
    assert(gain_db_max > 0);
    assert(cutoff_hz_max < rate / 4.0);
    assert(carrier_hz_max < rate / 4.0);
    assert(drive_min < drive_max);
    assert(asymmetry < 0.5);
    assert(compression_slope_max < 1);
    assert(makeup_over_db > knee_db / 2.0);
    assert(attack_coefficient > release_coefficient);
    assert(even_pole < 1);
    assert(tube_latency_samples == 28);
    assert(taps_first.len == wings_first);
    assert(taps_second.len == wings_second);
    assert(controls * control_samples == frame_samples);
    assert(@mod(frame_samples, lanes) == 0);
    assert(std.math.tanh(saturation_limit) == 1);
    assert(series_magnitude_max < 0.5);
    assert(pole_powers[0] == even_pole);
    assert(pole_powers[lanes - 1] < pole_powers[0]);
    assert(@mod(frame_samples, 2 * lanes) == 0);
}

pub fn init(rack: *Rack) void {
    assert(taps_first[0] > 0);
    assert(taps_second[0] > 0);

    rack.gain = 1;
    rack.modules = @splat(.clean);

    assert(rack.idle());
}

pub fn process(rack: *Rack, settings: *const Settings, stereo: *Stereo) void {
    assert(rack.gain > 0);
    assert(settings.gain_db >= gain_db_min);
    assert(stereo.finite());

    if (!settings.active()) {
        if (rack.idle()) return;
    }

    const gain = gain_of(settings.gain_db);

    gain_apply(stereo, .{ .end = gain, .start = rack.gain });
    rack.gain = gain;

    for (&rack.modules, settings.slots) |*module, slot| {
        module_process(module, slot, stereo);
    }

    assert(stereo.finite());
}

fn idle(rack: *const Rack) bool {
    assert(rack.gain > 0);
    assert(std.math.isFinite(rack.gain));

    if (rack.gain != 1) return false;

    for (&rack.modules) |*module| {
        if (module.slot.kind != .off) return false;
    }

    return true;
}

fn gain_of(gain_db: f32) f32 {
    assert(gain_db >= gain_db_min);
    assert(gain_db <= gain_db_max);

    const result = @exp(gain_db * nepers_per_decibel);

    assert(result > 0);

    return result;
}

fn gain_apply(stereo: *Stereo, span: Span) void {
    assert(stereo.finite());
    assert(span.start > 0);
    assert(span.end > 0);

    if (span.start == span.end) {
        if (span.end == 1) return;
    }

    const delta = span.end - span.start;

    for (&stereo.left, &stereo.right, &Stereo.shares) |*left, *right, share| {
        const gain = span.start + delta * share;

        left.* *= gain;
        right.* *= gain;
    }
}

fn module_process(module: *Module, slot: Slot, stereo: *Stereo) void {
    assert(module.slot.horizontal >= 0);
    assert(slot.horizontal >= 0);
    assert(slot.horizontal <= 1);
    assert(slot.vertical >= 0);
    assert(slot.vertical <= 1);
    assert(stereo.finite());

    if (slot.kind == module.slot.kind) {
        module_render(module, stereo, &.{ .end = slot, .start = module.slot });
    } else {
        module_switch(module, slot, stereo);
    }

    module.slot = slot;
}

fn module_render(module: *Module, stereo: *Stereo, ramp: *const Ramp) void {
    assert(module.slot.horizontal >= 0);
    assert(ramp.start.kind == ramp.end.kind);
    assert(stereo.finite());

    switch (ramp.end.kind) {
        .off => {},
        .filter => filter_process(&module.filter, stereo, ramp),
        .tube => tube_process(&module.tube, stereo, ramp),
        .ring => ring_process(&module.ring, stereo, ramp),
    }

    assert(stereo.finite());
}

fn filter_process(filter: *Filter, stereo: *Stereo, ramp: *const Ramp) void {
    assert(std.math.isFinite(filter.left.band));
    assert(std.math.isFinite(filter.right.band));
    assert(stereo.finite());
    assert(ramp.end.kind == .filter);

    const start = tuning_of(ramp.start);
    const end = tuning_of(ramp.end);
    const damping_delta = end.damping - start.damping;
    const warped_delta = end.warped - start.warped;

    for (&stereo.left, &stereo.right, &Stereo.shares) |*left, *right, share| {
        const tuning: Tuning = .{
            .damping = start.damping + damping_delta * share,
            .warped = start.warped + warped_delta * share,
        };

        const coefficients = coefficients_of(tuning);

        left.* = high_pass(&filter.left, coefficients, left.*);
        right.* = high_pass(&filter.right, coefficients, right.*);
    }

    integrators_flush(&filter.left);
    integrators_flush(&filter.right);
}

fn tuning_of(slot: Slot) Tuning {
    assert(slot.horizontal >= 0);
    assert(slot.horizontal <= 1);
    assert(slot.vertical >= 0);
    assert(slot.vertical <= 1);

    const cutoff_hz: f32 = cutoff_hz_min * @exp(slot.horizontal * cutoff_span);
    const quality: f32 = quality_min * @exp(slot.vertical * quality_span);

    const result: Tuning = .{
        .damping = 1.0 / quality,
        .warped = @tan(std.math.pi * cutoff_hz / rate),
    };

    assert(result.damping > 0);
    assert(result.warped > 0);

    return result;
}

fn coefficients_of(tuning: Tuning) Coefficients {
    assert(tuning.damping > 0);
    assert(tuning.warped > 0);

    const warped = tuning.warped;
    const first: f32 = 1.0 / (1 + warped * (warped + tuning.damping));
    const second = warped * first;

    const result: Coefficients = .{
        .damping = tuning.damping,
        .first = first,
        .second = second,
        .third = warped * second,
    };

    assert(result.first > 0);
    assert(result.first < 1);

    return result;
}

fn high_pass(integrators: *Integrators, coefficients: Coefficients, sample: f32) f32 {
    assert(std.math.isFinite(integrators.band));
    assert(coefficients.damping > 0);
    assert(std.math.isFinite(sample));

    const difference = sample - integrators.low;
    const band = coefficients.first * integrators.band + coefficients.second * difference;
    const rise = coefficients.second * integrators.band + coefficients.third * difference;
    const low = integrators.low + rise;

    integrators.band = 2 * band - integrators.band;
    integrators.low = 2 * low - integrators.low;

    const result = sample - coefficients.damping * band - low;

    assert(std.math.isFinite(result));

    return result;
}

fn integrators_flush(integrators: *Integrators) void {
    assert(std.math.isFinite(integrators.band));
    assert(std.math.isFinite(integrators.low));

    integrators.band = flushed_of(integrators.band);
    integrators.low = flushed_of(integrators.low);
}

fn flushed_of(value: f32) f32 {
    assert(std.math.isFinite(value));

    const result = if (@abs(value) < Biquad.flush_level) 0 else value;

    if (result != 0) assert(std.math.isNormal(result));

    return result;
}

fn tube_process(tube: *Tube, stereo: *Stereo, ramp: *const Ramp) void {
    assert(tube.envelope >= 0);
    assert(stereo.finite());
    assert(ramp.end.kind == .tube);

    var shaping: Shaping = undefined;

    tube_compress(tube, stereo, ramp);
    shaping_fill(&shaping, ramp);
    oversampler_process(&tube.left, &stereo.left, &shaping);
    oversampler_process(&tube.right, &stereo.right, &shaping);
}

fn tube_compress(tube: *Tube, stereo: *Stereo, ramp: *const Ramp) void {
    assert(std.math.isFinite(tube.envelope));
    assert(tube.gain > 0);
    assert(stereo.finite());
    assert(ramp.start.horizontal >= 0);

    const bypassed = @max(ramp.start.horizontal, ramp.end.horizontal) == 0;
    const rise = ramp.end.horizontal - ramp.start.horizontal;

    for (0..controls) |control| {
        const first = control * control_samples;

        const block: Block = .{
            .left = stereo.left[first..][0..control_samples],
            .right = stereo.right[first..][0..control_samples],
        };

        envelope_follow(&tube.envelope, block);

        if (bypassed) continue;

        const share = Stereo.shares[first + control_samples - 1];
        const slope = compression_slope_max * (ramp.start.horizontal + rise * share);
        const gain = compressor_gain_of(.{ .envelope = tube.envelope, .slope = slope });

        block_gain_apply(block, .{ .end = gain, .start = tube.gain });
        tube.gain = gain;
    }

    if (bypassed) tube.gain = 1;

    tube.envelope = flushed_of(tube.envelope);
}

fn envelope_follow(envelope: *f32, block: Block) void {
    assert(envelope.* >= 0);
    assert(std.math.isFinite(envelope.*));

    for (block.left, block.right) |left, right| {
        const power = 0.5 * (left * left + right * right);
        const coefficient = if (power > envelope.*) attack_coefficient else release_coefficient;

        envelope.* += coefficient * (power - envelope.*);
    }

    assert(envelope.* >= 0);
}

fn compressor_gain_of(compression: Compression) f32 {
    assert(compression.envelope >= 0);
    assert(compression.slope >= 0);
    assert(compression.slope <= compression_slope_max);

    const level_db = 10 * @log10(compression.envelope + power_floor);
    const over_db = knee_of(level_db - threshold_db);
    const gain_db = compression.slope * (makeup_over_db - over_db);
    const result = @exp(gain_db * nepers_per_decibel);

    assert(result > 0);

    return result;
}

fn knee_of(over_db: f32) f32 {
    assert(std.math.isFinite(over_db));
    assert(over_db < 1000);

    const rise: f32 = std.math.clamp(over_db + 0.5 * knee_db, 0, knee_db);
    const result = rise * rise * (0.5 / knee_db) + @max(over_db - 0.5 * knee_db, 0);

    assert(result >= 0);
    assert(result >= over_db - 1e-3);

    return result;
}

fn block_gain_apply(block: Block, span: Span) void {
    assert(span.start > 0);
    assert(span.end > 0);

    const delta = span.end - span.start;

    for (block.left, block.right, &control_shares) |*left, *right, share| {
        const gain = span.start + delta * share;

        left.* *= gain;
        right.* *= gain;
    }
}

fn shaping_fill(shaping: *Shaping, ramp: *const Ramp) void {
    assert(shaping.drive.len == frame_samples);
    assert(ramp.start.vertical >= 0);
    assert(ramp.end.vertical >= 0);

    const rise: f64 = @as(f64, ramp.end.vertical) - ramp.start.vertical;
    const ratio: f64 = @exp(rise * drive_span * (1.0 / frame_length));
    const reference: Lane = @splat(reference_amplitude);
    var powers: [lanes]f32 = undefined;
    var power: f64 = 1;
    var base: f64 = drive_of(ramp.start.vertical);

    for (&powers) |*value| {
        power *= ratio;
        value.* = @floatCast(power);
    }

    for (0..@divExact(frame_samples, lanes)) |block| {
        const first = block * lanes;
        const drive = @as(Lane, @splat(@floatCast(base))) * @as(Lane, powers);
        const saturation = tanh_of(&(reference * drive));
        const compensation = reference * (@as(Lane, @splat(1.0)) / saturation);

        shaping.drive[first..][0..lanes].* = drive;
        shaping.compensation[first..][0..lanes].* = compensation;
        base *= power;
    }

    const drive_end = drive_of(ramp.end.vertical);

    assert(@abs(shaping.drive[frame_samples - 1] - drive_end) <= 1e-6 * drive_end);
}

fn drive_of(amount: f32) f32 {
    assert(amount >= 0);
    assert(amount <= 1);

    const result = drive_min * @exp(amount * drive_span);

    assert(result >= drive_min * 0.999);
    assert(result <= drive_max * 1.001);

    return result;
}

fn oversampler_process(
    oversampler: *Oversampler,
    samples: *[frame_samples]f32,
    shaping: *const Shaping,
) void {
    assert(std.math.isFinite(oversampler.even_output));
    assert(std.math.isFinite(samples[0]));
    assert(shaping.drive[0] > 0);

    var doubled: [2 * frame_samples]f32 = undefined;
    var quadrupled: [oversampling * frame_samples]f32 = undefined;

    interpolate(&taps_first, frame_samples, &oversampler.up_first, samples, &doubled);
    interpolate(&taps_second, 2 * frame_samples, &oversampler.up_second, &doubled, &quadrupled);
    shape(oversampler, &quadrupled, shaping);

    decimate(
        &taps_second,
        2 * frame_samples,
        false,
        &oversampler.down_second,
        &quadrupled,
        &doubled,
    );

    decimate(&taps_first, frame_samples, true, &oversampler.down_first, &doubled, samples);
}

fn interpolate(
    comptime taps: []const f32,
    comptime length: u32,
    history: *[2 * taps.len - 1]f32,
    input: *const [length]f32,
    output: *[2 * length]f32,
) void {
    comptime assert(taps.len < length);
    comptime assert(@mod(length, lanes) == 0);

    assert(std.math.isFinite(history[0]));
    assert(std.math.isFinite(input[0]));
    assert(output.len == 2 * input.len);

    var buffer: [history.len + length]f32 = undefined;

    buffer[0..history.len].* = history.*;
    buffer[history.len..].* = input.*;

    for (0..@divExact(length, lanes)) |block| {
        const first = block * lanes;
        const centre: Lane = buffer[first + taps.len ..][0..lanes].*;
        var sum: Lane = @splat(0);

        inline for (taps, 0..) |tap, wing| {
            const before: Lane = buffer[first + taps.len - 1 - wing ..][0..lanes].*;
            const after: Lane = buffer[first + taps.len + wing ..][0..lanes].*;

            sum += @as(Lane, @splat(tap)) * (before + after);
        }

        const filtered = @as(Lane, @splat(2)) * sum;

        output[2 * first ..][0..lanes].* = @shuffle(f32, filtered, centre, interleave_low);
        output[2 * first + lanes ..][0..lanes].* = @shuffle(f32, filtered, centre, interleave_high);
    }

    history.* = buffer[length..].*;
}

fn shape(
    oversampler: *Oversampler,
    samples: *[oversampling * frame_samples]f32,
    shaping: *const Shaping,
) void {
    assert(std.math.isFinite(oversampler.even_input));
    assert(std.math.isFinite(oversampler.even_output));
    assert(shaping.compensation[0] >= reference_amplitude);

    const steps = @divExact(lanes, oversampling);
    const lopsided: Lane = @splat(asymmetry);
    var even_input = oversampler.even_input;
    var even_output = oversampler.even_output;

    for (0..@divExact(samples.len, lanes)) |block| {
        const first = block * lanes;
        const drives: @Vector(steps, f32) = shaping.drive[block * steps ..][0..steps].*;
        const drive = @shuffle(f32, drives, undefined, drive_mask);
        const input: Lane = samples[first..][0..lanes].*;

        samples[first..][0..lanes].* = tanh_of(&(drive * input));
    }

    for (0..@divExact(samples.len, lanes)) |block| {
        const first = block * lanes;
        const scales: @Vector(steps, f32) = shaping.compensation[block * steps ..][0..steps].*;
        const compensation = @shuffle(f32, scales, undefined, drive_mask);
        const odd: Lane = samples[first..][0..lanes].*;
        const even = odd * odd;
        const previous = @shuffle(f32, even, @as(Lane, @splat(even_input)), shift_one);
        const settled = scan_of(&(even - previous));
        const blocked = settled + @as(Lane, pole_powers) * @as(Lane, @splat(even_output));

        even_input = even[lanes - 1];
        even_output = settled[lanes - 1] + pole_powers[lanes - 1] * even_output;
        samples[first..][0..lanes].* = compensation * (odd + lopsided * blocked);
    }

    oversampler.even_input = even_input;
    oversampler.even_output = flushed_of(even_output);
}

fn tanh_of(input: *const Lane) Lane {
    const one: Lane = @splat(1);

    assert(@reduce(.And, @abs(input.*) < @as(Lane, @splat(std.math.inf(f32)))));

    const magnitude = @min(@abs(input.*), @as(Lane, @splat(saturation_limit)));
    const square = magnitude * magnitude;
    const tail = @as(Lane, @splat(-17.0 / 315.0)) + square * @as(Lane, @splat(62.0 / 2835.0));
    const middle = @as(Lane, @splat(2.0 / 15.0)) + square * tail;
    const series = magnitude * (one + square * (@as(Lane, @splat(-1.0 / 3.0)) + square * middle));
    const exponent = magnitude * @as(Lane, @splat(2 * std.math.log2e));
    const whole: Wholes = @intFromFloat(exponent + @as(Lane, @splat(0.5)));
    const fraction = exponent - @as(Lane, @floatFromInt(whole));
    const bits = (@as(Wholes, @splat(127)) - whole) << @as(@Vector(lanes, u5), @splat(23));
    const scale: Lane = @bitCast(bits);
    const decay = scale * exponential_of(&(-fraction * @as(Lane, @splat(std.math.ln2))));
    const ratio = (one - decay) * (@as(Lane, @splat(1.0)) / (one + decay));
    const small = magnitude < @as(Lane, @splat(series_magnitude_max));
    const result_magnitude = @select(f32, small, series, ratio);

    const result = @select(
        f32,
        input.* < @as(Lane, @splat(0)),
        -result_magnitude,
        result_magnitude,
    );

    assert(@reduce(.And, @abs(result) <= one));

    return result;
}

fn exponential_of(argument: *const Lane) Lane {
    assert(@reduce(.And, argument.* >= @as(Lane, @splat(-0.35))));
    assert(@reduce(.And, argument.* <= @as(Lane, @splat(0.35))));

    var result: Lane = @splat(1.0 / 720.0);

    inline for ([_]comptime_float{ 120, 24, 6, 2, 1, 1 }) |factorial| {
        result = @as(Lane, @splat(1.0 / factorial)) + argument.* * result;
    }

    assert(@reduce(.And, result > @as(Lane, @splat(0))));

    return result;
}

fn scan_of(differences: *const Lane) Lane {
    const zero: Lane = @splat(0);
    const one: Lane = @splat(1);

    assert(@reduce(.And, differences.* >= -one));
    assert(@reduce(.And, differences.* <= one));

    const pole: Lane = @splat(pole_powers[0]);
    const pole_squared: Lane = @splat(pole_powers[1]);
    const pole_fourth: Lane = @splat(pole_powers[3]);
    const pairs = differences.* + pole * @shuffle(f32, differences.*, zero, shift_one);
    const quads = pairs + pole_squared * @shuffle(f32, pairs, zero, shift_two);
    const result = quads + pole_fourth * @shuffle(f32, quads, zero, shift_four);

    assert(@reduce(.And, @abs(result) <= @as(Lane, @splat(lanes))));

    return result;
}

fn decimate(
    comptime taps: []const f32,
    comptime length: u32,
    comptime lagged: bool,
    history: *[4 * taps.len - 2 + @intFromBool(lagged)]f32,
    input: *const [2 * length]f32,
    output: *[length]f32,
) void {
    comptime assert(taps.len < length);
    comptime assert(@mod(length, lanes) == 0);

    assert(std.math.isFinite(history[0]));
    assert(std.math.isFinite(input[0]));
    assert(input.len == 2 * output.len);

    const total = history.len + 2 * length;
    var evens: [@divFloor(total + 1, 2)]f32 = undefined;
    var odds: [@divFloor(total, 2)]f32 = undefined;

    phases_fill(&.{ .evens = &evens, .history = history, .input = input, .odds = &odds });

    for (0..@divExact(length, lanes)) |block| {
        const first = block * lanes;
        const centre: Lane = odds[first + taps.len - 1 ..][0..lanes].*;
        var sum = @as(Lane, @splat(0.5)) * centre;

        inline for (taps, 0..) |tap, wing| {
            const before: Lane = evens[first + taps.len - 1 - wing ..][0..lanes].*;
            const after: Lane = evens[first + taps.len + wing ..][0..lanes].*;

            sum += @as(Lane, @splat(tap)) * (before + after);
        }

        output[first..][0..lanes].* = sum;
    }

    history.* = input[2 * length - history.len ..].*;
}

fn phases_fill(split: *const Split) void {
    assert(split.evens.len == @divFloor(split.history.len + split.input.len + 1, 2));
    assert(split.odds.len == @divFloor(split.history.len + split.input.len, 2));
    assert(@mod(split.input.len, 2 * lanes) == 0);

    for (split.history, 0..) |value, index| {
        const pair = @divFloor(index, 2);

        if (@mod(index, 2) == 0) {
            split.evens[pair] = value;
        } else {
            split.odds[pair] = value;
        }
    }

    const lagged = @mod(split.history.len, 2) == 1;
    const pairs = @divFloor(split.history.len, 2);
    const even_targets = if (lagged) split.odds[pairs..] else split.evens[pairs..];
    const odd_targets = if (lagged) split.evens[pairs + 1 ..] else split.odds[pairs..];

    assert(even_targets.len == @divExact(split.input.len, 2));
    assert(odd_targets.len == @divExact(split.input.len, 2));

    for (0..@divExact(split.input.len, 2 * lanes)) |chunk| {
        const low: Lane = split.input[2 * lanes * chunk ..][0..lanes].*;
        const high: Lane = split.input[2 * lanes * chunk + lanes ..][0..lanes].*;

        even_targets[lanes * chunk ..][0..lanes].* = @shuffle(f32, low, high, deinterleave_even);
        odd_targets[lanes * chunk ..][0..lanes].* = @shuffle(f32, low, high, deinterleave_odd);
    }
}

fn ring_process(ring: *Ring, stereo: *Stereo, ramp: *const Ramp) void {
    assert(ring.phase >= 0);
    assert(ring.phase < 1);
    assert(stereo.finite());
    assert(ramp.end.kind == .ring);

    var phases: [frame_samples]f32 = undefined;

    ring_phases_fill(ring, &phases, ramp);

    const depth_start: Lane = @splat(ramp.start.vertical);
    const depth_delta: Lane = @splat(ramp.end.vertical - ramp.start.vertical);
    const one: Lane = @splat(1);

    for (0..@divExact(frame_samples, lanes)) |block| {
        const first = block * lanes;
        const phase: Lane = phases[first..][0..lanes].*;
        const share: Lane = Stereo.shares[first..][0..lanes].*;
        const depth = depth_start + depth_delta * share;
        const scale = one - depth * (one - sine_of(&phase));
        const left: Lane = stereo.left[first..][0..lanes].*;
        const right: Lane = stereo.right[first..][0..lanes].*;

        stereo.left[first..][0..lanes].* = left * scale;
        stereo.right[first..][0..lanes].* = right * scale;
    }
}

fn ring_phases_fill(ring: *Ring, phases: *[frame_samples]f32, ramp: *const Ramp) void {
    assert(ring.phase >= 0);
    assert(ring.phase < 1);
    assert(ramp.end.kind == .ring);

    const advance_start = carrier_advance_of(ramp.start.horizontal);
    const advance_delta = carrier_advance_of(ramp.end.horizontal) - advance_start;
    var phase = ring.phase;

    for (phases, &Stereo.shares) |*value, share| {
        value.* = @floatCast(phase);
        phase += advance_start + advance_delta * share;

        if (phase >= 1) phase -= 1;
    }

    ring.phase = phase;

    assert(ring.phase >= 0);
    assert(ring.phase < 1);
}

fn carrier_advance_of(amount: f32) f64 {
    assert(amount >= 0);
    assert(amount <= 1);

    const carrier_hz: f32 = carrier_hz_min * @exp(amount * carrier_span);
    const result: f64 = carrier_hz / rate;

    assert(result > 0);
    assert(result < 0.5);

    return result;
}

fn sine_of(phase: *const Lane) Lane {
    const half: Lane = @splat(0.5);
    const quarter: Lane = @splat(0.25);

    assert(@reduce(.And, phase.* >= @as(Lane, @splat(0))));
    assert(@reduce(.And, phase.* <= @as(Lane, @splat(1))));

    const centred = phase.* - half;
    const upper = @select(f32, centred > quarter, half - centred, centred);
    const folded = @select(f32, centred < -quarter, -half - centred, upper);
    const angle = folded * @as(Lane, @splat(std.math.tau));
    const square = angle * angle;
    var series: Lane = @splat(-1.0 / 39916800.0);

    inline for ([_]comptime_float{ 362880, -5040, 120, -6, 1 }) |factorial| {
        series = @as(Lane, @splat(1.0 / factorial)) + square * series;
    }

    const result = -(angle * series);

    assert(@reduce(.And, @abs(result) <= @as(Lane, @splat(1.0001))));

    return result;
}

fn module_switch(module: *Module, slot: Slot, stereo: *Stereo) void {
    assert(module.slot.kind != slot.kind);
    assert(slot.horizontal >= 0);
    assert(stereo.finite());

    var incoming: Stereo = undefined;

    @memcpy(&incoming.left, &stereo.left);
    @memcpy(&incoming.right, &stereo.right);
    module_render(module, stereo, &held_of(module.slot));
    module_reset(module, slot.kind);
    module_render(module, &incoming, &held_of(slot));
    channel_crossfade(&stereo.left, &incoming.left);
    channel_crossfade(&stereo.right, &incoming.right);
}

fn held_of(slot: Slot) Ramp {
    assert(slot.horizontal >= 0);
    assert(slot.vertical >= 0);

    return .{ .end = slot, .start = slot };
}

fn module_reset(module: *Module, kind: Kind) void {
    assert(module.slot.kind != kind);
    assert(module.slot.horizontal >= 0);

    switch (kind) {
        .off => {},
        .filter => module.filter = .clean,
        .tube => module.tube = .clean,
        .ring => module.ring = .clean,
    }

    if (kind == .tube) assert(module.tube.envelope == 0);
}

fn channel_crossfade(samples: *[frame_samples]f32, incoming: *const [frame_samples]f32) void {
    assert(std.math.isFinite(samples[0]));
    assert(std.math.isFinite(incoming[0]));

    for (samples, incoming, &Stereo.shares) |*sample, value, share| {
        sample.* += (value - sample.*) * share;
    }
}

fn half_band_of(comptime design: Design) [design.wings]f32 {
    assert(design.wings > 0);
    assert(design.beta > 0);

    @setEvalBranchQuota(100_000);

    const span: f64 = @floatFromInt(2 * design.wings);
    const scale: f64 = 1.0 / bessel_of(design.beta);
    var weights: [design.wings]f64 = undefined;
    var total: f64 = 0;

    for (&weights, 0..) |*weight, index| {
        const offset: f64 = @floatFromInt(2 * index + 1);
        const ratio: f64 = offset / span;
        const window: f64 = scale * bessel_of(design.beta * @sqrt(1 - ratio * ratio));
        const sign: f64 = if (@mod(index, 2) == 0) 1 else -1;

        weight.* = sign * window * (1.0 / (std.math.pi * offset));
        total += weight.*;
    }

    var result: [design.wings]f32 = undefined;

    for (&result, weights) |*tap, weight| tap.* = @floatCast(0.25 * weight / total);

    assert(total > 0);

    return result;
}

fn bessel_of(argument: f64) f64 {
    assert(argument >= 0);
    assert(argument < 32);

    const half: f64 = 0.5 * argument;
    var term: f64 = 1;
    var result: f64 = 1;

    for (1..bessel_terms) |order| {
        const ratio = half / @as(f64, @floatFromInt(order));

        term *= ratio * ratio;
        result += term;
    }

    assert(result >= 1);

    return result;
}

const testing = std.testing;

const Tone = struct {
    amplitude: f32,
    frequency_hz: f32,
};

const Run = struct {
    origin: u32,
    output: []f32,
    settings: *const Settings,
    tones: []const Tone,
};

const Response = struct {
    cutoff_hz: f32,
    frequency_hz: f32,
    quality: f32,
};

const Blocker = struct {
    input: f64,
    output: f64,
};

const Stage = struct {
    history: []f32,
    taps: []const f32,
};

fn chord_at(tones: []const Tone, index: u32) f32 {
    assert(tones.len > 0);
    assert(tones.len <= 8);
    assert(index < 10 * sample_rate);

    const time: f64 = @as(f64, @floatFromInt(index)) / rate;
    var result: f64 = 0;

    for (tones) |tone| {
        const angle = std.math.tau * @as(f64, tone.frequency_hz) * time;

        result += @as(f64, tone.amplitude) * @sin(angle);
    }

    assert(std.math.isFinite(result));

    return @floatCast(result);
}

fn chord_run(rack: *Rack, run: *const Run) void {
    assert(run.output.len > 0);
    assert(@mod(run.output.len, frame_samples) == 0);

    const frames = @divExact(run.output.len, frame_samples);

    for (0..frames) |frame| {
        var stereo: Stereo = undefined;
        const first: u32 = @intCast(frame * frame_samples);

        for (&stereo.left, &stereo.right, 0..) |*left, *right, index| {
            left.* = chord_at(run.tones, run.origin + first + @as(u32, @intCast(index)));
            right.* = left.*;
        }

        rack.process(run.settings, &stereo);
        @memcpy(run.output[first..][0..frame_samples], &stereo.left);
    }
}

fn amplitude_of(samples: []const f32, frequency_hz: f32) f32 {
    assert(samples.len > 0);
    assert(frequency_hz >= 0);

    var real: f64 = 0;
    var imaginary: f64 = 0;

    for (samples, 0..) |sample, index| {
        const time: f64 = @as(f64, @floatFromInt(index)) / rate;
        const angle = std.math.tau * @as(f64, frequency_hz) * time;

        real += sample * @cos(angle);
        imaginary += sample * @sin(angle);
    }

    const count: f64 = @floatFromInt(samples.len);
    const result: f32 = @floatCast(2 * @sqrt(real * real + imaginary * imaginary) / count);

    assert(result >= 0);

    return result;
}

fn high_pass_db_of(response: Response) f32 {
    assert(response.frequency_hz > 0);
    assert(response.cutoff_hz > 0);
    assert(response.quality > 0);

    const warped: f64 = @tan(std.math.pi * @as(f64, response.frequency_hz) / rate);
    const corner: f64 = @tan(std.math.pi * @as(f64, response.cutoff_hz) / rate);
    const ratio: f64 = warped / corner;
    const squared: f64 = ratio * ratio;
    const resonance: f64 = ratio / response.quality;
    const denominator: f64 = @sqrt((1 - squared) * (1 - squared) + resonance * resonance);
    const result: f32 = @floatCast(20 * @log10(squared / denominator));

    assert(result <= 20);

    return result;
}

fn noise_fill(stereo: *Stereo, random: std.Random) void {
    assert(stereo.left.len == frame_samples);
    assert(stereo.right.len == frame_samples);

    for (&stereo.left, &stereo.right) |*left, *right| {
        left.* = random.float(f32) - 0.5;
        right.* = random.float(f32) - 0.5;
    }
}

fn step_max_of(samples: []const f32) f32 {
    assert(samples.len > 1);
    assert(std.math.isFinite(samples[0]));

    var result: f32 = 0;

    for (samples[1..], samples[0 .. samples.len - 1]) |sample, previous| {
        result = @max(result, @abs(sample - previous));
    }

    assert(result >= 0);

    return result;
}

fn peak_of(samples: []const f32) f32 {
    assert(samples.len > 0);
    assert(std.math.isFinite(samples[0]));

    var result: f32 = 0;

    for (samples) |sample| result = @max(result, @abs(sample));

    assert(result >= 0);

    return result;
}

fn interpolate_reference(stage: *const Stage, input: []const f32, output: []f32) void {
    assert(stage.history.len == 2 * stage.taps.len - 1);
    assert(output.len == 2 * input.len);
    assert(input.len <= 2 * frame_samples);

    const history = stage.history;
    const taps = stage.taps;
    var storage: [4 * wings_first + 2 * frame_samples]f32 = undefined;
    const buffer = storage[0 .. history.len + input.len];

    @memcpy(buffer[0..history.len], history);
    @memcpy(buffer[history.len..], input);

    for (0..input.len) |index| {
        var sum: f32 = 0;

        for (taps, 0..) |tap, wing| {
            sum += tap * (buffer[index + taps.len - 1 - wing] + buffer[index + taps.len + wing]);
        }

        output[2 * index] = 2 * sum;
        output[2 * index + 1] = buffer[index + taps.len];
    }

    @memcpy(history, buffer[input.len..]);
}

fn decimate_reference(stage: *const Stage, input: []const f32, output: []f32) void {
    assert(stage.history.len >= 4 * stage.taps.len - 2);
    assert(input.len == 2 * output.len);
    assert(input.len <= oversampling * frame_samples);

    const history = stage.history;
    const taps = stage.taps;
    var storage: [4 * wings_first + oversampling * frame_samples]f32 = undefined;
    const buffer = storage[0 .. history.len + input.len];
    const centre = 2 * taps.len - 1;

    @memcpy(buffer[0..history.len], history);
    @memcpy(buffer[history.len..], input);

    for (output, 0..) |*sample, index| {
        const base = 2 * index + centre;
        var sum: f32 = 0.5 * buffer[base];

        for (taps, 0..) |tap, wing| {
            sum += tap * (buffer[base - 1 - 2 * wing] + buffer[base + 1 + 2 * wing]);
        }

        sample.* = sum;
    }

    @memcpy(history, buffer[input.len..]);
}

fn stage_of(taps: []const f32, history: []f32) Stage {
    assert(taps.len >= wings_second);
    assert(history.len >= 2 * taps.len - 1);

    return .{ .history = history, .taps = taps };
}

fn shape_reference(
    blocker: *Blocker,
    samples: *const [oversampling * frame_samples]f32,
    shaping: *const Shaping,
    output: *[oversampling * frame_samples]f64,
) void {
    assert(std.math.isFinite(blocker.output));
    assert(shaping.drive[0] > 0);

    for (samples, output, 0..) |sample, *value, index| {
        const step = @divFloor(index, oversampling);
        const odd = std.math.tanh(@as(f64, shaping.drive[step]) * sample);
        const even = odd * odd;
        const blocked = even - blocker.input + @as(f64, even_pole) * blocker.output;

        blocker.input = even;
        blocker.output = blocked;
        value.* = shaping.compensation[step] * (odd + asymmetry * blocked);
    }

    assert(std.math.isFinite(blocker.output));
}

fn drive_gain_of(amount: f64) f64 {
    assert(amount >= 0);
    assert(amount <= 1);

    const drive = drive_min * std.math.pow(f64, drive_max * (1.0 / drive_min), amount);
    const saturated = reference_amplitude * drive;
    const result = saturated * (1.0 / std.math.tanh(saturated));

    assert(result >= 1);

    return result;
}

fn module_expect_normal(module: *const Module) !void {
    assert(module.ring.phase >= 0);
    assert(module.ring.phase < 1);

    const filter = &module.filter;
    const tube = &module.tube;

    try values_expect_normal(&.{ filter.left.band, filter.left.low });
    try values_expect_normal(&.{ filter.right.band, filter.right.low });
    try values_expect_normal(&.{ tube.envelope, tube.gain });

    if (module.ring.phase != 0) try testing.expect(std.math.isNormal(module.ring.phase));

    for ([_]*const Oversampler{ &tube.left, &tube.right }) |oversampler| {
        try values_expect_normal(&.{ oversampler.even_input, oversampler.even_output });
        try values_expect_normal(&oversampler.up_first);
        try values_expect_normal(&oversampler.up_second);
        try values_expect_normal(&oversampler.down_second);
        try values_expect_normal(&oversampler.down_first);
    }
}

fn values_expect_normal(values: []const f32) !void {
    assert(values.len > 0);
    assert(values.len < 4 * wings_first);

    for (values) |value| {
        if (value != 0) try testing.expect(std.math.isNormal(value));
    }
}

fn residue_of(module: *const Module) f32 {
    assert(module.tube.gain > 0);
    assert(module.tube.envelope >= 0);

    const filter = &module.filter;
    const tube = &module.tube;
    var result: f32 = @abs(filter.left.band) + @abs(filter.left.low) + tube.envelope;

    result += @abs(filter.right.band) + @abs(filter.right.low);

    for ([_]*const Oversampler{ &tube.left, &tube.right }) |oversampler| {
        const history = oversampler.up_first ++ oversampler.up_second ++
            oversampler.down_second ++ oversampler.down_first;

        result += @abs(oversampler.even_input) + @abs(oversampler.even_output);

        for (history) |value| result += @abs(value);
    }

    assert(result >= 0);

    return result;
}

test "neutral settings return the frame bit-identical, also after a ramp back to neutral" {
    const rack = try testing.allocator.create(Rack);
    defer testing.allocator.destroy(rack);

    rack.init();

    var prng = std.Random.DefaultPrng.init(3);
    var louder = Settings.neutral;

    louder.gain_db = 6;

    for (0..12) |frame| {
        const settings = if (frame >= 4) Settings.neutral else louder;
        var stereo: Stereo = undefined;
        var original: Stereo = undefined;

        noise_fill(&stereo, prng.random());
        @memcpy(&original.left, &stereo.left);
        @memcpy(&original.right, &stereo.right);
        rack.process(&settings, &stereo);

        if (frame >= 5) {
            try testing.expectEqualSlices(f32, &original.left, &stereo.left);
            try testing.expectEqualSlices(f32, &original.right, &stereo.right);
        }
    }

    try testing.expect(rack.idle());
}

test "off slots pass the input unchanged wherever they sit in the rack" {
    const racks = try testing.allocator.alloc(Rack, 2);
    defer testing.allocator.free(racks);

    var early = Settings.neutral;
    var late = Settings.neutral;

    early.slots[0] = .{ .kind = .filter, .horizontal = 0.5, .vertical = 0.3 };
    early.slots[1] = .{ .kind = .ring, .horizontal = 0.6, .vertical = 0.5 };
    late.slots[1] = early.slots[0];
    late.slots[3] = early.slots[1];

    for (racks) |*rack| rack.init();

    var prng = std.Random.DefaultPrng.init(5);

    for (0..8) |_| {
        var first: Stereo = undefined;
        var second: Stereo = undefined;

        noise_fill(&first, prng.random());
        @memcpy(&second.left, &first.left);
        @memcpy(&second.right, &first.right);
        racks[0].process(&early, &first);
        racks[1].process(&late, &second);

        try testing.expectEqualSlices(f32, &first.left, &second.left);
        try testing.expectEqualSlices(f32, &first.right, &second.right);
    }
}

test "the gain ramps across the frame from the old setting to the new one" {
    const rack = try testing.allocator.create(Rack);
    defer testing.allocator.destroy(rack);

    rack.init();

    const level: f32 = 0.25;
    var settings = Settings.neutral;
    var stereo: Stereo = .{ .left = @splat(level), .right = @splat(level) };

    rack.process(&settings, &stereo);

    try testing.expectEqual(level, stereo.left[frame_samples - 1]);

    settings.gain_db = 12;
    stereo = .{ .left = @splat(level), .right = @splat(level) };
    rack.process(&settings, &stereo);

    const gain_end = std.math.pow(f32, 10, 12.0 / 20.0);

    for (stereo.left, stereo.right, 0..) |left, right, index| {
        const share = @as(f32, @floatFromInt(index + 1)) / frame_length;
        const expected = level * (1 + (gain_end - 1) * share);

        try testing.expectApproxEqAbs(expected, left, 1e-5);
        try testing.expectEqual(left, right);
    }

    stereo = .{ .left = @splat(level), .right = @splat(level) };
    rack.process(&settings, &stereo);

    for (stereo.left) |left| try testing.expectApproxEqAbs(level * gain_end, left, 1e-5);
}

test "the filter is -3 dB at its cutoff with Q 0.707 and falls 12 dB per octave below it" {
    const rack = try testing.allocator.create(Rack);
    defer testing.allocator.destroy(rack);

    const output = try testing.allocator.alloc(f32, 24 * frame_samples);
    defer testing.allocator.free(output);

    const cutoff_hz: f32 = 1000;
    const quality: f32 = std.math.sqrt1_2;
    var settings = Settings.neutral;

    settings.slots[0] = .{
        .kind = .filter,
        .horizontal = @log(cutoff_hz / 20.0) / @log(@as(f32, 400)),
        .vertical = @log(quality / 0.5) / @log(@as(f32, 20)),
    };

    const frequencies_hz = [_]f32{ 1000, 125, 62.5 };
    var gains_db: [frequencies_hz.len]f32 = undefined;

    for (frequencies_hz, &gains_db) |frequency_hz, *gain_db| {
        const tones = [_]Tone{.{ .amplitude = 0.5, .frequency_hz = frequency_hz }};

        const response: Response = .{
            .cutoff_hz = cutoff_hz,
            .frequency_hz = frequency_hz,
            .quality = quality,
        };

        rack.init();

        chord_run(
            rack,
            &.{ .origin = 0, .output = output, .settings = &settings, .tones = &tones },
        );

        const measured: f32 = amplitude_of(output[16 * frame_samples ..], frequency_hz);

        gain_db.* = 20 * @log10(measured * 2.0);

        try testing.expectApproxEqAbs(high_pass_db_of(response), gain_db.*, 0.01);
    }

    try testing.expectApproxEqAbs(@as(f32, -3.0103), gains_db[0], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 12.04), gains_db[1] - gains_db[2], 0.05);
}

test "the filter removes DC at its lowest cutoff" {
    const rack = try testing.allocator.create(Rack);
    defer testing.allocator.destroy(rack);

    rack.init();

    var settings = Settings.neutral;
    var stereo: Stereo = undefined;

    settings.slots[0] = .{ .kind = .filter, .horizontal = 0, .vertical = 0.1157 };

    for (0..40) |_| {
        stereo = .{ .left = @splat(0.5), .right = @splat(0.5) };
        rack.process(&settings, &stereo);
    }

    try testing.expect(peak_of(&stereo.left) < 1e-5);
    try testing.expect(peak_of(&stereo.right) < 1e-5);
}

test "the half band filters pass the voice band flat and stop the images by 80 dB" {
    const Check = struct {
        pass_hz: f64,
        rate_hz: f64,
        stop_hz: f64,
        taps: []const f32,
    };

    const checks = [_]Check{
        .{ .pass_hz = 18_000, .rate_hz = 96_000, .stop_hz = 30_000, .taps = &taps_first },
        .{ .pass_hz = 28_000, .rate_hz = 192_000, .stop_hz = 68_000, .taps = &taps_second },
    };

    for (checks) |check| {
        var ripple: f64 = 0;
        var leak: f64 = 0;

        for (0..401) |step| {
            const share: f64 = @as(f64, @floatFromInt(step)) / 400.0;
            const pass_hz: f64 = check.pass_hz * share;
            const stop_hz: f64 = check.stop_hz + (0.5 * check.rate_hz - check.stop_hz) * share;
            var pass: f64 = 0.5;
            var stop: f64 = 0.5;

            for (check.taps, 0..) |tap, wing| {
                const offset: f64 = @floatFromInt(2 * wing + 1);
                const turn: f64 = std.math.tau * offset / check.rate_hz;

                pass += 2 * @as(f64, tap) * @cos(turn * pass_hz);
                stop += 2 * @as(f64, tap) * @cos(turn * stop_hz);
            }

            ripple = @max(ripple, @abs(pass - 1));
            leak = @max(leak, @abs(stop));
        }

        try testing.expect(ripple < 1e-4);
        try testing.expect(leak < 1e-4);
    }
}

test "the tube with no drive and no compression differs from its input by less than -40 dB" {
    const rack = try testing.allocator.create(Rack);
    defer testing.allocator.destroy(rack);

    const frames: u32 = 24;
    const output = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(output);

    const tones = [_]Tone{
        .{ .amplitude = 0.3, .frequency_hz = 220 },
        .{ .amplitude = 0.15, .frequency_hz = 1250 },
        .{ .amplitude = 0.05, .frequency_hz = 3100 },
    };

    var settings = Settings.neutral;

    settings.slots[0] = .{ .kind = .tube, .horizontal = 0, .vertical = 0 };
    rack.init();
    chord_run(rack, &.{ .origin = 0, .output = output, .settings = &settings, .tones = &tones });

    var error_energy: f64 = 0;
    var signal_energy: f64 = 0;

    for (4 * frame_samples..frames * frame_samples) |index| {
        const input = chord_at(&tones, @intCast(index - tube_latency_samples));
        const difference = output[index] - input;

        error_energy += difference * difference;
        signal_energy += input * input;
    }

    const error_db: f64 = 10 * @log10(error_energy / signal_energy);

    try testing.expect(error_db < -40);
}

test "more drive gives more harmonic distortion" {
    const rack = try testing.allocator.create(Rack);
    defer testing.allocator.destroy(rack);

    const output = try testing.allocator.alloc(f32, 16 * frame_samples);
    defer testing.allocator.free(output);

    const tones = [_]Tone{.{ .amplitude = reference_amplitude, .frequency_hz = 1000 }};
    var previous: f32 = 0;

    for ([_]f32{ 0, 0.25, 0.5, 0.75, 1 }) |drive| {
        var settings = Settings.neutral;

        settings.slots[0] = .{ .kind = .tube, .horizontal = 0, .vertical = drive };
        rack.init();

        chord_run(
            rack,
            &.{ .origin = 0, .output = output, .settings = &settings, .tones = &tones },
        );

        const window = output[8 * frame_samples ..];
        var harmonic_energy: f32 = 0;

        for (2..10) |order| {
            const harmonic = amplitude_of(window, 1000 * @as(f32, @floatFromInt(order)));

            harmonic_energy += harmonic * harmonic;
        }

        const fundamental: f32 = amplitude_of(window, 1000);
        const distortion: f32 = @sqrt(harmonic_energy) / fundamental;

        try testing.expect(distortion > previous);

        previous = distortion;
    }

    try testing.expect(previous > 0.1);
}

test "compression shrinks a +12 dB input step at the output" {
    const rack = try testing.allocator.create(Rack);
    defer testing.allocator.destroy(rack);

    var steps_db: [2]f32 = undefined;

    for ([_]f32{ 0, 1 }, &steps_db) |compression, *step_db| {
        var settings = Settings.neutral;
        var energies: [2]f64 = @splat(0);

        settings.slots[0] = .{ .kind = .tube, .horizontal = compression, .vertical = 0 };
        rack.init();

        for (0..200) |frame| {
            const loud = frame >= 100;
            const amplitude: f32 = if (loud) 0.2 else 0.05;
            const tones = [_]Tone{.{ .amplitude = amplitude, .frequency_hz = 1000 }};
            const first: u32 = @intCast(frame * frame_samples);
            var stereo: Stereo = undefined;

            for (&stereo.left, &stereo.right, 0..) |*left, *right, index| {
                left.* = chord_at(&tones, first + @as(u32, @intCast(index)));
                right.* = left.*;
            }

            rack.process(&settings, &stereo);

            if (@mod(frame, 100) < 50) continue;

            for (stereo.left) |sample| energies[@intFromBool(loud)] += sample * sample;
        }

        const ratio: f64 = energies[1] / energies[0];

        step_db.* = @floatCast(10 * @log10(ratio));
    }

    try testing.expectApproxEqAbs(@as(f32, 12.04), steps_db[0], 0.1);
    try testing.expect(steps_db[1] < 3);
    try testing.expect(steps_db[1] > 0);
}

test "the oversampled tube keeps aliases of a driven sine 90 dB below the fundamental" {
    const rack = try testing.allocator.create(Rack);
    defer testing.allocator.destroy(rack);

    const frames: u32 = 24;
    const output = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(output);

    const naive = try testing.allocator.alloc(f32, 20 * frame_samples);
    defer testing.allocator.free(naive);

    const tones = [_]Tone{.{ .amplitude = reference_amplitude, .frequency_hz = 2500 }};
    var settings = Settings.neutral;

    settings.slots[0] = .{ .kind = .tube, .horizontal = 0, .vertical = 1 };
    rack.init();
    chord_run(rack, &.{ .origin = 0, .output = output, .settings = &settings, .tones = &tones });

    for (naive, 0..) |*sample, index| {
        sample.* = std.math.tanh(drive_max * chord_at(&tones, @intCast(index)));
    }

    const window = output[4 * frame_samples ..];
    var alias: f32 = 0;
    var naive_alias: f32 = 0;

    for (1..36) |multiple| {
        if (@mod(multiple, 5) == 0) continue;

        const frequency_hz = 500 * @as(f32, @floatFromInt(multiple));

        alias = @max(alias, amplitude_of(window, frequency_hz));
        naive_alias = @max(naive_alias, amplitude_of(naive, frequency_hz));
    }

    const alias_db: f32 = 20 * @log10(alias / amplitude_of(window, 2500));
    const naive_alias_db: f32 = 20 * @log10(naive_alias / amplitude_of(naive, 2500));

    try testing.expect(alias_db < -90);
    try testing.expect(naive_alias_db > -40);
}

test "the ring modulator puts a sine's energy at f plus and minus the carrier" {
    const rack = try testing.allocator.create(Rack);
    defer testing.allocator.destroy(rack);

    const output = try testing.allocator.alloc(f32, 16 * frame_samples);
    defer testing.allocator.free(output);

    const tones = [_]Tone{.{ .amplitude = 0.5, .frequency_hz = 1000 }};
    var settings = Settings.neutral;

    settings.slots[0] = .{ .kind = .ring, .horizontal = 0.5, .vertical = 1 };
    rack.init();
    chord_run(rack, &.{ .origin = 0, .output = output, .settings = &settings, .tones = &tones });

    const window = output[8 * frame_samples ..];

    try testing.expectApproxEqAbs(@as(f32, 0.25), amplitude_of(window, 800), 0.005);
    try testing.expectApproxEqAbs(@as(f32, 0.25), amplitude_of(window, 1200), 0.005);
    try testing.expect(amplitude_of(window, 1000) < 0.002);
}

test "a kind change has no jump larger than the signal's own sample-to-sample change" {
    const rack = try testing.allocator.create(Rack);
    defer testing.allocator.destroy(rack);

    const slots = [_]Slot{
        .{ .kind = .filter, .horizontal = 0.3, .vertical = 0.4 },
        .{ .kind = .tube, .horizontal = 0.5, .vertical = 0.8 },
        .{ .kind = .ring, .horizontal = 0.4, .vertical = 0.7 },
        .{ .kind = .off, .horizontal = 0, .vertical = 0 },
        .{ .kind = .tube, .horizontal = 0.2, .vertical = 0.5 },
        .{ .kind = .filter, .horizontal = 0.6, .vertical = 0.9 },
    };

    const frames_per_slot: u32 = 8;
    const frames = slots.len * frames_per_slot;
    const output = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(output);

    const tones = [_]Tone{.{ .amplitude = 0.4, .frequency_hz = 330 }};

    rack.init();

    for (slots, 0..) |slot, position| {
        var settings = Settings.neutral;
        const start: u32 = @intCast(position * frames_per_slot * frame_samples);

        const run: Run = .{
            .origin = start,
            .output = output[start..][0 .. frames_per_slot * frame_samples],
            .settings = &settings,
            .tones = &tones,
        };

        settings.slots[0] = slot;
        chord_run(rack, &run);
    }

    for (1..slots.len) |position| {
        const frame = position * frames_per_slot;
        const before = output[(frame - 1) * frame_samples .. frame * frame_samples];
        const switched = output[frame * frame_samples - 1 .. (frame + 1) * frame_samples];
        const after = output[(frame + 1) * frame_samples .. (frame + 4) * frame_samples];
        const around = output[(frame - 1) * frame_samples .. (frame + 2) * frame_samples];
        const own: f32 = @max(step_max_of(before), step_max_of(after));
        const crossing: f32 = peak_of(around) * (2.0 / frame_length);

        try testing.expect(step_max_of(switched) <= own + crossing);
    }
}

test "the lane hyperbolic tangent stays within 5e-7 of the library one and saturates exactly" {
    const count: u32 = 120_000;
    const step: f32 = 24.0 / @as(f32, @floatFromInt(count * lanes));
    var error_largest: f64 = 0;

    for (0..count) |block| {
        var values: [lanes]f32 = undefined;

        for (&values, 0..) |*value, lane| {
            const position: f32 = @floatFromInt(block * lanes + lane);

            value.* = -12 + position * step;
        }

        const results: [lanes]f32 = tanh_of(&@as(Lane, values));
        const mirrored: [lanes]f32 = tanh_of(&-@as(Lane, values));

        for (values, results, mirrored) |value, result, opposite| {
            const expected = std.math.tanh(@as(f64, value));

            error_largest = @max(error_largest, @abs(result - expected));

            try testing.expectEqual(-result, opposite);

            if (@abs(value) >= saturation_limit) {
                try testing.expectEqual(std.math.sign(value), result);
            }
        }
    }

    try testing.expect(error_largest < 5e-7);

    var value: f32 = 1e-6;

    for (0..140) |_| {
        const result = tanh_of(&@splat(value))[0];
        const expected = std.math.tanh(@as(f64, value));

        try testing.expectApproxEqRel(expected, result, 1e-6);

        value *= 1.1;
    }
}

test "the lane sine stays within 3e-7 of the library one over a whole turn" {
    const count: u32 = 50_000;
    const step: f32 = 1.0 / @as(f32, @floatFromInt(count * lanes));
    var error_largest: f64 = 0;

    for (0..count + 1) |block| {
        var phases: [lanes]f32 = undefined;

        for (&phases, 0..) |*phase, lane| {
            const position: f32 = @floatFromInt(block * lanes + lane);

            phase.* = @min(position * step, 1);
        }

        const results: [lanes]f32 = sine_of(&@as(Lane, phases));

        for (phases, results) |phase, result| {
            const expected = @sin(std.math.tau * @as(f64, phase));

            error_largest = @max(error_largest, @abs(result - expected));
        }
    }

    try testing.expect(error_largest < 3e-7);
}

test "silence after a tone settles every filter and tube state to exact zero" {
    const rack = try testing.allocator.create(Rack);
    defer testing.allocator.destroy(rack);

    const tones = [_]Tone{.{ .amplitude = 0.4, .frequency_hz = 330 }};
    var settings = Settings.neutral;
    var stereo: Stereo = undefined;

    settings.gain_db = 6;

    settings.slots = .{
        .{ .kind = .filter, .horizontal = 1, .vertical = 0 },
        .{ .kind = .tube, .horizontal = 0.8, .vertical = 0.7 },
        .{ .kind = .filter, .horizontal = 0.1, .vertical = 1 },
        .{ .kind = .ring, .horizontal = 0.5, .vertical = 0.8 },
    };

    rack.init();

    for (0..20) |frame| {
        const first: u32 = @intCast(frame * frame_samples);

        for (&stereo.left, &stereo.right, 0..) |*left, *right, index| {
            left.* = chord_at(&tones, first + @as(u32, @intCast(index)));
            right.* = left.*;
        }

        rack.process(&settings, &stereo);
    }

    for (rack.modules[0..3]) |*module| try testing.expect(residue_of(module) > 0);

    for (0..400) |_| {
        stereo = .silent;
        rack.process(&settings, &stereo);

        try values_expect_normal(&.{rack.gain});

        for (&rack.modules) |*module| try module_expect_normal(module);
    }

    for (&rack.modules) |*module| try testing.expectEqual(@as(f32, 0), residue_of(module));

    for (stereo.left, stereo.right) |left, right| {
        try testing.expectEqual(@as(f32, 0), left);
        try testing.expectEqual(@as(f32, 0), right);
    }
}

test "the lane half band stages match the sample by sample filters exactly" {
    const stages = try testing.allocator.create([2]Oversampler);
    defer testing.allocator.destroy(stages);

    var prng = std.Random.DefaultPrng.init(101);
    const random = prng.random();
    const lane = &stages[0];
    const reference = &stages[1];
    var input: [frame_samples]f32 = undefined;
    var output: [frame_samples]f32 = undefined;
    var output_expected: [frame_samples]f32 = undefined;
    var doubled: [2 * frame_samples]f32 = undefined;
    var doubled_expected: [2 * frame_samples]f32 = undefined;
    var quadrupled: [oversampling * frame_samples]f32 = undefined;
    var quadrupled_expected: [oversampling * frame_samples]f32 = undefined;
    const up_first = stage_of(&taps_first, &reference.up_first);
    const up_second = stage_of(&taps_second, &reference.up_second);
    const down_second = stage_of(&taps_second, &reference.down_second);
    const down_first = stage_of(&taps_first, &reference.down_first);

    stages.* = @splat(.clean);

    for (0..12) |_| {
        for (&input) |*sample| sample.* = 2 * random.float(f32) - 1;

        interpolate(&taps_first, frame_samples, &lane.up_first, &input, &doubled);
        interpolate_reference(&up_first, &input, &doubled_expected);
        try testing.expectEqualSlices(f32, &doubled_expected, &doubled);

        interpolate(&taps_second, 2 * frame_samples, &lane.up_second, &doubled, &quadrupled);
        interpolate_reference(&up_second, &doubled, &quadrupled_expected);
        try testing.expectEqualSlices(f32, &quadrupled_expected, &quadrupled);

        for (&quadrupled) |*sample| sample.* = 2 * random.float(f32) - 1;

        decimate(&taps_second, 2 * frame_samples, false, &lane.down_second, &quadrupled, &doubled);
        decimate_reference(&down_second, &quadrupled, &doubled_expected);
        try testing.expectEqualSlices(f32, &doubled_expected, &doubled);

        decimate(&taps_first, frame_samples, true, &lane.down_first, &doubled, &output);
        decimate_reference(&down_first, &doubled, &output_expected);
        try testing.expectEqualSlices(f32, &output_expected, &output);
    }

    try testing.expectEqualSlices(f32, &reference.down_first, &lane.down_first);
    try testing.expectEqualSlices(f32, &reference.up_second, &lane.up_second);
}

test "the lane shaper stays within 1e-5 of a sample by sample shaper in f64" {
    var prng = std.Random.DefaultPrng.init(103);
    const random = prng.random();
    var oversampler: Oversampler = .clean;
    var blocker: Blocker = .{ .input = 0, .output = 0 };
    var shaping: Shaping = undefined;
    var samples: [oversampling * frame_samples]f32 = undefined;
    var expected: [oversampling * frame_samples]f64 = undefined;
    var error_largest: f64 = 0;
    var peak: f64 = 0;

    for (0..60) |frame| {
        const start: f32 = 0.2 * @as(f32, @floatFromInt(@mod(frame, 6)));
        const offset: f32 = if (@mod(frame, 2) == 0) 0.5 else -0.5;
        const level: f32 = 0.05 + random.float(f32);

        const ramp: Ramp = .{
            .end = .{ .kind = .tube, .horizontal = 0, .vertical = 1 - 0.8 * start },
            .start = .{ .kind = .tube, .horizontal = 0, .vertical = start },
        };

        shaping_fill(&shaping, &ramp);

        for (&samples) |*sample| sample.* = level * (offset + random.float(f32) - 0.5);

        shape_reference(&blocker, &samples, &shaping, &expected);
        shape(&oversampler, &samples, &shaping);

        for (samples, expected) |sample, value| {
            error_largest = @max(error_largest, @abs(sample - value));
            peak = @max(peak, @abs(value));
        }
    }

    try testing.expect(peak > 0.5);
    try testing.expect(error_largest < 1e-5 * peak);
}

test "a drive change inside a frame follows the drive law and never boosts past its ends" {
    const amounts = [_]f32{ 0, 1, 0, 0.3, 0.9, 0.9, 0.45 };
    var shaping: Shaping = undefined;

    for (amounts[0 .. amounts.len - 1], amounts[1..]) |start, end| {
        const ramp: Ramp = .{
            .end = .{ .kind = .tube, .horizontal = 0, .vertical = end },
            .start = .{ .kind = .tube, .horizontal = 0, .vertical = start },
        };

        const gain_start = drive_gain_of(start);
        const gain_end = drive_gain_of(end);

        shaping_fill(&shaping, &ramp);

        for (shaping.drive, shaping.compensation, 0..) |drive, compensation, index| {
            const position: f64 = @floatFromInt(index + 1);
            const amount: f64 = start + (@as(f64, end) - start) * position * (1.0 / frame_length);
            const law = drive_max * (1.0 / drive_min);
            const drive_expected = drive_min * std.math.pow(f64, law, amount);
            const gain: f64 = @as(f64, compensation) * drive;

            try testing.expectApproxEqRel(drive_expected, drive, 1e-5);
            try testing.expect(gain >= @min(gain_start, gain_end) * (1 - 1e-5));
            try testing.expect(gain <= @max(gain_start, gain_end) * (1 + 1e-5));
        }
    }
}
