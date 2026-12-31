const std = @import("std");

const Biquad = @import("biquad.zig");
const History = @import("history.zig");

const assert = std.debug.assert;

const Aspiration = @This();

band_first: f32,
band_second: f32,
comb: [comb_capacity]f32,
input_power: f32,
onset_samples: u32,
period: f32,
residue_power: f32,
shape: Shape,
voicing: f32,
written: u64,

pub const Settings = struct {
    eq_frequency_hz: f32,
    eq_gain_db: f32,
    eq_quality: f32,
    level_db: f32,

    pub const neutral: Settings = .{
        .eq_frequency_hz = 0,
        .eq_gain_db = 0,
        .eq_quality = 1,
        .level_db = 0,
    };

    pub fn active(settings: *const Settings) bool {
        assert(@abs(settings.level_db) <= level_db_max);
        assert(@abs(settings.eq_gain_db) <= eq_gain_db_max);

        if (settings.level_db != 0) return true;
        if (settings.eq_frequency_hz == 0) return false;

        return settings.eq_gain_db != 0;
    }

    fn assert_valid(settings: *const Settings) void {
        assert(@abs(settings.level_db) <= level_db_max);
        assert(@abs(settings.eq_gain_db) <= eq_gain_db_max);
        assert(settings.eq_quality >= eq_quality_min);
        assert(settings.eq_quality <= eq_quality_max);

        if (settings.eq_frequency_hz == 0) return;

        assert(settings.eq_frequency_hz >= eq_frequency_hz_min);
        assert(settings.eq_frequency_hz <= eq_frequency_hz_max);
    }
};

const Shape = struct {
    equalizer_frequency_hz: f32,
    equalizer_gain: f32,
    equalizer_quality: f32,
    level: f32,

    const unity: Shape = .{
        .equalizer_frequency_hz = 1000,
        .equalizer_gain = 1,
        .equalizer_quality = 1,
        .level = 1,
    };

    fn transparent(shape: *const Shape) bool {
        assert(shape.level > 0);
        assert(shape.equalizer_gain > 0);

        if (shape.level != 1) return false;

        return shape.equalizer_gain == 1;
    }
};

const Band = struct {
    feedback_first: f32,
    feedback_second: f32,
    forward_zero: f32,
};

const Point = struct {
    band: Band,
    equalizer_gain: f32,
    level: f32,
    period: f32,
    voicing: f32,
};

const Ramp = struct {
    end: Point,
    start: Point,
};

const Reading = struct {
    input: f32,
    period: f32,
    residue: f32,
};

const Target = struct {
    onset_samples: u32,
    period: f32,
    shape: Shape,
    voicing: f32,
};

pub const eq_frequency_hz_max: f32 = 4000;
pub const eq_frequency_hz_min: f32 = 50;
pub const eq_gain_db_max: f32 = 12;
pub const eq_quality_max: f32 = 10;
pub const eq_quality_min: f32 = 0.1;
pub const frame_samples: u32 = 480;
pub const level_db_max: f32 = 12;
pub const period_max: f32 = 1300;
pub const period_min: f32 = 20;
pub const sample_rate: u32 = 48000;
const comb_capacity: u32 = 2048;
const comb_mask: u64 = comb_capacity - 1;
const fade_samples: u32 = 24;
const jump_octaves: f32 = 1.0 / 24.0;
const onset_samples_max: u32 = 3 * frame_samples;
const power_floor: f32 = 1e-12;
const residue_attack_samples: f32 = 24;
const share_rejected: f32 = 0.5;
const share_trusted: f32 = 0.25;
const smoothing_max: f32 = 0.75;

comptime {
    assert(Biquad.sample_rate == sample_rate);
    assert(std.math.isPowerOfTwo(comb_capacity));
    assert(period_max + 4 < @as(f32, @floatFromInt(comb_capacity)));
    assert(period_min > 3);
    assert(@as(f32, @floatFromInt(onset_samples_max)) > period_max);
    assert(smoothing_max < 1);
    assert(share_trusted < share_rejected);
    assert(fade_samples < frame_samples);
    assert(jump_octaves > 0);
    assert(residue_attack_samples < period_min + frame_samples);
    assert(eq_frequency_hz_max < @as(f32, @floatFromInt(sample_rate)) / 2);
    assert(Shape.unity.equalizer_frequency_hz >= eq_frequency_hz_min);
}

pub fn init(aspiration: *Aspiration) void {
    aspiration.band_first = 0;
    aspiration.band_second = 0;
    aspiration.comb = @splat(0);
    aspiration.input_power = 0;
    aspiration.onset_samples = 0;
    aspiration.period = 0;
    aspiration.residue_power = 0;
    aspiration.shape = .unity;
    aspiration.voicing = 0;
    aspiration.written = comb_capacity;

    assert(aspiration.shape.transparent());
    assert(aspiration.written > period_max);
}

