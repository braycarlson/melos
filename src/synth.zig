const std = @import("std");

const scale = @import("scale.zig");

const assert = std.debug.assert;

const Synth = @This();

amplitudes: [notes_max]f32,
mix: f32,
nearest: [notes_max]i32,
phases: [notes_max][oscillator_count]f32,
pitches: [notes_max][oscillator_count]f64,
sounding: [notes_max]bool,
targets: [notes_max][oscillator_count]f32,
waves: [oscillator_count]Wave,
width: f32,

pub const Wave = enum(u1) {
    saw,
    pulse,
};

pub const Notes = struct {
    frequencies: [notes_max]f32,
    voiced: bool,
};

pub const Settings = struct {
    detune_cents: f32,
    glide_ms: f32,
    intervals: [oscillator_count]i32,
    mask: scale.Mask,
    mix: f32,
    octaves: [oscillator_count]i32,
    waves: [oscillator_count]Wave,
    width: f32,

    pub const default: Settings = .{
        .detune_cents = 0,
        .glide_ms = 0,
        .intervals = @splat(0),
        .mask = 0xfff,
        .mix = 0,
        .octaves = @splat(0),
        .waves = @splat(.saw),
        .width = 0.5,
    };
};

const Aim = struct {
    pitch: f32,
    slot: u32,
};

const Frame = struct {
    glide: f64,
    mix: Ramp,
    starts: [notes_max][oscillator_count]f32,
    waves_end: [oscillator_count]Wave,
    waves_start: [oscillator_count]Wave,
    width: Ramp,

    fn wave_at(frame: *const Frame, oscillator: u32, point: Point, share: f32) f32 {
        assert(oscillator < oscillator_count);
        assert(point.phase >= 0);
        assert(share > 0);
        assert(share <= 1);

        const end = wave_of(frame.waves_end[oscillator], point);

        if (frame.waves_start[oscillator] == frame.waves_end[oscillator]) return end;

        const start = wave_of(frame.waves_start[oscillator], point);

        return std.math.lerp(start, end, share);
    }
};

const Mixdown = struct {
    power: [frame_samples]f32,
    samples: [frame_samples]f32,
};

const Point = struct {
    increment: f32,
    phase: f32,
    width: f32,
};

const Increment = struct {
    pitch: f64,
    value: f32,

    const unset: Increment = .{ .pitch = std.math.nan(f64), .value = 0 };
};

const Ramp = struct {
    end: f32,
    start: f32,

    fn at(ramp: Ramp, share: f32) f32 {
        assert(share > 0);
        assert(share <= 1);
        assert(std.math.isFinite(ramp.start));
        assert(std.math.isFinite(ramp.end));

        return std.math.lerp(ramp.start, ramp.end, share);
    }
};

const Step = struct {
    nearest: i32,
    oscillator: u32,
    pitch: f32,
};

const Voice = struct {
    increments: *[oscillator_count]Increment,
    share: f32,
    slot: u32,
};

pub const detune_cents_max: f32 = 100;
pub const frame_samples: u32 = 480;
pub const glide_ms_max: f32 = 1000;
pub const interval_steps_max: i32 = 12;
pub const notes_max: u32 = 5;
pub const octaves_max: i32 = 2;
pub const oscillator_count: u32 = 2;
pub const sample_rate: u32 = 48000;
pub const width_max: f32 = 0.95;
pub const width_min: f32 = 0.05;
const fade_ms: f32 = 4;
const hysteresis_semitones: f32 = 0.15;
const level_max: f32 = 18;
const pitch_max: f32 = @floatFromInt(scale.note_max);
const pitch_min: f32 = @floatFromInt(scale.note_min);
const pitch_snap: f64 = 1e-9;
const reference_hz: f32 = 440;
const reference_note: f32 = 69;
const wave_max: f32 = 4;
const fade_step: f32 = 1000 / (fade_ms * @as(f32, sample_rate));

