const std = @import("std");

const Stereo = @import("stereo.zig");

const assert = std.debug.assert;

const Mutator = @This();

carrier_hz: f32,
joined: bool,
phase: f64,
pitch_hz: f32,
ratio: f32,
reversal: f32,
rings: [channels][ring_capacity]f32,
segment_end: u64,
segment_previous: u64,
segment_start: u64,
wet: f32,
written: u64,

pub const Settings = struct {
    alienize: bool,
    mix: f32,
    mutation: u32,
    segment_samples: u32,

    pub const neutral: Settings = .{
        .alienize = false,
        .mix = 1,
        .mutation = 0,
        .segment_samples = segment_samples_default,
    };

    pub fn active(settings: *const Settings) bool {
        assert(settings.mutation <= mutation_max);
        assert(settings.mix >= 0);
        assert(settings.mix <= 1);

        if (settings.alienize) return true;
        if (settings.mutation == 0) return false;

        return settings.mix > 0;
    }
};

const Fade = struct {
    end: f32,
    start: f32,
};

const Read = struct {
    fade: f32,
    incoming: u64,
    outgoing: u64,
};

const Sweep = struct {
    carrier_end_hz: f32,
    carrier_start_hz: f32,
    wet_end: f32,
    wet_start: f32,
};

pub const frame_samples: u32 = 480;
pub const frequency_hz_max: f32 = 8000;
pub const mutation_max: u32 = 24;
pub const sample_rate: u32 = 48000;
pub const segment_samples_max: u32 = 96000;
pub const segment_samples_min: u32 = 960;
const carrier_gain: f32 = std.math.sqrt2;
const channels: u32 = 2;
const crossfade_samples: u32 = 240;
const mutations_per_harmonic: u32 = 8;
const ring_capacity: u32 = 2 * (segment_samples_max + crossfade_samples);
const segment_samples_default: u32 = 9600;

comptime {
    assert(Stereo.frame_samples == frame_samples);
    assert(mutation_max == 3 * mutations_per_harmonic);
    assert(3 * frequency_hz_max <= @as(f32, @floatFromInt(sample_rate)) / 2);
    assert(4 * crossfade_samples <= segment_samples_min);
    assert(segment_samples_min > frame_samples);
    assert(segment_samples_default >= segment_samples_min);
    assert(segment_samples_default <= segment_samples_max);
}

pub fn init(mutator: *Mutator) void {
    mutator.carrier_hz = 0;
    mutator.joined = false;
    mutator.phase = 0;
    mutator.pitch_hz = 0;
    mutator.ratio = 1;
    mutator.reversal = 0;
    mutator.rings = @splat(@splat(0));
    mutator.segment_end = ring_capacity;
    mutator.segment_previous = ring_capacity;
    mutator.segment_start = ring_capacity;
    mutator.wet = 0;
    mutator.written = ring_capacity;

    assert(mutator.settled());
    assert(mutator.written >= 2 * segment_samples_max);
}

pub fn process(
    mutator: *Mutator,
    settings: *const Settings,
    frequency_hz: f32,
    stereo: *Stereo,
) void {
    assert(frequency_hz >= 0);
    assert(frequency_hz <= frequency_hz_max);
    assert(settings.segment_samples >= segment_samples_min);
    assert(settings.segment_samples <= segment_samples_max);

    if (frequency_hz > 0) mutator.pitch_hz = frequency_hz;
    if (settings.mutation > 0) mutator.ratio = ratio_of(settings.mutation);

    const carrier_hz = mutator.ratio * mutator.pitch_hz;
    const passing = mutator.settled() and !settings.active();

    if (passing) {
        mutator.record(stereo);
        mutator.carrier_hz = carrier_hz;

        return;
    }

    const gliding = mutator.wet > 0 and mutator.carrier_hz > 0;

    const sweep: Sweep = .{
        .carrier_end_hz = carrier_hz,
        .carrier_start_hz = if (gliding) mutator.carrier_hz else carrier_hz,
        .wet_end = if (settings.mutation > 0) settings.mix else 0,
        .wet_start = mutator.wet,
    };

    mutator.modulate(&sweep, stereo);
    mutator.carrier_hz = sweep.carrier_end_hz;
    mutator.wet = sweep.wet_end;
    mutator.alienize(settings, stereo);

    assert(stereo.finite());
}

