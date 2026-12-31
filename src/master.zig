const std = @import("std");

const Biquad = @import("biquad.zig");
const Stereo = @import("stereo.zig");

const assert = std.debug.assert;

const Master = @This();

gain: f32,
high_cut_hz: f32,
high_cuts: [channels]Biquad,
low_cut_hz: f32,
low_cuts: [channels]Biquad,
open: bool,

pub const Settings = struct {
    attack_ms: f32,
    gate_db: f32,
    high_cut_hz: f32,
    low_cut_hz: f32,
    release_ms: f32,

    pub const neutral: Settings = .{
        .attack_ms = 5,
        .gate_db = gate_db_min,
        .high_cut_hz = high_cut_hz_max,
        .low_cut_hz = low_cut_hz_min,
        .release_ms = 150,
    };
};

const Decision = struct {
    gate_db: f32,
    level_db: f32,
    open: bool,
};

pub const frame_samples: u32 = 480;
pub const gate_db_min: f32 = -80;
pub const high_cut_hz_max: f32 = 20_000;
pub const hysteresis_db: f32 = 3;
pub const low_cut_hz_min: f32 = 20;
pub const sample_rate: u32 = 48000;
const channels: u32 = 2;
const quality: f32 = std.math.sqrt1_2;
const silence_db: f32 = -160;

comptime {
    assert(Stereo.frame_samples == frame_samples);
    assert(Biquad.sample_rate == sample_rate);
    assert(low_cut_hz_min < high_cut_hz_max);
    assert(hysteresis_db > 0);
}

pub fn init(master: *Master) void {
    assert(channels == 2);
    assert(quality > 0);

    const high: Biquad.Design = .{
        .frequency = high_cut_hz_max,
        .kind = .low_pass,
        .quality = quality,
    };

    const low: Biquad.Design = .{
        .frequency = low_cut_hz_min,
        .kind = .high_pass,
        .quality = quality,
    };

    master.gain = 1;
    master.high_cut_hz = high_cut_hz_max;
    master.high_cuts = @splat(Biquad.design(high));
    master.low_cut_hz = low_cut_hz_min;
    master.low_cuts = @splat(Biquad.design(low));
    master.open = true;

    assert(master.gain == 1);
}

pub fn process(
    master: *Master,
    settings: *const Settings,
    key: *const [frame_samples]f32,
    stereo: *Stereo,
) void {
    assert(settings.low_cut_hz >= low_cut_hz_min);
    assert(settings.high_cut_hz <= high_cut_hz_max);
    assert(settings.low_cut_hz < settings.high_cut_hz);

    master.redesign(settings);
    master.gate(settings, key, stereo);

    for (0..channels) |channel| {
        const samples = channel_of(stereo, @intCast(channel));
        const low_cut = &master.low_cuts[channel];
        const high_cut = &master.high_cuts[channel];

        for (samples) |*sample| sample.* = high_cut.process(low_cut.process(sample.*));

        low_cut.flush();
        high_cut.flush();
    }

    assert(stereo.finite());
}

fn redesign(master: *Master, settings: *const Settings) void {
    assert(settings.attack_ms >= 0);
    assert(settings.release_ms >= 0);

    if (settings.low_cut_hz != master.low_cut_hz) {
        const low: Biquad.Design = .{
            .frequency = settings.low_cut_hz,
            .kind = .high_pass,
            .quality = quality,
        };

        for (&master.low_cuts) |*filter| filter.retune(low);

        master.low_cut_hz = settings.low_cut_hz;
    }

    if (settings.high_cut_hz != master.high_cut_hz) {
        const high: Biquad.Design = .{
            .frequency = settings.high_cut_hz,
            .kind = .low_pass,
            .quality = quality,
        };

        for (&master.high_cuts) |*filter| filter.retune(high);

        master.high_cut_hz = settings.high_cut_hz;
    }

    assert(master.low_cut_hz == settings.low_cut_hz);
    assert(master.high_cut_hz == settings.high_cut_hz);
}

fn gate(
    master: *Master,
    settings: *const Settings,
    key: *const [frame_samples]f32,
    stereo: *Stereo,
) void {
    assert(settings.gate_db <= 0);
    assert(master.gain >= 0);
    assert(master.gain <= 1);

    master.open = opened(.{
        .gate_db = settings.gate_db,
        .level_db = level_db_of(key),
        .open = master.open,
    });

    const target: f32 = if (master.open) 1 else 0;
    const attack = alpha_of(settings.attack_ms);
    const release = alpha_of(settings.release_ms);

    for (&stereo.left, &stereo.right) |*left, *right| {
        const rate = if (target > master.gain) attack else release;

        master.gain += rate * (target - master.gain);
        left.* *= master.gain;
        right.* *= master.gain;
    }

    if (master.gain < Biquad.flush_level) master.gain = 0;

    assert(master.gain >= 0);
    assert(master.gain <= 1);
}

