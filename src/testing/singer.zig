const std = @import("std");

const assert = std.debug.assert;

const Singer = @This();

breath_state: u32,
phases: [harmonics_max]f64,
time: f64,

pub const Phrase = struct {
    amplitude: f32 = 0.3,
    breath: f32 = 0,
    frequency_end: f32,
    frequency_start: f32,
    vibrato_cents: f32 = 0,
    vibrato_rate: f32 = 5.5,
    vowel: Vowel = .open_central,
};

pub const Vowel = enum {
    close_back,
    close_front,
    open_central,
    pure,
};

const Formant = struct {
    bandwidth: f64,
    frequency: f64,
};

pub const sample_rate: u32 = 48000;
const harmonics_max: u32 = 256;
const harmonics_ceiling: f64 = 9000;

const formants = std.EnumArray(Vowel, [3]Formant).init(.{
    .open_central = .{
        .{ .bandwidth = 110, .frequency = 730 },
        .{ .bandwidth = 120, .frequency = 1090 },
        .{ .bandwidth = 160, .frequency = 2440 },
    },
    .close_front = .{
        .{ .bandwidth = 70, .frequency = 270 },
        .{ .bandwidth = 140, .frequency = 2290 },
        .{ .bandwidth = 200, .frequency = 3010 },
    },
    .close_back = .{
        .{ .bandwidth = 80, .frequency = 300 },
        .{ .bandwidth = 100, .frequency = 870 },
        .{ .bandwidth = 140, .frequency = 2240 },
    },
    .pure = .{
        .{ .bandwidth = 1, .frequency = 1 },
        .{ .bandwidth = 1, .frequency = 1 },
        .{ .bandwidth = 1, .frequency = 1 },
    },
});

pub fn init(singer: *Singer, seed: u32) void {
    assert(seed != 0);
    assert(harmonics_max > 0);

    singer.breath_state = seed;
    singer.phases = @splat(0);
    singer.time = 0;
}

pub fn sing(singer: *Singer, phrase: *const Phrase, output: []f32) void {
    assert(phrase.frequency_start > 0);
    assert(phrase.frequency_end > 0);
    assert(output.len > 0);

    const count: f64 = @floatFromInt(output.len);
    const rate: f64 = @floatFromInt(sample_rate);
    const depth: f64 = phrase.vibrato_cents / 1200.0;
    const speed: f64 = std.math.tau * @as(f64, phrase.vibrato_rate);

    for (output, 0..) |*sample, index| {
        const share: f64 = @as(f64, @floatFromInt(index)) / count;
        const base: f64 = frequency_at(phrase, share);
        const frequency = base * std.math.exp2(depth * @sin(speed * singer.time));
        const voiced = singer.voiced_sample(frequency, phrase.vowel);
        const breath = phrase.breath * singer.breath_sample();

        sample.* = phrase.amplitude * voiced + breath;
        singer.time += 1 / rate;
    }
}

pub fn frequency_at(phrase: *const Phrase, share: f64) f32 {
    assert(share >= 0);
    assert(share <= 1);
    assert(phrase.frequency_start > 0);

    const start: f64 = phrase.frequency_start;
    const end: f64 = phrase.frequency_end;
    const result: f32 = @floatCast(start * std.math.pow(f64, end / start, share));

    assert(result > 0);

    return result;
}

pub fn noise(singer: *Singer, amplitude: f32, output: []f32) void {
    assert(amplitude >= 0);
    assert(output.len > 0);

    const rate: f64 = @floatFromInt(sample_rate);

    for (output) |*sample| {
        sample.* = amplitude * singer.breath_sample();
        singer.time += 1 / rate;
    }
}

fn voiced_sample(singer: *Singer, frequency: f64, vowel: Vowel) f32 {
    assert(frequency > 0);
    assert(frequency < harmonics_ceiling);

    const rate: f64 = @floatFromInt(sample_rate);
    const step = std.math.tau * frequency / rate;

    if (vowel == .pure) {
        singer.phases[0] = @mod(singer.phases[0] + step, std.math.tau);

        assert(std.math.isFinite(singer.phases[0]));

        return @floatCast(@sin(singer.phases[0]));
    }

    var result: f64 = 0;
    var total: f64 = 0;

    for (&singer.phases, 1..) |*phase, harmonic| {
        const order: f64 = @floatFromInt(harmonic);
        const partial = frequency * order;

        if (partial >= harmonics_ceiling) break;

        phase.* = @mod(phase.* + step * order, std.math.tau);

        const weight = envelope(partial, vowel) / order;

        result += weight * @sin(phase.*);
        total += weight;
    }

    assert(total > 0);

    return @floatCast(result / total * 2);
}

fn envelope(frequency: f64, vowel: Vowel) f64 {
    assert(frequency > 0);
    assert(vowel != .pure);

    var result: f64 = 1;

    for (formants.get(vowel)) |formant| {
        const squared: f64 = formant.frequency * formant.frequency;
        const distance: f64 = squared - frequency * frequency;
        const damping: f64 = formant.bandwidth * frequency;
        const spread: f64 = @sqrt(distance * distance + damping * damping);

        result *= squared / spread;
    }

    assert(result > 0);

    return result;
}

fn breath_sample(singer: *Singer) f32 {
    assert(singer.breath_state != 0);

    var state = singer.breath_state;

    state ^= state << 13;
    state ^= state >> 17;
    state ^= state << 5;
    singer.breath_state = state;

    const unit: f32 = @floatFromInt(state >> 8);
    const result = unit / @as(f32, 1 << 24) * 2 - 1;

    assert(result >= -1);
    assert(result <= 1);

    return result;
}