fn ratio_of(mutation: u32) f32 {
    assert(mutation > 0);
    assert(mutation <= mutation_max);

    const numerator: f32 = @floatFromInt(mutation);
    const denominator: f32 = @floatFromInt(mutations_per_harmonic);
    const result = numerator / denominator;

    assert(result <= 3);

    return result;
}

fn settled(mutator: *const Mutator) bool {
    assert(mutator.wet >= 0);
    assert(mutator.reversal >= 0);

    if (mutator.wet > 0) return false;

    return mutator.reversal == 0;
}

fn record(mutator: *Mutator, stereo: *const Stereo) void {
    assert(stereo.finite());
    assert(mutator.written >= ring_capacity);

    for (stereo.left, stereo.right, 0..) |left, right, index| {
        const slot = (mutator.written + index) % ring_capacity;

        mutator.rings[0][slot] = left;
        mutator.rings[1][slot] = right;
    }

    mutator.written += frame_samples;
}

fn modulate(mutator: *Mutator, sweep: *const Sweep, stereo: *Stereo) void {
    assert(sweep.wet_start >= 0);
    assert(sweep.wet_end >= 0);
    assert(sweep.wet_end <= 1);
    assert(mutator.phase >= 0);
    assert(mutator.phase < 1);

    const silent = sweep.wet_start == 0 and sweep.wet_end == 0;
    if (silent) return;

    const count: f32 = @floatFromInt(frame_samples);
    const rate: f64 = @floatFromInt(sample_rate);
    const lerp = std.math.lerp;

    for (&stereo.left, &stereo.right, 0..) |*left, *right, index| {
        const share = @as(f32, @floatFromInt(index + 1)) / count;
        const carrier_hz = lerp(sweep.carrier_start_hz, sweep.carrier_end_hz, share);
        const wet = lerp(sweep.wet_start, sweep.wet_end, share);
        const turn = wet * std.math.pi / 2.0;
        const dry_gain = @cos(turn);
        const wet_gain = carrier_gain * @sin(turn);
        const carrier: f32 = @floatCast(@cos(std.math.tau * mutator.phase));
        const advanced: f64 = mutator.phase + @as(f64, carrier_hz) / rate;

        mutator.phase = advanced - @floor(advanced);
        left.* = dry_gain * left.* + wet_gain * (carrier * left.*);
        right.* = dry_gain * right.* + wet_gain * (carrier * right.*);
    }

    assert(mutator.phase >= 0);
    assert(mutator.phase < 1);
}

fn alienize(mutator: *Mutator, settings: *const Settings, stereo: *Stereo) void {
    assert(mutator.reversal >= 0);
    assert(mutator.reversal <= 1);

    const fade: Fade = .{
        .end = if (settings.alienize) 1 else 0,
        .start = mutator.reversal,
    };

    if (fade.start == 0) {
        if (fade.end == 0) {
            mutator.record(stereo);

            return;
        }

        mutator.segment_restart(settings.segment_samples);
    }

    var reads: [frame_samples]Read = undefined;

    mutator.schedule(settings.segment_samples, &reads);
    mutator.reverse(0, fade, &reads, &stereo.left);
    mutator.reverse(1, fade, &reads, &stereo.right);
    mutator.reversal = fade.end;
    mutator.written += frame_samples;

    assert(mutator.segment_end >= mutator.written);
}

fn segment_restart(mutator: *Mutator, segment_samples: u32) void {
    assert(segment_samples >= segment_samples_min);
    assert(mutator.reversal == 0);

    mutator.joined = false;
    mutator.segment_previous = mutator.written;
    mutator.segment_start = mutator.written;
    mutator.segment_end = mutator.written + segment_samples;
}

fn schedule(mutator: *Mutator, segment_samples: u32, reads: *[frame_samples]Read) void {
    assert(segment_samples >= segment_samples_min);
    assert(mutator.segment_end >= mutator.written);

    for (reads, 0..) |*read, index| {
        const time = mutator.written + index;

        if (time == mutator.segment_end) mutator.segment_advance(segment_samples);

        const offset = time - mutator.segment_start;
        const incoming = 2 * mutator.segment_start - 1 - time;
        const joining = mutator.joined and offset < crossfade_samples;

        read.* = .{
            .fade = if (joining) fade_of(offset) else 1,
            .incoming = incoming,
            .outgoing = if (joining) 2 * mutator.segment_previous - 1 - time else incoming,
        };

        assert(read.incoming < time);
        assert(read.outgoing + ring_capacity >= time);
    }
}