fn opened(decision: Decision) bool {
    assert(decision.gate_db <= 0);
    assert(decision.level_db >= silence_db);

    if (decision.gate_db <= gate_db_min) return true;
    if (decision.open) return decision.level_db >= decision.gate_db - hysteresis_db;

    return decision.level_db >= decision.gate_db;
}

fn level_db_of(samples: *const [frame_samples]f32) f32 {
    assert(samples.len == frame_samples);
    assert(silence_db < gate_db_min);

    var energy: f64 = 0;

    for (samples) |sample| energy += @as(f64, sample) * sample;

    const mean: f64 = energy / frame_samples;

    if (mean <= 0) return silence_db;

    const result: f32 = @floatCast(@max(10 * std.math.log10(mean), silence_db));

    assert(result >= silence_db);

    return result;
}

fn alpha_of(time_ms: f32) f32 {
    assert(time_ms >= 0);
    assert(std.math.isFinite(time_ms));

    if (time_ms <= 0) return 1;

    const rate: f32 = @floatFromInt(sample_rate);
    const result: f32 = 1 - @exp(-1000.0 / (time_ms * rate));

    assert(result > 0);
    assert(result <= 1);

    return result;
}

fn channel_of(stereo: *Stereo, channel: u32) *[frame_samples]f32 {
    assert(channel < channels);
    assert(stereo.left.len == frame_samples);

    return switch (channel) {
        0 => &stereo.left,
        1 => &stereo.right,
        else => unreachable,
    };
}

const testing = std.testing;

const Curve = struct {
    corner: f32,
    frequency: f32,
};

const Tone = struct {
    amplitude: f32,
    frequency: f32,
    frames: u32,
};

const Measured = struct {
    left: f32,
    right: f32,
};

fn tone_fill(frame: *[frame_samples]f32, tone: Tone, first: u32) void {
    assert(tone.frequency > 0);
    assert(tone.amplitude >= 0);
    assert(first % frame_samples == 0);

    const rate: f64 = @floatFromInt(sample_rate);

    for (frame, first..) |*sample, index| {
        const time: f64 = @as(f64, @floatFromInt(index)) / rate;
        const angle: f64 = std.math.tau * @as(f64, tone.frequency) * time;

        sample.* = @floatCast(@as(f64, tone.amplitude) * @sin(angle));
    }
}

fn gains_measured(master: *Master, settings: *const Settings, tone: Tone) Measured {
    assert(tone.frames > 20);
    assert(tone.amplitude > 0);

    var key: [frame_samples]f32 = undefined;
    var stereo: Stereo = undefined;
    var energy_in: f64 = 0;
    var energy_left: f64 = 0;
    var energy_right: f64 = 0;

    tone_fill(&key, .{ .amplitude = 0.5, .frequency = 300, .frames = 1 }, 0);

    for (0..tone.frames) |frame| {
        tone_fill(&stereo.left, tone, @intCast(frame * frame_samples));
        stereo.right = stereo.left;

        const dry = stereo.left;

        master.process(settings, &key, &stereo);

        if (frame < 20) continue;

        for (dry, stereo.left, stereo.right) |before, left, right| {
            energy_in += @as(f64, before) * before;
            energy_left += @as(f64, left) * left;
            energy_right += @as(f64, right) * right;
        }
    }

    return .{
        .left = @floatCast(@sqrt(energy_left / energy_in)),
        .right = @floatCast(@sqrt(energy_right / energy_in)),
    };
}

fn butterworth_of(curve: Curve, kind: Biquad.Kind) f32 {
    assert(curve.corner > 0);
    assert(curve.frequency > 0);

    const rate: f64 = @floatFromInt(sample_rate);
    const warped: f64 = @tan(std.math.pi * @as(f64, curve.frequency) / rate);
    const warped_corner: f64 = @tan(std.math.pi * @as(f64, curve.corner) / rate);

    const ratio = switch (kind) {
        .high_pass => warped_corner / warped,
        .low_pass => warped / warped_corner,
        .band_pass => unreachable,
    };

    const result: f32 = @floatCast(1.0 / @sqrt(1 + ratio * ratio * ratio * ratio));

    assert(result >= 0);
    assert(result <= 1);

    return result;
}

test "a neutral master passes the voices through its widest cuts" {
    const master = try testing.allocator.create(Master);
    defer testing.allocator.destroy(master);

    master.init();

    const tone: Tone = .{ .amplitude = 0.3, .frequency = 1000, .frames = 60 };
    const measured = gains_measured(master, &Settings.neutral, tone);
    const low: Curve = .{ .corner = low_cut_hz_min, .frequency = 1000 };
    const high: Curve = .{ .corner = high_cut_hz_max, .frequency = 1000 };
    const expected = butterworth_of(low, .high_pass) * butterworth_of(high, .low_pass);

    try testing.expectApproxEqAbs(expected, measured.left, 1e-3);
    try testing.expectEqual(measured.left, measured.right);
    try testing.expect(master.open);
}