pub fn process(
    aspiration: *Aspiration,
    settings: *const Settings,
    period: f32,
    frame: *[frame_samples]f32,
) void {
    settings.assert_valid();
    assert(period >= 0);
    assert(period <= period_max);

    if (period > 0) assert(period >= period_min);
    if (aspiration.voicing > 0) assert(aspiration.voicing == 1);

    const target: Target = .{
        .onset_samples = onset_of(aspiration.onset_samples, period),
        .period = if (period > 0) period else aspiration.period,
        .shape = aspiration.shape_of(settings),
        .voicing = aspiration.voicing_of(period),
    };

    const transparent = !settings.active() and aspiration.shape.transparent();
    const unvoiced = aspiration.voicing == 0 and target.voicing == 0;
    const passing = transparent or unvoiced;

    if (passing) {
        aspiration.pass(frame, &target);

        return;
    }

    if (aspiration.jumped(period)) {
        aspiration.restart(frame, &target);

        return;
    }

    const ramp = aspiration.ramp_of(&target);

    aspiration.render(&ramp, frame);
    aspiration.onset_samples = target.onset_samples;
    aspiration.period = target.period;
    aspiration.shape = target.shape;
    aspiration.voicing = target.voicing;

    for (frame) |sample| assert(std.math.isFinite(sample));
}

fn onset_of(onset_samples: u32, period: f32) u32 {
    assert(onset_samples <= onset_samples_max);
    assert(period >= 0);

    if (period == 0) return 0;

    const result = @min(onset_samples + frame_samples, onset_samples_max);

    if (result < onset_samples_max) assert(result > onset_samples);

    return result;
}

fn shape_of(aspiration: *const Aspiration, settings: *const Settings) Shape {
    assert(aspiration.shape.equalizer_frequency_hz >= eq_frequency_hz_min);
    assert(aspiration.shape.equalizer_quality >= eq_quality_min);

    var result = aspiration.shape;

    result.equalizer_gain = 1;
    result.level = gain_of(settings.level_db);

    if (settings.eq_frequency_hz > 0) {
        result.equalizer_frequency_hz = settings.eq_frequency_hz;
        result.equalizer_gain = gain_of(settings.eq_gain_db);
        result.equalizer_quality = settings.eq_quality;
    }

    assert(result.equalizer_gain > 0);
    assert(result.level > 0);

    return result;
}

fn gain_of(decibels: f32) f32 {
    assert(std.math.isFinite(decibels));
    assert(@abs(decibels) <= level_db_max);

    const result = std.math.pow(f32, 10, decibels / 20);

    assert(result > 0);

    return result;
}

fn voicing_of(aspiration: *const Aspiration, period: f32) f32 {
    assert(period >= 0);
    assert(aspiration.onset_samples <= onset_samples_max);

    if (period == 0) return 0;
    if (aspiration.voicing > 0) return 1;

    const onset: f32 = @floatFromInt(aspiration.onset_samples);

    return if (onset >= period) 1 else 0;
}

fn pass(aspiration: *Aspiration, frame: *const [frame_samples]f32, target: *const Target) void {
    assert(target.shape.level > 0);
    assert(target.period >= 0);
    assert(target.onset_samples <= onset_samples_max);

    aspiration.prime(frame, target.period);
    aspiration.onset_samples = target.onset_samples;
    aspiration.period = target.period;
    aspiration.shape = target.shape;
    aspiration.voicing = target.voicing;
}

fn prime(aspiration: *Aspiration, samples: []const f32, period: f32) void {
    assert(samples.len <= frame_samples);
    assert(period >= 0);

    const span = if (period > 0) period else @as(f32, frame_samples);
    const release = 1.0 / span;

    for (samples) |sample| {
        assert(std.math.isFinite(sample));

        aspiration.comb[aspiration.written & comb_mask] = sample;
        aspiration.written += 1;
        aspiration.input_power += release * (sample * sample - aspiration.input_power);
    }

    if (aspiration.input_power < power_floor) aspiration.input_power = 0;

    aspiration.band_first = 0;
    aspiration.band_second = 0;
    aspiration.residue_power = 0;
}

fn jumped(aspiration: *const Aspiration, period: f32) bool {
    assert(period >= 0);
    assert(aspiration.period >= 0);

    if (aspiration.voicing == 0) return false;
    if (period == 0) return false;

    assert(aspiration.period >= period_min);

    return @abs(std.math.log2(period / aspiration.period)) > jump_octaves;
}