fn segment_advance(mutator: *Mutator, segment_samples: u32) void {
    assert(segment_samples >= segment_samples_min);
    assert(mutator.segment_end > mutator.segment_start);

    mutator.joined = true;
    mutator.segment_previous = mutator.segment_start;
    mutator.segment_start = mutator.segment_end;
    mutator.segment_end += segment_samples;
}

fn fade_of(offset: u64) f32 {
    assert(offset < crossfade_samples);

    const numerator: f32 = @floatFromInt(offset + 1);
    const denominator: f32 = @floatFromInt(crossfade_samples + 1);
    const result = numerator / denominator;

    assert(result > 0);
    assert(result < 1);

    return result;
}

fn reverse(
    mutator: *Mutator,
    channel: u32,
    fade: Fade,
    reads: *const [frame_samples]Read,
    samples: *[frame_samples]f32,
) void {
    assert(channel < channels);
    assert(fade.start + fade.end > 0);

    const ring = &mutator.rings[channel];
    const count: f32 = @floatFromInt(frame_samples);

    for (samples, reads, 0..) |*sample, read, index| {
        const time = mutator.written + index;
        const reversed = reversed_of(ring, &read);
        const share = @as(f32, @floatFromInt(index + 1)) / count;
        const amount = std.math.lerp(fade.start, fade.end, share);

        ring[time % ring_capacity] = sample.*;

        if (amount == 1) {
            sample.* = reversed;
        } else {
            const angle = 0.5 * std.math.pi * amount;

            sample.* = @cos(angle) * sample.* + @sin(angle) * reversed;
        }
    }
}

fn reversed_of(ring: *const [ring_capacity]f32, read: *const Read) f32 {
    assert(read.fade > 0);
    assert(read.fade <= 1);

    const incoming = ring[read.incoming % ring_capacity];

    assert(std.math.isFinite(incoming));

    if (read.fade == 1) return incoming;

    const outgoing = ring[read.outgoing % ring_capacity];
    const angle = 0.5 * std.math.pi * read.fade;
    const result = @cos(angle) * outgoing + @sin(angle) * incoming;

    assert(std.math.isFinite(result));

    return result;
}

const testing = std.testing;

const Spectrum = struct {
    first: f64,
    mean: f64,
    power: f64,
    second: f64,
    third: f64,
};

const Tone = struct {
    amplitude: f32,
    frequency_hz: f32,
};

fn tone_fill(stereo: *Stereo, tone: Tone, start: u64) void {
    assert(tone.frequency_hz > 0);
    assert(start % frame_samples == 0);

    const rate: f64 = @floatFromInt(sample_rate);
    const amplitude: f64 = tone.amplitude;
    const cycles: f64 = std.math.tau * @as(f64, tone.frequency_hz);

    for (&stereo.left, 0..) |*sample, index| {
        const time: f64 = @as(f64, @floatFromInt(start + index)) / rate;

        sample.* = @floatCast(amplitude * @cos(cycles * time));
    }

    stereo.right = stereo.left;
}

fn voice_fill(stereo: *Stereo, start: u64) void {
    assert(start % frame_samples == 0);
    assert(stereo.left.len == frame_samples);

    const rate: f64 = @floatFromInt(sample_rate);
    const fundamental: f64 = std.math.tau * 220;

    for (&stereo.left, 0..) |*sample, index| {
        const time: f64 = @as(f64, @floatFromInt(start + index)) / rate;
        var total: f64 = 0;

        for (1..9) |harmonic| {
            const order: f64 = @floatFromInt(harmonic);

            total += 0.3 / order * @cos(fundamental * order * time + order * order);
        }

        sample.* = @floatCast(total);
    }

    stereo.right = stereo.left;
}

fn noise_fill(stereo: *Stereo, random: std.Random) void {
    assert(stereo.left.len == frame_samples);
    assert(stereo.right.len == frame_samples);

    for (&stereo.left, &stereo.right) |*left, *right| {
        left.* = 0.1 * random.floatNorm(f32);
        right.* = 0.1 * random.floatNorm(f32);
    }
}

fn pair_at(frames: []const Stereo, time: u64) [channels]f32 {
    assert(frames.len > 0);
    assert(time < frames.len * frame_samples);

    const frame = &frames[@divFloor(time, frame_samples)];
    const index = time % frame_samples;

    return .{ frame.left[index], frame.right[index] };
}