comptime {
    assert(interval_steps_max <= scale.steps_max);
    assert(width_min > 0);
    assert(width_max < 1);
    assert(fade_step > 0);
    assert(fade_step < 1);
    assert(pitch_min < reference_note);
    assert(reference_note < pitch_max);
}

pub fn init(synth: *Synth) void {
    assert(notes_max > 0);
    assert(oscillator_count == 2);

    synth.amplitudes = @splat(0);
    synth.mix = 0;
    synth.nearest = @splat(0);
    synth.phases = @splat(@splat(0));
    synth.pitches = @splat(@splat(reference_note));
    synth.sounding = @splat(false);
    synth.targets = @splat(@splat(reference_note));
    synth.waves = @splat(.saw);
    synth.width = 0.5;

    for (0..notes_max) |slot| assert(!synth.audible(@intCast(slot)));
}

pub fn process(
    synth: *Synth,
    settings: *const Settings,
    notes: *const Notes,
    output: *[frame_samples]f32,
) void {
    settings_check(settings);
    notes_check(notes);

    var frame: Frame = .{
        .glide = glide_of(settings.glide_ms),
        .mix = .{ .end = settings.mix, .start = synth.mix },
        .starts = synth.targets,
        .waves_end = settings.waves,
        .waves_start = synth.waves,
        .width = .{ .end = settings.width, .start = synth.width },
    };

    if (notes.voiced) synth.notes_apply(settings, notes, &frame.starts);

    var mixdown: Mixdown = .{ .power = @splat(0), .samples = @splat(0) };

    for (0..notes_max) |index| {
        const slot: u32 = @intCast(index);

        if (synth.audible(slot)) synth.slot_render(slot, &frame, &mixdown);
    }

    normalize(frame.mix, &mixdown, output);

    synth.mix = settings.mix;
    synth.waves = settings.waves;
    synth.width = settings.width;

    for (output) |sample| {
        assert(std.math.isFinite(sample));
        assert(@abs(sample) <= level_max);
    }
}

fn settings_check(settings: *const Settings) void {
    assert(settings.detune_cents >= 0);
    assert(settings.detune_cents <= detune_cents_max);
    assert(settings.glide_ms >= 0);
    assert(settings.glide_ms <= glide_ms_max);
    assert(settings.mask != 0);
    assert(settings.mix >= 0);
    assert(settings.mix <= 1);
    assert(settings.width >= width_min);
    assert(settings.width <= width_max);

    for (settings.intervals, settings.octaves) |interval, octave| {
        assert(@abs(interval) <= interval_steps_max);
        assert(@abs(octave) <= octaves_max);
    }
}

fn notes_check(notes: *const Notes) void {
    assert(notes.frequencies.len == notes_max);

    for (notes.frequencies) |frequency_hz| {
        assert(std.math.isFinite(frequency_hz));
        assert(frequency_hz >= 0);
    }
}

fn glide_of(glide_ms: f32) f64 {
    assert(glide_ms >= 0);
    assert(glide_ms <= glide_ms_max);

    if (glide_ms == 0) return 1;

    const samples: f64 = @as(f64, glide_ms) * @as(f64, sample_rate) / 1000;
    const result = 1 - @exp(-1 / samples);

    assert(result > 0);
    assert(result <= 1);

    return result;
}

fn audible(synth: *const Synth, slot: u32) bool {
    assert(slot < notes_max);
    assert(synth.amplitudes[slot] >= 0);

    if (synth.sounding[slot]) return true;

    return synth.amplitudes[slot] > 0;
}

fn notes_apply(
    synth: *Synth,
    settings: *const Settings,
    notes: *const Notes,
    starts: *[notes_max][oscillator_count]f32,
) void {
    assert(notes.voiced);
    assert(settings.mask != 0);

    for (notes.frequencies, 0..) |frequency_hz, index| {
        if (frequency_hz > 0) {
            const aim: Aim = .{ .pitch = pitch_of(frequency_hz), .slot = @intCast(index) };

            synth.slot_aim(settings, aim, &starts[index]);
        } else {
            synth.sounding[index] = false;
        }
    }
}