test "the low and high cuts follow the second order Butterworth curves" {
    const master = try testing.allocator.create(Master);
    defer testing.allocator.destroy(master);

    var settings = Settings.neutral;

    settings.low_cut_hz = 200;
    settings.high_cut_hz = 2000;

    for ([_]f32{ 50, 100, 400, 1000, 4000, 8000 }) |frequency| {
        master.init();

        const tone: Tone = .{ .amplitude = 0.3, .frequency = frequency, .frames = 80 };
        const measured = gains_measured(master, &settings, tone);
        const low: Curve = .{ .corner = settings.low_cut_hz, .frequency = frequency };
        const high: Curve = .{ .corner = settings.high_cut_hz, .frequency = frequency };
        const expected = butterworth_of(low, .high_pass) * butterworth_of(high, .low_pass);

        try testing.expectApproxEqRel(expected, measured.left, 0.02);
    }
}

test "the gate shuts below its threshold and opens above it with its time constants" {
    const master = try testing.allocator.create(Master);
    defer testing.allocator.destroy(master);

    var settings = Settings.neutral;
    var quiet: [frame_samples]f32 = undefined;
    var loud: [frame_samples]f32 = undefined;

    settings.gate_db = -40;
    settings.attack_ms = 10;
    settings.release_ms = 20;
    tone_fill(&quiet, .{ .amplitude = 0.001, .frequency = 300, .frames = 1 }, 0);
    tone_fill(&loud, .{ .amplitude = 0.1, .frequency = 300, .frames = 1 }, 0);
    master.init();

    var stereo: Stereo = .silent;

    master.process(&settings, &quiet, &stereo);

    try testing.expect(!master.open);
    try testing.expectApproxEqAbs(@exp(@as(f32, -0.5)), master.gain, 1e-3);

    for (0..9) |_| master.process(&settings, &quiet, &stereo);

    try testing.expect(master.gain < 1e-2);

    const shut = master.gain;

    master.process(&settings, &loud, &stereo);

    try testing.expect(master.open);
    try testing.expectApproxEqAbs(1 - (1 - shut) * @exp(@as(f32, -1)), master.gain, 1e-3);
}

test "the gate holds its state inside the hysteresis band" {
    const master = try testing.allocator.create(Master);
    defer testing.allocator.destroy(master);

    var settings = Settings.neutral;
    var between: [frame_samples]f32 = undefined;
    const amplitude: f32 = @sqrt(2.0) * std.math.pow(f32, 10, -41.5 / 20.0);

    settings.gate_db = -40;
    tone_fill(&between, .{ .amplitude = amplitude, .frequency = 400, .frames = 1 }, 0);

    try testing.expect(level_db_of(&between) < settings.gate_db);
    try testing.expect(level_db_of(&between) > settings.gate_db - hysteresis_db);

    var stereo: Stereo = .silent;

    master.init();
    master.process(&settings, &between, &stereo);

    try testing.expect(master.open);

    master.open = false;
    master.process(&settings, &between, &stereo);

    try testing.expect(!master.open);
}

test "silence after a tone settles the cuts and a shut gate to exact zero" {
    const master = try testing.allocator.create(Master);
    defer testing.allocator.destroy(master);

    var settings = Settings.neutral;
    const tone: Tone = .{ .amplitude = 0.3, .frequency = 300, .frames = 1 };

    settings.gate_db = -40;
    settings.release_ms = 20;
    settings.low_cut_hz = 80;
    settings.high_cut_hz = 8000;
    master.init();

    var key: [frame_samples]f32 = undefined;
    var stereo: Stereo = undefined;

    tone_fill(&key, tone, 0);

    for (0..20) |frame| {
        tone_fill(&stereo.left, tone, @intCast(frame * frame_samples));
        stereo.right = stereo.left;
        master.process(&settings, &key, &stereo);
    }

    try testing.expect(master.open);
    try testing.expect(master.low_cuts[0].residue() > 0);
    try testing.expect(master.high_cuts[0].residue() > 0);

    @memset(&key, 0);

    for (0..400) |_| {
        stereo = .silent;
        master.process(&settings, &key, &stereo);

        if (master.gain != 0) try testing.expect(std.math.isNormal(master.gain));

        for (master.low_cuts ++ master.high_cuts) |filter| {
            const residue = filter.residue();

            if (residue != 0) try testing.expect(std.math.isNormal(residue));
        }
    }

    try testing.expect(!master.open);
    try testing.expectEqual(@as(f32, 0), master.gain);

    for (master.low_cuts ++ master.high_cuts) |filter| {
        try testing.expectEqual(@as(f32, 0), filter.residue());
    }

    for (stereo.left, stereo.right) |left, right| {
        try testing.expectEqual(@as(f32, 0), left);
        try testing.expectEqual(@as(f32, 0), right);
    }
}