fn segment_samples_at(round: u64) u32 {
    assert(round < 1000);

    const result: u32 = switch (round) {
        0...214 => segment_samples_min,
        215...299 => segment_samples_max,
        else => 2 * segment_samples_min,
    };

    assert(result >= segment_samples_min);
    assert(result <= segment_samples_max);

    return result;
}

fn spectrum_of(mutation: u32) !Spectrum {
    assert(mutation > 0);
    assert(mutation <= mutation_max);

    const mutator = try testing.allocator.create(Mutator);
    defer testing.allocator.destroy(mutator);

    mutator.init();

    const samples = try testing.allocator.alloc(f32, 20 * frame_samples);
    defer testing.allocator.free(samples);

    const tone: Tone = .{ .amplitude = 0.5, .frequency_hz = 300 };
    var settings = Settings.neutral;

    settings.mutation = mutation;

    for (0..30) |round| {
        var stereo: Stereo = undefined;

        tone_fill(&stereo, tone, round * frame_samples);
        mutator.process(&settings, tone.frequency_hz, &stereo);

        try testing.expectEqualSlices(f32, &stereo.left, &stereo.right);

        if (round < 10) continue;

        @memcpy(samples[(round - 10) * frame_samples ..][0..frame_samples], &stereo.left);
    }

    return .{
        .first = amplitude_at(samples, tone.frequency_hz),
        .mean = sample_mean(samples),
        .power = power_of(samples),
        .second = amplitude_at(samples, 2 * tone.frequency_hz),
        .third = amplitude_at(samples, 3 * tone.frequency_hz),
    };
}

fn amplitude_at(samples: []const f32, frequency_hz: f64) f64 {
    assert(samples.len > 0);
    assert(frequency_hz > 0);

    const rate: f64 = @floatFromInt(sample_rate);
    const count: f64 = @floatFromInt(samples.len);
    const coefficient: f64 = 2 * @cos(std.math.tau * frequency_hz / rate);
    var first: f64 = 0;
    var second: f64 = 0;

    for (samples) |sample| {
        const next = sample + coefficient * first - second;

        second = first;
        first = next;
    }

    const power: f64 = first * first + second * second - coefficient * first * second;
    const result: f64 = 2 * @sqrt(@max(power, 0)) / count;

    assert(result >= 0);

    return result;
}

fn sample_mean(samples: []const f32) f64 {
    assert(samples.len > 0);

    const count: f64 = @floatFromInt(samples.len);
    var total: f64 = 0;

    for (samples) |sample| total += sample;

    const result: f64 = total / count;

    assert(std.math.isFinite(result));

    return result;
}

fn power_of(samples: []const f32) f64 {
    assert(samples.len > 0);

    const count: f64 = @floatFromInt(samples.len);
    var total: f64 = 0;

    for (samples) |sample| total += @as(f64, sample) * sample;

    const result: f64 = total / count;

    assert(result >= 0);

    return result;
}

test "mutation 8 moves a tone to DC and twice its pitch, and 16 to its pitch and three times it" {
    const sideband: f64 = 0.5 * carrier_gain / 2.0;
    const unison = try spectrum_of(8);
    const unison_power: f64 = unison.mean * unison.mean + 0.5 * unison.second * unison.second;

    try testing.expectApproxEqAbs(unison.power, unison_power, 1e-4);
    try testing.expectApproxEqAbs(sideband, unison.second, 1e-3);
    try testing.expect(@abs(unison.mean) <= sideband + 1e-3);
    try testing.expect(unison.first < 1e-3);
    try testing.expect(unison.third < 1e-3);

    const octave = try spectrum_of(16);
    const octave_power: f64 = 0.5 * (octave.first * octave.first + octave.third * octave.third);

    try testing.expectApproxEqAbs(octave.power, octave_power, 1e-4);
    try testing.expectApproxEqAbs(sideband, octave.first, 1e-3);
    try testing.expectApproxEqAbs(sideband, octave.third, 1e-3);
    try testing.expect(@abs(octave.mean) < 1e-3);
    try testing.expect(octave.second < 1e-3);
}