fn slot_aim(
    synth: *Synth,
    settings: *const Settings,
    aim: Aim,
    start: *[oscillator_count]f32,
) void {
    assert(aim.slot < notes_max);
    assert(aim.pitch >= pitch_min);
    assert(aim.pitch <= pitch_max);

    const slot = aim.slot;
    const starting = !synth.sounding[slot];
    const held = nearest_of(aim.pitch, synth.nearest[slot]);
    const nearest = if (starting) rounded_of(aim.pitch) else held;

    for (0..oscillator_count) |oscillator| {
        const step: Step = .{
            .nearest = nearest,
            .oscillator = @intCast(oscillator),
            .pitch = aim.pitch,
        };

        const target = target_of(settings, step);

        synth.targets[slot][oscillator] = target;

        if (starting) {
            start[oscillator] = target;
            synth.pitches[slot][oscillator] = target;
        }
    }

    if (synth.amplitudes[slot] == 0) synth.phases[slot] = @splat(0);

    synth.nearest[slot] = nearest;
    synth.sounding[slot] = true;
}

fn pitch_of(frequency_hz: f32) f32 {
    assert(frequency_hz > 0);
    assert(std.math.isFinite(frequency_hz));

    const raw = reference_note + 12 * @log2(frequency_hz / reference_hz);
    const result = std.math.clamp(raw, pitch_min, pitch_max);

    assert(result >= pitch_min);
    assert(result <= pitch_max);

    return result;
}

fn nearest_of(pitch: f32, previous: i32) i32 {
    assert(pitch >= pitch_min);
    assert(pitch <= pitch_max);
    assert(previous >= scale.note_min);
    assert(previous <= scale.note_max);

    const distance = @abs(pitch - @as(f32, @floatFromInt(previous)));

    if (distance <= 0.5 + hysteresis_semitones) return previous;

    return rounded_of(pitch);
}

fn rounded_of(pitch: f32) i32 {
    assert(pitch >= pitch_min);
    assert(pitch <= pitch_max);

    const result: i32 = @intFromFloat(@round(pitch));

    assert(result >= scale.note_min);
    assert(result <= scale.note_max);

    return result;
}

fn target_of(settings: *const Settings, step: Step) f32 {
    assert(step.oscillator < oscillator_count);
    assert(step.nearest >= scale.note_min);
    assert(step.nearest <= scale.note_max);

    const steps = settings.intervals[step.oscillator];
    const stepped = scale.step(settings.mask, .{ .note = step.nearest, .steps = steps });
    const offset: f32 = @floatFromInt(stepped - step.nearest);
    const octave: f32 = @floatFromInt(12 * settings.octaves[step.oscillator]);
    const sign: f32 = if (step.oscillator == 0) -1 else 1;
    const detune = sign * settings.detune_cents / 200;
    const result = std.math.clamp(step.pitch + offset + octave + detune, pitch_min, pitch_max);

    assert(result >= pitch_min);
    assert(result <= pitch_max);

    return result;
}

fn slot_render(synth: *Synth, slot: u32, frame: *const Frame, mixdown: *Mixdown) void {
    assert(slot < notes_max);
    assert(synth.audible(slot));

    const sounding = synth.sounding[slot];
    const amplitude = &synth.amplitudes[slot];
    var increments: [oscillator_count]Increment = @splat(.unset);

    for (&mixdown.samples, &mixdown.power, 0..) |*sample, *power, index| {
        const voice: Voice = .{
            .increments = &increments,
            .share = share_of(@intCast(index)),
            .slot = slot,
        };

        const first = synth.oscillator_next(voice, 0, frame);
        const second = synth.oscillator_next(voice, 1, frame);
        const mix = frame.mix.at(voice.share);

        amplitude.* = approach(amplitude.*, sounding);
        sample.* += amplitude.* * (first + mix * second);
        power.* += amplitude.* * amplitude.*;
    }

    assert(amplitude.* >= 0);
    assert(amplitude.* <= 1);
}