fn restart(aspiration: *Aspiration, frame: *[frame_samples]f32, target: *const Target) void {
    assert(aspiration.voicing == 1);
    assert(target.period >= period_min);

    const held: Point = .{
        .band = band_of(aspiration.shape),
        .equalizer_gain = aspiration.shape.equalizer_gain,
        .level = aspiration.shape.level,
        .period = aspiration.period,
        .voicing = 1,
    };

    var faded = held;

    faded.voicing = 0;

    const fade: Ramp = .{ .end = faded, .start = held };
    const count: f32 = @floatFromInt(fade_samples);

    for (frame[0..fade_samples], 0..) |*sample, index| {
        const share = @as(f32, @floatFromInt(index + 1)) / count;
        const point = point_at(&fade, share);

        sample.* = aspiration.step(&point, sample.*);
    }

    aspiration.prime(frame[fade_samples..], target.period);
    aspiration.onset_samples = frame_samples - fade_samples;
    aspiration.period = target.period;
    aspiration.shape = target.shape;
    aspiration.voicing = 0;

    assert(aspiration.onset_samples < onset_samples_max);
}

fn ramp_of(aspiration: *const Aspiration, target: *const Target) Ramp {
    assert(target.period >= period_min);
    assert(target.shape.level > 0);

    const period_start = if (aspiration.voicing > 0) aspiration.period else target.period;
    var shape_start = aspiration.shape;

    if (shape_start.equalizer_gain == 1) {
        shape_start.equalizer_frequency_hz = target.shape.equalizer_frequency_hz;
        shape_start.equalizer_quality = target.shape.equalizer_quality;
    }

    assert(period_start >= period_min);
    assert(shape_start.equalizer_frequency_hz >= eq_frequency_hz_min);

    return .{
        .end = .{
            .band = band_of(target.shape),
            .equalizer_gain = target.shape.equalizer_gain,
            .level = target.shape.level,
            .period = target.period,
            .voicing = target.voicing,
        },
        .start = .{
            .band = band_of(shape_start),
            .equalizer_gain = shape_start.equalizer_gain,
            .level = shape_start.level,
            .period = period_start,
            .voicing = aspiration.voicing,
        },
    };
}

fn band_of(shape: Shape) Band {
    assert(shape.equalizer_frequency_hz >= eq_frequency_hz_min);
    assert(shape.equalizer_frequency_hz <= eq_frequency_hz_max);

    const design = Biquad.design(.{
        .frequency = shape.equalizer_frequency_hz,
        .kind = .band_pass,
        .quality = shape.equalizer_quality * @sqrt(shape.equalizer_gain),
    });

    assert(design.forward_first == 0);
    assert(design.forward_second == -design.forward_zero);

    return .{
        .feedback_first = design.feedback_first,
        .feedback_second = design.feedback_second,
        .forward_zero = design.forward_zero,
    };
}

fn render(aspiration: *Aspiration, ramp: *const Ramp, frame: *[frame_samples]f32) void {
    assert(ramp.start.period >= period_min);
    assert(ramp.end.period >= period_min);

    const count: f32 = @floatFromInt(frame_samples);

    for (frame, 0..) |*sample, index| {
        const share = @as(f32, @floatFromInt(index + 1)) / count;
        const point = point_at(ramp, share);

        sample.* = aspiration.step(&point, sample.*);
    }
}

fn point_at(ramp: *const Ramp, share: f32) Point {
    assert(share > 0);
    assert(share <= 1);

    const start = &ramp.start;
    const end = &ramp.end;
    const lerp = std.math.lerp;

    return .{
        .band = .{
            .feedback_first = lerp(start.band.feedback_first, end.band.feedback_first, share),
            .feedback_second = lerp(start.band.feedback_second, end.band.feedback_second, share),
            .forward_zero = lerp(start.band.forward_zero, end.band.forward_zero, share),
        },
        .equalizer_gain = lerp(start.equalizer_gain, end.equalizer_gain, share),
        .level = lerp(start.level, end.level, share),
        .period = lerp(start.period, end.period, share),
        .voicing = lerp(start.voicing, end.voicing, share),
    };
}

fn step(aspiration: *Aspiration, point: *const Point, input: f32) f32 {
    assert(std.math.isFinite(input));
    assert(point.voicing >= 0);
    assert(point.voicing <= 1);

    const harmonic = aspiration.predicted(point.period);
    const residue = input - harmonic;

    const confidence = aspiration.confidence_of(.{
        .input = input,
        .period = point.period,
        .residue = residue,
    });

    const smoothing = smoothing_max * point.voicing * confidence;

    aspiration.comb[aspiration.written & comb_mask] = std.math.lerp(input, harmonic, smoothing);
    aspiration.written += 1;

    const trusted = confidence * residue;
    const band = aspiration.band_step(&point.band, trusted);
    const level_change = (point.level - 1) * trusted;
    const equalizer_change = point.level * (point.equalizer_gain - 1) * band;
    const result = input + point.voicing * (level_change + equalizer_change);

    assert(std.math.isFinite(result));

    return result;
}