test "the mix keeps the level of a mutated voice from dry to fully wet" {
    const mutator = try testing.allocator.create(Mutator);
    defer testing.allocator.destroy(mutator);

    for ([_]f32{ 0.25, 0.5, 0.75, 1 }) |mix| {
        var settings = Settings.neutral;
        var input_energy: f64 = 0;
        var output_energy: f64 = 0;

        settings.mutation = 7;
        settings.mix = mix;
        mutator.init();

        for (0..40) |round| {
            var stereo: Stereo = undefined;

            voice_fill(&stereo, round * frame_samples);

            const input_power = power_of(&stereo.left);

            mutator.process(&settings, 220, &stereo);

            if (round < 10) continue;

            input_energy += input_power;
            output_energy += power_of(&stereo.left);
        }

        const level = 10 * std.math.log10(output_energy / input_energy);

        errdefer std.debug.print("mix {d:.2}: {d:.3} dB\n", .{ mix, level });

        try testing.expect(@abs(level) < 0.5);
    }
}

test "neutral settings and a mix of 0 return the frame bit-identical" {
    const mutator = try testing.allocator.create(Mutator);
    defer testing.allocator.destroy(mutator);

    mutator.init();

    const tone: Tone = .{ .amplitude = 0.5, .frequency_hz = 220 };
    var mutated = Settings.neutral;

    mutated.mutation = 8;

    var dry = mutated;

    dry.mix = 0;

    for (0..30) |round| {
        const settings = if (round < 10) Settings.neutral else if (round < 20) mutated else dry;
        var stereo: Stereo = undefined;
        var input: Stereo = undefined;

        tone_fill(&stereo, tone, round * frame_samples);
        tone_fill(&input, tone, round * frame_samples);
        mutator.process(&settings, tone.frequency_hz, &stereo);

        const same = std.mem.eql(u8, std.mem.asBytes(&input), std.mem.asBytes(&stereo));
        const expected = round < 10 or round > 20;

        try testing.expectEqual(expected, same);
    }
}

test "the carrier keeps its phase through pitch changes and glides to each new pitch" {
    const mutator = try testing.allocator.create(Mutator);
    defer testing.allocator.destroy(mutator);

    mutator.init();

    const pitches = [_]f32{ 200, 200, 330, 330, 0, 0, 150, 450, 0, 300, 450, 450 };
    const rounds = pitches.len + 12;
    const carrier = try testing.allocator.alloc(f32, rounds * frame_samples);
    defer testing.allocator.free(carrier);

    var settings = Settings.neutral;

    settings.mutation = 8;

    for (0..rounds) |round| {
        var stereo: Stereo = .{ .left = @splat(1), .right = @splat(1) };
        const pitch = if (round < pitches.len) pitches[round] else 450;

        mutator.process(&settings, pitch, &stereo);
        @memcpy(carrier[round * frame_samples ..][0..frame_samples], &stereo.left);
    }

    const step_max: f32 = std.math.tau * 450.0 / @as(f32, @floatFromInt(sample_rate));

    for (frame_samples + 1..carrier.len - 1) |index| {
        const slope = carrier[index] - carrier[index - 1];
        const bend = carrier[index + 1] - 2 * carrier[index] + carrier[index - 1];

        try testing.expect(@abs(slope) <= carrier_gain * step_max + 1e-5);
        try testing.expect(@abs(bend) <= carrier_gain * step_max * step_max + 1e-4);
    }

    const settled_carrier = carrier[(rounds - 10) * frame_samples ..];
    const amplitude = amplitude_at(settled_carrier, 450);

    try testing.expectApproxEqAbs(@as(f64, carrier_gain), amplitude, 1e-3);
}

test "away from the joins, alienized output is the previous segment reversed, exactly" {
    const mutator = try testing.allocator.create(Mutator);
    defer testing.allocator.destroy(mutator);

    mutator.init();

    const rounds: u32 = 60;
    const start: u64 = 10 * frame_samples;
    const segment_samples: u64 = 2400;
    const inputs = try testing.allocator.alloc(Stereo, rounds);
    defer testing.allocator.free(inputs);

    const outputs = try testing.allocator.alloc(Stereo, rounds);
    defer testing.allocator.free(outputs);

    var prng = std.Random.DefaultPrng.init(41);
    var settings = Settings.neutral;

    settings.segment_samples = @intCast(segment_samples);

    for (inputs, outputs, 0..) |*input, *output, round| {
        settings.alienize = round >= 10;
        noise_fill(input, prng.random());
        output.* = input.*;
        mutator.process(&settings, 0, output);
    }

    var compared: u64 = 0;

    for (start + frame_samples..rounds * frame_samples) |time| {
        const segment = @divFloor(time - start, segment_samples);
        const offset = time - start - segment * segment_samples;
        const joining = segment > 0 and offset < crossfade_samples;

        if (joining) continue;

        const source = 2 * (start + segment * segment_samples) - 1 - time;
        const expected = pair_at(inputs, source);
        const actual = pair_at(outputs, time);

        try testing.expectEqualSlices(u8, std.mem.asBytes(&expected), std.mem.asBytes(&actual));

        compared += 1;
    }

    const span = rounds * frame_samples - start;
    const joins = @divFloor(span - 1, segment_samples);

    try testing.expect(joins >= 8);
    try testing.expectEqual(span - frame_samples - joins * crossfade_samples, compared);
}