fn oscillator_next(synth: *Synth, voice: Voice, oscillator: u32, frame: *const Frame) f32 {
    assert(voice.slot < notes_max);
    assert(oscillator < oscillator_count);

    const ramp: Ramp = .{
        .end = synth.targets[voice.slot][oscillator],
        .start = frame.starts[voice.slot][oscillator],
    };

    const pitch = &synth.pitches[voice.slot][oscillator];
    const phase = &synth.phases[voice.slot][oscillator];
    const target: f64 = ramp.at(voice.share);
    const gap = target - pitch.*;

    const increment = &voice.increments[oscillator];

    pitch.* = if (@abs(gap) < pitch_snap) target else pitch.* + gap * frame.glide;

    if (increment.pitch != pitch.*) {
        increment.* = .{ .pitch = pitch.*, .value = increment_of(@floatCast(pitch.*)) };
    }

    const point: Point = .{
        .increment = increment.value,
        .phase = phase.*,
        .width = frame.width.at(voice.share),
    };

    const result = frame.wave_at(oscillator, point, voice.share);

    phase.* += point.increment;

    if (phase.* >= 1) phase.* -= 1;

    assert(phase.* >= 0);
    assert(phase.* < 1);

    return result;
}

fn increment_of(pitch: f32) f32 {
    assert(std.math.isFinite(pitch));
    assert(pitch >= pitch_min - 1e-3);

    const bounded: f32 = std.math.clamp(pitch, pitch_min, pitch_max);
    const frequency_hz: f32 = reference_hz * @exp2((bounded - reference_note) / 12.0);
    const result: f32 = frequency_hz / @as(f32, sample_rate);

    assert(result > 0);
    assert(result < 0.5);

    return result;
}

fn wave_of(wave: Wave, point: Point) f32 {
    assert(point.phase >= 0);
    assert(point.phase < 1);

    const result = switch (wave) {
        .saw => 2 * point.phase - 1 - blep(point),
        .pulse => pulse_of(point),
    };

    assert(@abs(result) <= wave_max);

    return result;
}

fn pulse_of(point: Point) f32 {
    assert(point.width >= width_min);
    assert(point.width <= width_max);

    const naive: f32 = if (point.phase < point.width) 1 else -1;
    const unwrapped = point.phase + 1 - point.width;
    const wrapped = unwrapped - @floor(unwrapped);
    const fall: Point = .{ .increment = point.increment, .phase = wrapped, .width = point.width };
    const result = naive + blep(point) - blep(fall) - (2 * point.width - 1);

    assert(@abs(result) <= wave_max);

    return result;
}

fn blep(point: Point) f32 {
    assert(point.increment > 0);
    assert(point.increment < 0.5);
    assert(point.phase >= 0);
    assert(point.phase < 1);

    const increment = point.increment;

    if (point.phase < increment) {
        const remaining: f32 = 1 - point.phase / increment;
        const rising = -remaining * remaining;

        assert(rising <= 0);

        return rising;
    }

    if (point.phase > 1 - increment) {
        const before: f32 = point.phase - 1;
        const reached: f32 = before / increment + 1;
        const falling = reached * reached;

        assert(falling >= 0);

        return falling;
    }

    return 0;
}

fn approach(amplitude: f32, sounding: bool) f32 {
    assert(amplitude >= 0);
    assert(amplitude <= 1);

    const result = if (sounding) @min(1, amplitude + fade_step) else @max(0, amplitude - fade_step);

    assert(result >= 0);
    assert(result <= 1);

    return result;
}

fn normalize(mix: Ramp, mixdown: *const Mixdown, output: *[frame_samples]f32) void {
    assert(mix.start >= 0);
    assert(mix.end >= 0);

    for (output, mixdown.samples, mixdown.power, 0..) |*sample, summed, power, index| {
        const level: f32 = mix.at(share_of(@intCast(index)));
        const pair: f32 = 1.0 / @sqrt(1 + level * level);
        const voices: f32 = 1.0 / @sqrt(@max(1, power));

        sample.* = summed * pair * voices;
    }
}