fn confidence_of(aspiration: *Aspiration, reading: Reading) f32 {
    assert(reading.period >= period_min);
    assert(aspiration.residue_power >= 0);

    const release = 1 / reading.period;
    const attack = @max(release, 1.0 / residue_attack_samples);
    const input_energy = reading.input * reading.input;
    const residue_energy = reading.residue * reading.residue;
    const rate = if (residue_energy > aspiration.residue_power) attack else release;

    aspiration.input_power += release * (input_energy - aspiration.input_power);
    aspiration.residue_power += rate * (residue_energy - aspiration.residue_power);

    const input_power_floored: f32 = @max(aspiration.input_power, power_floor);
    const share = aspiration.residue_power / input_power_floored;
    const share_range: f32 = share_rejected - share_trusted;
    const scaled = (share_rejected - share) / share_range;
    const result = std.math.clamp(scaled, 0, 1);

    assert(result >= 0);
    assert(result <= 1);

    return result;
}

fn predicted(aspiration: *const Aspiration, period: f32) f32 {
    assert(period >= period_min);
    assert(period <= period_max);

    const written: f64 = @floatFromInt(aspiration.written);
    const place = History.place_of(written - period);
    const index = place.index;

    assert(index + 2 < aspiration.written);
    assert(index + comb_capacity > aspiration.written + 1);

    const points = [4]f32{
        aspiration.comb[(index - 1) & comb_mask],
        aspiration.comb[index & comb_mask],
        aspiration.comb[(index + 1) & comb_mask],
        aspiration.comb[(index + 2) & comb_mask],
    };

    return History.hermite(points, place.fraction);
}

fn band_step(aspiration: *Aspiration, band: *const Band, sample: f32) f32 {
    assert(std.math.isFinite(sample));
    assert(@abs(band.feedback_second) < 1);

    const result = band.forward_zero * sample + aspiration.band_first;

    aspiration.band_first = aspiration.band_second - band.feedback_first * result;
    aspiration.band_second = -band.forward_zero * sample - band.feedback_second * result;

    assert(std.math.isFinite(result));

    return result;
}

const testing = std.testing;

const Run = struct {
    frames: u32,
    noise: f32,
    seed: u64,
    settings: Settings,
};

const Powers = struct {
    change: f64,
    input: f64,
    noise: f64,
    output: f64,
    residual: f64,
};

const Residue = struct {
    noise: []f32,
    residual: []f32,
};

const frames_settle: u32 = 20;
const tone_hz: f64 = 220;
const tone_period: f32 = @floatCast(@as(f64, @floatFromInt(sample_rate)) / tone_hz);

fn clean_at(index: u64) f32 {
    assert(index < 60 * sample_rate);

    const rate: f64 = @floatFromInt(sample_rate);
    const time = @as(f64, @floatFromInt(index)) / rate;
    var result: f64 = 0;

    for (1..6) |harmonic| {
        const order: f64 = @floatFromInt(harmonic);

        result += 0.3 / order * @sin(std.math.tau * tone_hz * order * time + order);
    }

    assert(@abs(result) < 1);

    return @floatCast(result);
}

fn measure(aspiration: *Aspiration, run: *const Run) Powers {
    assert(run.frames > frames_settle);
    assert(run.noise >= 0);

    var prng = std.Random.DefaultPrng.init(run.seed);
    const random = prng.random();
    var powers: Powers = .{ .change = 0, .input = 0, .noise = 0, .output = 0, .residual = 0 };

    for (0..run.frames) |round| {
        var clean: [frame_samples]f32 = undefined;
        var frame: [frame_samples]f32 = undefined;

        for (&clean, &frame, 0..) |*tone, *sample, index| {
            tone.* = clean_at(round * frame_samples + index);
            sample.* = tone.* + run.noise * random.floatNorm(f32);
        }

        var input: [frame_samples]f32 = undefined;

        @memcpy(&input, &frame);
        aspiration.process(&run.settings, tone_period, &frame);

        if (round < frames_settle) continue;

        for (clean, input, frame) |tone, before, after| {
            const change: f64 = after - before;
            const noise: f64 = before - tone;
            const residual: f64 = after - tone;

            powers.change += change * change;
            powers.input += @as(f64, before) * before;
            powers.noise += noise * noise;
            powers.output += @as(f64, after) * after;
            powers.residual += residual * residual;
        }
    }

    assert(powers.input > 0);

    return powers;
}