test "a new segment length starts at the next boundary and the reversal stays exact" {
    const mutator = try testing.allocator.create(Mutator);
    defer testing.allocator.destroy(mutator);

    mutator.init();

    const rounds: u32 = 440;
    const start: u64 = 210 * frame_samples;
    const inputs = try testing.allocator.alloc(Stereo, rounds);
    defer testing.allocator.free(inputs);

    const outputs = try testing.allocator.alloc(Stereo, rounds);
    defer testing.allocator.free(outputs);

    var prng = std.Random.DefaultPrng.init(47);
    var settings = Settings.neutral;

    for (inputs, outputs, 0..) |*input, *output, round| {
        settings.alienize = round * frame_samples >= start;
        settings.segment_samples = segment_samples_at(round);
        noise_fill(input, prng.random());
        output.* = input.*;
        mutator.process(&settings, 0, output);
    }

    var boundary: u64 = start;
    var boundary_next: u64 = start + segment_samples_at(@divExact(start, frame_samples));
    var compared: u64 = 0;
    var joins: u64 = 0;
    var longest: u64 = 0;

    for (start + frame_samples..rounds * frame_samples) |time| {
        if (time == boundary_next) {
            longest = @max(longest, boundary_next - boundary);
            boundary = boundary_next;
            boundary_next += segment_samples_at(@divFloor(boundary, frame_samples));
            joins += 1;
        }

        const joining = joins > 0 and time - boundary < crossfade_samples;

        if (joining) continue;

        const expected = pair_at(inputs, 2 * boundary - 1 - time);
        const actual = pair_at(outputs, time);

        try testing.expectEqualSlices(u8, std.mem.asBytes(&expected), std.mem.asBytes(&actual));

        compared += 1;
    }

    const span = rounds * frame_samples - start;

    try testing.expectEqual(segment_samples_max, longest);
    try testing.expectEqual(span - frame_samples - joins * crossfade_samples, compared);
}

test "alienize keeps the level within a decibel" {
    const mutator = try testing.allocator.create(Mutator);
    defer testing.allocator.destroy(mutator);

    mutator.init();

    var prng = std.Random.DefaultPrng.init(43);
    var settings = Settings.neutral;
    var input_energy: f64 = 0;
    var output_energy: f64 = 0;

    settings.alienize = true;
    settings.segment_samples = 4800;

    for (0..200) |round| {
        var stereo: Stereo = undefined;

        noise_fill(&stereo, prng.random());

        const input_power = power_of(&stereo.left) + power_of(&stereo.right);

        mutator.process(&settings, 0, &stereo);

        if (round < 20) continue;

        input_energy += input_power;
        output_energy += power_of(&stereo.left) + power_of(&stereo.right);
    }

    const level = 10 * std.math.log10(output_energy / input_energy);

    try testing.expect(@abs(level) < 1);
}

test "the joins and switching alienize in and out do not click" {
    const mutator = try testing.allocator.create(Mutator);
    defer testing.allocator.destroy(mutator);

    mutator.init();

    const tone: Tone = .{ .amplitude = 0.5, .frequency_hz = 130 };
    var settings = Settings.neutral;
    var previous: f32 = tone.amplitude;
    var step_largest: f32 = 0;

    settings.segment_samples = segment_samples_min;

    for (0..80) |round| {
        var stereo: Stereo = undefined;

        settings.alienize = (round >= 4 and round < 40) or round >= 50;
        tone_fill(&stereo, tone, round * frame_samples);
        mutator.process(&settings, 0, &stereo);

        for (stereo.left) |sample| {
            step_largest = @max(step_largest, @abs(sample - previous));
            previous = sample;
        }
    }

    const rate: f32 = @floatFromInt(sample_rate);
    const step_tone: f32 = tone.amplitude * std.math.tau * tone.frequency_hz / rate;

    try testing.expect(step_largest < 3 * step_tone);
}