fn share_of(index: u32) f32 {
    assert(index < frame_samples);

    const position: f32 = @floatFromInt(index + 1);
    const result = position / @as(f32, frame_samples);

    assert(result > 0);
    assert(result <= 1);

    return result;
}

const testing = std.testing;

const c_major = scale.mask_of(.major, .c_natural);
const note_c4_hz: f32 = 261.62558;
const note_e4_hz: f32 = 329.62756;

fn render(synth: *Synth, settings: *const Settings, notes: *const Notes, output: []f32) void {
    assert(output.len % frame_samples == 0);
    assert(output.len > 0);

    var index: usize = 0;

    while (index < output.len) : (index += frame_samples) {
        synth.process(settings, notes, output[index..][0..frame_samples]);
    }
}

fn amplitude_at(samples: []const f32, frequency_hz: f64) f64 {
    assert(samples.len > 0);
    assert(frequency_hz > 0);

    const rate: f64 = @floatFromInt(sample_rate);
    const coefficient = 2 * @cos(std.math.tau * frequency_hz / rate);
    var previous: f64 = 0;
    var earlier: f64 = 0;

    for (samples) |sample| {
        const current = sample + coefficient * previous - earlier;

        earlier = previous;
        previous = current;
    }

    const power = previous * previous + earlier * earlier - coefficient * previous * earlier;
    const count: f64 = @floatFromInt(samples.len);
    const result = 2 * @sqrt(@max(power, 0)) / count;

    assert(result >= 0);

    return result;
}

fn crossings_of(samples: []const f32, positions: []f64) usize {
    assert(samples.len >= 2);
    assert(positions.len > 0);

    var count: usize = 0;

    for (samples[1..], 1..) |sample, index| {
        const before: f32 = samples[index - 1];

        if (before >= 0) continue;
        if (sample < 0) continue;
        if (count == positions.len) break;

        const whole: f64 = @floatFromInt(index - 1);

        positions[count] = whole + before / (before - sample);
        count += 1;
    }

    assert(count <= positions.len);

    return count;
}

fn frequency_of(samples: []const f32) f64 {
    assert(samples.len >= 2);
    assert(samples.len <= 48 * frame_samples);

    var positions: [4096]f64 = undefined;
    const count = crossings_of(samples, &positions);

    assert(count >= 2);

    const periods: f64 = @floatFromInt(count - 1);
    const rate: f64 = @floatFromInt(sample_rate);
    const result = rate * periods / (positions[count - 1] - positions[0]);

    assert(result > 0);

    return result;
}

fn rms_of(samples: []const f32) f64 {
    assert(samples.len > 0);

    var total: f64 = 0;

    for (samples) |sample| total += sample * sample;

    const count: f64 = @floatFromInt(samples.len);
    const result = @sqrt(total / count);

    assert(result >= 0);

    return result;
}

fn notes_of(frequency_hz: f32) Notes {
    assert(frequency_hz >= 0);

    var result: Notes = .{ .frequencies = @splat(0), .voiced = true };

    result.frequencies[0] = frequency_hz;

    return result;
}

test "a saw sits on its note and its harmonics fall away as one over n" {
    const synth = try testing.allocator.create(Synth);
    defer testing.allocator.destroy(synth);

    const samples = try testing.allocator.alloc(f32, 100 * frame_samples);
    defer testing.allocator.free(samples);

    synth.init();
    render(synth, &Settings.default, &notes_of(250), samples);

    const window = samples[2 * frame_samples ..][0..46080];
    const fundamental: f64 = amplitude_at(window, 250);
    const below = amplitude_at(window, 249.5);
    const above = amplitude_at(window, 250.5);

    try testing.expectApproxEqRel(2.0 / std.math.pi, fundamental, 0.01);
    try testing.expectApproxEqRel(below, above, 0.01);
    try testing.expect(below < 0.7 * fundamental);

    for (2..9) |harmonic| {
        const order: f64 = @floatFromInt(harmonic);
        const ratio: f64 = amplitude_at(window, 250 * order) / fundamental;

        try testing.expectApproxEqRel(1 / order, ratio, 0.03);
    }
}