fn collect(aspiration: *Aspiration, settings: *const Settings, residue: *const Residue) void {
    assert(residue.noise.len == residue.residual.len);
    assert(residue.noise.len % frame_samples == 0);

    const rounds = frames_settle + @divExact(residue.noise.len, frame_samples);
    var prng = std.Random.DefaultPrng.init(29);
    const random = prng.random();

    for (0..rounds) |round| {
        var frame: [frame_samples]f32 = undefined;
        var noise: [frame_samples]f32 = undefined;

        for (&frame, &noise, 0..) |*sample, *added, index| {
            added.* = 0.05 * random.floatNorm(f32);
            sample.* = clean_at(round * frame_samples + index) + added.*;
        }

        aspiration.process(settings, tone_period, &frame);

        if (round < frames_settle) continue;

        const offset = (round - frames_settle) * frame_samples;

        for (frame, noise, 0..) |sample, added, index| {
            residue.noise[offset + index] = added;
            residue.residual[offset + index] = sample - clean_at(round * frame_samples + index);
        }
    }
}

fn power_near(samples: []const f32, frequency_hz: f64) f64 {
    assert(samples.len > 0);
    assert(frequency_hz > 100);

    var result: f64 = 0;

    for (0..11) |step_index| {
        const offset: f64 = @floatFromInt(step_index);

        result += goertzel_power(samples, frequency_hz + 10 * (offset - 5));
    }

    assert(result >= 0);

    return result;
}

fn goertzel_power(samples: []const f32, frequency_hz: f64) f64 {
    assert(samples.len > 0);
    assert(frequency_hz > 0);

    const rate: f64 = @floatFromInt(sample_rate);
    const coefficient = 2 * @cos(std.math.tau * frequency_hz / rate);
    var first: f64 = 0;
    var second: f64 = 0;

    for (samples) |sample| {
        const next = sample + coefficient * first - second;

        second = first;
        first = next;
    }

    const result = first * first + second * second - coefficient * first * second;

    assert(result > -1e-6);

    return @max(result, 0);
}

fn peaking_db(settings: *const Settings, frequency_hz: f64) f64 {
    assert(settings.eq_frequency_hz > 0);
    assert(frequency_hz > 0);

    const rate: f64 = @floatFromInt(sample_rate);
    const amplitude: f64 = std.math.pow(f64, 10, settings.eq_gain_db / 40.0);
    const centre: f64 = std.math.tau * @as(f64, settings.eq_frequency_hz) / rate;
    const alpha: f64 = @sin(centre) / (2 * @as(f64, settings.eq_quality));
    const middle: f64 = -2 * @cos(centre);
    const omega: f64 = std.math.tau * frequency_hz / rate;
    const numerator_first: f64 = 1 + alpha * amplitude;
    const numerator_last: f64 = 1 - alpha * amplitude;
    const denominator_first: f64 = 1 + alpha / amplitude;
    const denominator_last: f64 = 1 - alpha / amplitude;

    const numerator: f64 = std.math.hypot(
        numerator_first + middle * @cos(omega) + numerator_last * @cos(2 * omega),
        middle * @sin(omega) + numerator_last * @sin(2 * omega),
    );

    const denominator: f64 = std.math.hypot(
        denominator_first + middle * @cos(omega) + denominator_last * @cos(2 * omega),
        middle * @sin(omega) + denominator_last * @sin(2 * omega),
    );

    assert(denominator > 0);

    return 20 * std.math.log10(numerator / denominator);
}

fn decibels_of(ratio: f64) f64 {
    assert(ratio > 0);
    assert(std.math.isFinite(ratio));

    return 10 * std.math.log10(ratio);
}

const Heard = struct {
    change_db: f64,
    peak_share: f32,
};

fn note_changes_heard(aspiration: *Aspiration, late_frames: u32) Heard {
    assert(late_frames <= 1);
    assert(frames_settle <= 20);

    var settings = Settings.neutral;
    var phase: f64 = 0;
    var late: f32 = note_period_at(0);
    var change_energy: f64 = 0;
    var tone_energy: f64 = 0;
    var change_peak: f32 = 0;
    var tone_peak: f32 = 0;

    settings.level_db = level_db_max;
    aspiration.init();

    for (0..100) |round| {
        const period = note_period_at(round);
        var input: [frame_samples]f32 = undefined;

        for (&input) |*sample| {
            sample.* = harmonics_at(phase);
            phase += 1 / @as(f64, period);
            phase -= @floor(phase);
        }

        var frame = input;

        aspiration.process(&settings, if (late_frames > 0) late else period, &frame);
        late = period;

        if (round < frames_settle) continue;

        for (input, frame) |before, after| {
            const change: f64 = after - before;

            change_energy += change * change;
            tone_energy += @as(f64, before) * before;
            change_peak = @max(change_peak, @abs(after - before));
            tone_peak = @max(tone_peak, @abs(before));
        }
    }

    assert(tone_energy > 0);

    return .{
        .change_db = decibels_of(@max(change_energy, 1e-30) / tone_energy),
        .peak_share = change_peak / tone_peak,
    };
}