test "a pulse at half width carries no even harmonics" {
    const synth = try testing.allocator.create(Synth);
    defer testing.allocator.destroy(synth);

    const samples = try testing.allocator.alloc(f32, 102 * frame_samples);
    defer testing.allocator.free(samples);

    var settings = Settings.default;

    settings.waves = .{ .pulse, .pulse };
    synth.init();
    render(synth, &settings, &notes_of(220), samples);

    const window = samples[2 * frame_samples ..][0 .. 100 * frame_samples];
    const fundamental: f64 = amplitude_at(window, 220);

    try testing.expectApproxEqRel(4.0 / std.math.pi, fundamental, 0.01);

    for (1..6) |order| {
        const even: f64 = @floatFromInt(2 * order);
        const odd: f64 = @floatFromInt(2 * order + 1);

        try testing.expect(amplitude_at(window, 220 * even) < 1e-3 * fundamental);
        const ratio: f64 = amplitude_at(window, 220 * odd) / fundamental;

        try testing.expectApproxEqRel(1.0 / odd, ratio, 0.03);
    }
}

test "an octave of one doubles the frequency" {
    const synth = try testing.allocator.create(Synth);
    defer testing.allocator.destroy(synth);

    var samples: [20 * frame_samples]f32 = undefined;
    var settings = Settings.default;

    synth.init();
    render(synth, &settings, &notes_of(220), &samples);

    const plain = frequency_of(samples[frame_samples..]);

    settings.octaves = .{ 1, 0 };
    render(synth, &settings, &notes_of(220), &samples);

    const raised = frequency_of(samples[frame_samples..]);

    try testing.expectApproxEqRel(@as(f64, 220), plain, 1e-4);
    try testing.expectApproxEqRel(@as(f64, 440), raised, 1e-4);
}

test "two steps up C major from C4 land on E4 and keep the singer's detune" {
    const synth = try testing.allocator.create(Synth);
    defer testing.allocator.destroy(synth);

    var samples: [20 * frame_samples]f32 = undefined;
    var settings = Settings.default;

    settings.intervals = .{ 2, 0 };
    settings.mask = c_major;
    synth.init();
    render(synth, &settings, &notes_of(note_c4_hz), &samples);

    try testing.expectApproxEqRel(@as(f64, note_e4_hz), frequency_of(&samples), 3e-4);

    const sharp: f32 = @exp2(@as(f32, 0.3) / 12);

    render(synth, &settings, &notes_of(note_c4_hz * sharp), &samples);

    const measured = frequency_of(samples[frame_samples..]);

    try testing.expectApproxEqRel(@as(f64, note_e4_hz * sharp), measured, 3e-4);
}

test "a glide covers 63 percent of a step in one time constant" {
    const synth = try testing.allocator.create(Synth);
    defer testing.allocator.destroy(synth);

    const samples = try testing.allocator.alloc(f32, 40 * frame_samples);
    defer testing.allocator.free(samples);

    var settings = Settings.default;

    settings.glide_ms = 100;
    synth.init();
    render(synth, &settings, &notes_of(220), samples[0 .. 10 * frame_samples]);
    render(synth, &settings, &notes_of(440), samples[10 * frame_samples ..]);

    const step_start: f64 = 10 * frame_samples + @divExact(frame_samples, 2);
    const constant: f64 = @as(f64, settings.glide_ms) * @as(f64, sample_rate) / 1000;
    const wanted = step_start + constant;

    var positions: [1024]f64 = undefined;
    const count = crossings_of(samples, &positions);
    var best: usize = 1;

    for (2..count) |index| {
        const middle: f64 = (positions[index] + positions[index - 1]) / 2.0;
        const best_middle: f64 = (positions[best] + positions[best - 1]) / 2.0;

        if (@abs(middle - wanted) < @abs(best_middle - wanted)) best = index;
    }

    const middle: f64 = (positions[best] + positions[best - 1]) / 2.0;
    const rate: f64 = @floatFromInt(sample_rate);
    const frequency: f64 = rate / (positions[best] - positions[best - 1]);
    const share: f64 = @log2(frequency / 220.0);
    const expected = 1 - @exp(-(middle - step_start) / constant);

    try testing.expect(@abs(middle - wanted) < 200);
    try testing.expectApproxEqAbs(expected, share, 0.01);
    try testing.expectApproxEqAbs(@as(f64, 1 - @exp(-1.0)), share, 0.03);
}