fn harmonics_at(phase: f64) f32 {
    assert(phase >= 0);
    assert(phase < 1);

    var result: f64 = 0;

    for (1..6) |harmonic| {
        const order: f64 = @floatFromInt(harmonic);

        result += 0.3 / order * @sin(std.math.tau * order * phase + order);
    }

    assert(@abs(result) < 1);

    return @floatCast(result);
}

fn note_period_at(round: u64) f32 {
    assert(round < 1000);

    const shares = [_]f32{ 1, 0.75, 1, 1.335, 0.89 };
    const result = tone_period * shares[@divFloor(round, 20) % shares.len];

    assert(result >= period_min);
    assert(result <= period_max);

    return result;
}

fn glide_input_at(index: u64) f32 {
    assert(index < 60 * sample_rate);

    const rate: f64 = @floatFromInt(sample_rate);
    const time = @as(f64, @floatFromInt(index)) / rate;
    const below: f64 = 0.4 * @sin(std.math.tau * (0.5 * tone_hz) * time);
    const result = @as(f64, clean_at(index)) + below;

    assert(@abs(result) < 2);

    return @floatCast(result);
}

fn glide_period_at(round: u64) f32 {
    assert(round < 1000);

    const shares = [3]f32{ 1, 1.25, 0.8 };
    const result = tone_period * shares[round % 3];

    assert(result >= period_min);
    assert(result <= period_max);

    return result;
}

fn glide_settings_at(round: u64) Settings {
    assert(round < 1000);

    const result: Settings = switch (@as(u2, @truncate(round))) {
        0 => .{ .eq_frequency_hz = 0, .eq_gain_db = 0, .eq_quality = 1, .level_db = -12 },
        1 => .{ .eq_frequency_hz = 110, .eq_gain_db = 12, .eq_quality = 1, .level_db = 0 },
        2 => .{ .eq_frequency_hz = 300, .eq_gain_db = -12, .eq_quality = 2, .level_db = 12 },
        3 => .{ .eq_frequency_hz = 110, .eq_gain_db = -12, .eq_quality = 0.5, .level_db = 6 },
    };

    result.assert_valid();

    return result;
}

test "harmonic plus aspiration rebuilds the input exactly at unity level and a flat equalizer" {
    const aspiration = try testing.allocator.create(Aspiration);
    defer testing.allocator.destroy(aspiration);

    aspiration.init();

    const point: Point = .{
        .band = band_of(Shape.unity),
        .equalizer_gain = 1,
        .level = 1,
        .period = tone_period,
        .voicing = 1,
    };

    var prng = std.Random.DefaultPrng.init(5);
    const random = prng.random();
    var aspiration_energy: f64 = 0;
    var noise_energy: f64 = 0;

    for (0..40 * frame_samples) |index| {
        const noise = 0.05 * random.floatNorm(f32);
        const input = clean_at(index) + noise;
        const harmonic = aspiration.predicted(point.period);
        const output = aspiration.step(&point, input);

        try testing.expectEqualSlices(u8, std.mem.asBytes(&input), std.mem.asBytes(&output));

        if (index < frames_settle * frame_samples) continue;

        const residue: f64 = input - harmonic;

        aspiration_energy += residue * residue;
        noise_energy += @as(f64, noise) * noise;
    }

    const variance_share: f64 = (1 - @as(f64, smoothing_max)) / (1 + @as(f64, smoothing_max));
    const expected = decibels_of(1 + variance_share);
    const measured = decibels_of(aspiration_energy / noise_energy);

    try testing.expectApproxEqAbs(expected, measured, 0.5);
}

test "a periodic tone passes within half a decibel at the deepest reduction" {
    const aspiration = try testing.allocator.create(Aspiration);
    defer testing.allocator.destroy(aspiration);

    aspiration.init();

    var settings = Settings.neutral;

    settings.level_db = -level_db_max;

    const powers = measure(aspiration, &.{
        .frames = 80,
        .noise = 0,
        .seed = 1,
        .settings = settings,
    });

    const level = decibels_of(powers.output / powers.input);
    const error_level = decibels_of(powers.change / powers.input);

    try testing.expect(@abs(level) < 0.5);
    try testing.expect(error_level < -40);
}