test "empty notes give silence, voiced or not" {
    const synth = try testing.allocator.create(Synth);
    defer testing.allocator.destroy(synth);

    var samples: [4 * frame_samples]f32 = undefined;
    var notes = notes_of(0);

    synth.init();
    render(synth, &Settings.default, &notes, &samples);

    for (samples) |sample| try testing.expectEqual(@as(f32, 0), sample);

    notes.voiced = false;
    render(synth, &Settings.default, &notes, &samples);

    for (samples) |sample| try testing.expectEqual(@as(f32, 0), sample);
}

test "one note and five notes have about the same level" {
    const synth = try testing.allocator.create(Synth);
    defer testing.allocator.destroy(synth);

    const samples = try testing.allocator.alloc(f32, 60 * frame_samples);
    defer testing.allocator.free(samples);

    var settings = Settings.default;

    settings.detune_cents = 12;
    settings.mix = 0.7;
    settings.waves = .{ .saw, .pulse };
    synth.init();
    render(synth, &settings, &notes_of(note_c4_hz), samples);

    const single: f64 = rms_of(samples[10 * frame_samples ..]);

    const chord: Notes = .{
        .frequencies = .{ note_c4_hz, note_e4_hz, 392.0, 493.88, 587.33 },
        .voiced = true,
    };

    synth.init();
    render(synth, &settings, &chord, samples);

    const many: f64 = rms_of(samples[10 * frame_samples ..]);

    const ratio: f64 = many / single;

    try testing.expect(@abs(20 * @log10(ratio)) < 1.5);
}

test "an emptied slot fades out in a few milliseconds and an unvoiced frame holds the pitch" {
    const synth = try testing.allocator.create(Synth);
    defer testing.allocator.destroy(synth);

    var samples: [20 * frame_samples]f32 = undefined;

    synth.init();
    render(synth, &Settings.default, &notes_of(330), &samples);

    var held = notes_of(0);

    held.voiced = false;
    render(synth, &Settings.default, &held, &samples);

    try testing.expectApproxEqRel(@as(f64, 330), frequency_of(&samples), 1e-4);
    try testing.expect(rms_of(samples[19 * frame_samples ..]) > 0.5);

    var faded: [frame_samples]f32 = undefined;

    synth.process(&Settings.default, &notes_of(0), &faded);

    const fade_samples: usize = @intFromFloat(@ceil(fade_ms * @as(f32, sample_rate) / 1000));

    try testing.expect(rms_of(faded[0..@divExact(fade_samples, 2)]) > 0.3);

    for (faded[fade_samples..]) |sample| try testing.expectEqual(@as(f32, 0), sample);
}

test "detune splits the two oscillators by the cents asked" {
    const synth = try testing.allocator.create(Synth);
    defer testing.allocator.destroy(synth);

    const samples = try testing.allocator.alloc(f32, 102 * frame_samples);
    defer testing.allocator.free(samples);

    var settings = Settings.default;

    settings.detune_cents = 100;
    settings.mix = 1;
    synth.init();
    render(synth, &settings, &notes_of(440), samples);

    const window = samples[2 * frame_samples ..];
    const lower = amplitude_at(window, 440 * std.math.exp2(-50.0 / 1200.0));
    const upper = amplitude_at(window, 440 * std.math.exp2(50.0 / 1200.0));
    const centre = amplitude_at(window, 440);
    const expected: f64 = 2.0 / (std.math.pi * std.math.sqrt2);

    try testing.expectApproxEqRel(expected, lower, 0.03);
    try testing.expectApproxEqRel(expected, upper, 0.03);
    try testing.expect(centre < 0.1 * expected);
}