test "noise on a periodic tone falls at the deepest reduction and rises at the largest increase" {
    const aspiration = try testing.allocator.create(Aspiration);
    defer testing.allocator.destroy(aspiration);

    var settings = Settings.neutral;

    aspiration.init();
    settings.level_db = -level_db_max;

    const reduced = measure(aspiration, &.{
        .frames = 120,
        .noise = 0.05,
        .seed = 9,
        .settings = settings,
    });

    aspiration.init();
    settings.level_db = level_db_max;

    const increased = measure(aspiration, &.{
        .frames = 120,
        .noise = 0.05,
        .seed = 9,
        .settings = settings,
    });

    const reduction = decibels_of(reduced.residual / reduced.noise);
    const increase = decibels_of(increased.residual / increased.noise);

    try testing.expect(reduction < -6);
    try testing.expect(increase > 6);
}

test "the equalizer lifts the aspiration near its frequency and leaves it alone far away" {
    const aspiration = try testing.allocator.create(Aspiration);
    defer testing.allocator.destroy(aspiration);

    aspiration.init();

    const length = 100 * frame_samples;
    const noise = try testing.allocator.alloc(f32, length);
    defer testing.allocator.free(noise);

    const residual = try testing.allocator.alloc(f32, length);
    defer testing.allocator.free(residual);

    const settings: Settings = .{
        .eq_frequency_hz = 2000,
        .eq_gain_db = eq_gain_db_max,
        .eq_quality = 2,
        .level_db = 0,
    };

    collect(aspiration, &settings, &.{ .noise = noise, .residual = residual });

    const residual_near: f64 = power_near(residual, 2000);
    const residual_far: f64 = power_near(residual, 10000);
    const noise_near: f64 = power_near(noise, 2000);
    const noise_far: f64 = power_near(noise, 10000);
    const near = decibels_of(residual_near / noise_near);
    const far = decibels_of(residual_far / noise_far);

    try testing.expectApproxEqAbs(peaking_db(&settings, 2000), near, 1);
    try testing.expectApproxEqAbs(peaking_db(&settings, 10000), far, 1);
    try testing.expect(near > 9);
    try testing.expect(@abs(far) < 1);
}

test "the equalizer follows the analytic peaking curve on the aspiration, scaled by the level" {
    const aspiration = try testing.allocator.create(Aspiration);
    defer testing.allocator.destroy(aspiration);

    aspiration.init();

    const settings: Settings = .{
        .eq_frequency_hz = 2000,
        .eq_gain_db = eq_gain_db_max,
        .eq_quality = 2,
        .level_db = -6,
    };

    const shape = aspiration.shape_of(&settings);

    const point: Point = .{
        .band = band_of(shape),
        .equalizer_gain = shape.equalizer_gain,
        .level = shape.level,
        .period = tone_period,
        .voicing = 1,
    };

    const noise = try testing.allocator.alloc(f32, sample_rate);
    defer testing.allocator.free(noise);

    const residue = try testing.allocator.alloc(f32, sample_rate);
    defer testing.allocator.free(residue);

    const shaped = try testing.allocator.alloc(f32, sample_rate);
    defer testing.allocator.free(shaped);

    var prng = std.Random.DefaultPrng.init(31);

    for (noise) |*sample| sample.* = 0.05 * prng.random().floatNorm(f32);

    for (0..2) |_| {
        for (noise, residue, shaped, 0..) |added, *before, *after, index| {
            const input = clean_at(index) + added;
            const harmonic = aspiration.predicted(point.period);
            const output = aspiration.step(&point, input);

            before.* = input - harmonic;
            after.* = output - harmonic;
        }
    }

    for ([_]f64{ 1000, 1414, 2000, 2828, 4000, 10000 }) |frequency_hz| {
        const shaped_power: f64 = goertzel_power(shaped, frequency_hz);
        const residue_power: f64 = goertzel_power(residue, frequency_hz);
        const ratio = shaped_power / residue_power;
        const expected = @as(f64, settings.level_db) + peaking_db(&settings, frequency_hz);

        try testing.expectApproxEqAbs(expected, decibels_of(ratio), 0.01);
    }
}

test "unvoiced frames and the first voiced frame, which primes the comb, pass unchanged" {
    const aspiration = try testing.allocator.create(Aspiration);
    defer testing.allocator.destroy(aspiration);

    aspiration.init();

    const settings: Settings = .{
        .eq_frequency_hz = 3000,
        .eq_gain_db = 6,
        .eq_quality = 1,
        .level_db = -level_db_max,
    };

    var prng = std.Random.DefaultPrng.init(17);
    const random = prng.random();

    for (0..60) |round| {
        const voiced = round >= 10 and round < 40;
        var frame: [frame_samples]f32 = undefined;

        for (&frame, 0..) |*sample, index| {
            sample.* = clean_at(round * frame_samples + index) + 0.05 * random.floatNorm(f32);
        }

        var input: [frame_samples]f32 = undefined;

        @memcpy(&input, &frame);
        aspiration.process(&settings, if (voiced) tone_period else 0, &frame);

        const same = std.mem.eql(u8, std.mem.asBytes(&input), std.mem.asBytes(&frame));
        const expected = round <= 10 or round > 40;

        try testing.expectEqual(expected, same);
    }
}

test "a clean tone keeps its level through a voiced onset at the largest increase" {
    const aspiration = try testing.allocator.create(Aspiration);
    defer testing.allocator.destroy(aspiration);

    aspiration.init();

    var settings = Settings.neutral;

    settings.level_db = level_db_max;

    var change_energy: f64 = 0;
    var tone_energy: f64 = 0;

    for (0..30) |round| {
        const voiced = round >= 5;
        var frame: [frame_samples]f32 = @splat(0);
        var input: [frame_samples]f32 = undefined;

        if (voiced) {
            for (&frame, 0..) |*sample, index| sample.* = clean_at(round * frame_samples + index);
        }

        @memcpy(&input, &frame);
        aspiration.process(&settings, if (voiced) tone_period else 0, &frame);

        for (input, frame) |before, after| {
            const change: f64 = after - before;

            change_energy += change * change;
            tone_energy += @as(f64, before) * before;
        }
    }

    try testing.expect(decibels_of(change_energy / tone_energy) < -40);
}

test "an on-time note change leaves a clean voice untouched at the largest increase" {
    const aspiration = try testing.allocator.create(Aspiration);
    defer testing.allocator.destroy(aspiration);

    const heard = note_changes_heard(aspiration, 0);

    errdefer std.debug.print("on time: change {d:.2} dB, peak {d:.3}\n", .{
        heard.change_db,
        heard.peak_share,
    });

    try testing.expect(heard.change_db < -35);
    try testing.expect(heard.peak_share < 0.25);
}

test "a note change under a period one frame late lifts a clean voice only briefly" {
    const aspiration = try testing.allocator.create(Aspiration);
    defer testing.allocator.destroy(aspiration);

    const heard = note_changes_heard(aspiration, 1);

    errdefer std.debug.print("late: change {d:.2} dB, peak {d:.3}\n", .{
        heard.change_db,
        heard.peak_share,
    });

    try testing.expect(heard.change_db < -15);
    try testing.expect(heard.peak_share < 2.5);
}

test "level, equalizer, and period changes glide across each frame without a click" {
    const aspiration = try testing.allocator.create(Aspiration);
    defer testing.allocator.destroy(aspiration);

    aspiration.init();

    const rate: f32 = @floatFromInt(sample_rate);
    const band_limit: f32 = std.math.tau * 1400 / rate;
    var bend_largest: f32 = 0;
    var magnitude_largest: f32 = 0;
    var previous: [2]f32 = .{ 0, 0 };

    for (0..80) |round| {
        const settings = glide_settings_at(round);
        var frame: [frame_samples]f32 = undefined;

        for (&frame, 0..) |*sample, index| sample.* = glide_input_at(round * frame_samples + index);

        aspiration.process(&settings, glide_period_at(round), &frame);

        for (frame) |sample| {
            const bend = @abs(sample - 2 * previous[1] + previous[0]);

            bend_largest = @max(bend_largest, if (round > 0) bend else 0);
            magnitude_largest = @max(magnitude_largest, @abs(sample));
            previous = .{ previous[1], sample };
        }
    }

    try testing.expect(bend_largest < band_limit * band_limit * magnitude_largest);
}

test "neutral settings return the frame bit-identical, also after the effect ramps out" {
    const aspiration = try testing.allocator.create(Aspiration);
    defer testing.allocator.destroy(aspiration);

    aspiration.init();

    var reduced = Settings.neutral;

    reduced.level_db = -6;

    var prng = std.Random.DefaultPrng.init(23);
    const random = prng.random();

    for (0..40) |round| {
        const shaping = round >= 10 and round < 20;
        const settings = if (shaping) reduced else Settings.neutral;
        var frame: [frame_samples]f32 = undefined;

        for (&frame, 0..) |*sample, index| {
            sample.* = clean_at(round * frame_samples + index) + 0.05 * random.floatNorm(f32);
        }

        var input: [frame_samples]f32 = undefined;

        @memcpy(&input, &frame);
        aspiration.process(&settings, tone_period, &frame);

        const same = std.mem.eql(u8, std.mem.asBytes(&input), std.mem.asBytes(&frame));
        const expected = round < 10 or round > 20;

        try testing.expectEqual(expected, same);
    }
}
