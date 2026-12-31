const std = @import("std");

const Biquad = @import("biquad.zig");
const History = @import("history.zig");

const assert = std.debug.assert;

const Detector = @This();

decimators: [2]Biquad,
lowpass: [lowpass_capacity]f32,
lowpass_written: u64,
scratch: Scratch,

pub const Input = enum(u3) {
    soprano,
    alto_tenor,
    low_male,
    instrument,
    bass_instrument,
    auto,
};

pub const Estimate = struct {
    aperiodicity: f32,
    period: f32,
    voiced: bool,

    pub const silent: Estimate = .{ .aperiodicity = 1, .period = 0, .voiced = false };
};

pub const Range = struct {
    frequency_max: f32,
    frequency_min: f32,
};

pub const Options = struct {
    input: Input,
    tracking_percent: u7,
};

const Scratch = struct {
    differences: [lag_limit + 1]f32,
    normalized: [lag_limit + 1]f32,
    window: [window_limit]f32,
};

const Lags = struct {
    maximum: u32,
    minimum: u32,
};

const Refinement = struct {
    end: u64,
    guess: f32,
    width: u32,
};

const Dip = struct {
    below: bool,
    lag: u32,
};

const Pair = struct {
    left: []const f32,
    right: []const f32,
};

pub const frame_samples: u32 = 480;
pub const sample_rate: u32 = 48000;
pub const tracking_percent_max: u7 = 100;
const decimated_rate: u32 = 24000;
const lowpass_capacity: u32 = 2048;
const lowpass_mask: u64 = lowpass_capacity - 1;
const refine_radius: u32 = 2;
const silence_rms: f32 = 0.0018;
const threshold_relaxed: f32 = 0.27;
const threshold_span: f32 = 0.24;
const lanes: u32 = 8;
const octave_floor: f32 = 0.02;
const octave_radius: u32 = 2;
const octave_share: f32 = 0.25;

const ranges = std.EnumArray(Input, Range).init(.{
    .soprano = .{ .frequency_max = 1400, .frequency_min = 130 },
    .alto_tenor = .{ .frequency_max = 1000, .frequency_min = 90 },
    .low_male = .{ .frequency_max = 600, .frequency_min = 60 },
    .instrument = .{ .frequency_max = 1800, .frequency_min = 55 },
    .bass_instrument = .{ .frequency_max = 420, .frequency_min = 38 },
    .auto = .{ .frequency_max = 1800, .frequency_min = 38 },
});

const lag_limit: u32 = limit: {
    var result: u32 = 0;

    for (std.enums.values(Input)) |input| result = @max(result, lags_of(input).maximum);

    break :limit result;
};

const window_limit: u32 = 2 * lag_limit + 1;

comptime {
    assert(Biquad.sample_rate == sample_rate);
    assert(sample_rate == 2 * decimated_rate);
    assert(frame_samples % 2 == 0);
    assert(std.math.isPowerOfTwo(lowpass_capacity));
    assert(window_limit < lowpass_capacity);
    assert(2 * (2 * lag_limit + refine_radius + 1) < History.capacity);
    assert(threshold_span < threshold_relaxed);

    for (std.enums.values(Input)) |input| {
        const range = ranges.get(input);

        assert(range.frequency_min < range.frequency_max);
        assert(lags_of(input).minimum >= 2 * refine_radius);
    }
}

pub fn range_of(input: Input) Range {
    const result = ranges.get(input);

    assert(result.frequency_min > 0);
    assert(result.frequency_max < @as(f32, @floatFromInt(decimated_rate)) / 4);

    return result;
}

pub fn period_max_of(input: Input) u32 {
    const result = 2 * lags_of(input).maximum;

    assert(result > 0);
    assert(result <= 2 * lag_limit);

    return result;
}

fn lags_of(input: Input) Lags {
    const range = ranges.get(input);
    const rate: f32 = @floatFromInt(decimated_rate);

    const result: Lags = .{
        .maximum = @intFromFloat(@ceil(rate / range.frequency_min)),
        .minimum = @intFromFloat(@floor(rate / range.frequency_max)),
    };

    assert(result.minimum > 0);
    assert(result.minimum < result.maximum);

    return result;
}

pub fn init(detector: *Detector) void {
    assert(lowpass_capacity > window_limit);
    assert(decimated_rate * 2 == sample_rate);

    const cutoff: f32 = 5000;

    detector.decimators = .{
        Biquad.design(.{
            .frequency = cutoff,
            .kind = .low_pass,
            .quality = 0.5412,
        }),
        Biquad.design(.{
            .frequency = cutoff,
            .kind = .low_pass,
            .quality = 1.3066,
        }),
    };

    detector.lowpass = @splat(0);
    detector.lowpass_written = lowpass_capacity;

    assert(detector.decimators[0].residue() == 0);
}

pub fn push(detector: *Detector, frame: *const [frame_samples]f32) void {
    assert(frame.len == frame_samples);
    assert(detector.lowpass_written >= lowpass_capacity);

    const before = detector.lowpass_written;

    for (frame, 0..) |sample, index| {
        const filtered = detector.decimators[1].process(detector.decimators[0].process(sample));

        if (index % 2 == 0) continue;

        detector.lowpass[detector.lowpass_written & lowpass_mask] = filtered;
        detector.lowpass_written += 1;
    }

    for (&detector.decimators) |*decimator| decimator.flush();

    assert(detector.lowpass_written == before + @divExact(frame_samples, 2));
}

pub fn estimate(detector: *Detector, history: *const History, options: Options) Estimate {
    assert(options.tracking_percent <= tracking_percent_max);
    assert(history.written >= History.start);

    const lags = lags_of(options.input);
    const width = lags.maximum;
    const count = width + lags.maximum + 1;
    const window = detector.scratch.window[0..count];
    const first = detector.lowpass_written - count;

    for (window, 0..) |*sample, index| sample.* = detector.lowpass[(first + index) & lowpass_mask];

    if (rms_of(window) < silence_rms) return .silent;

    detector.differences_compute(window, lags);

    const normalized = detector.scratch.normalized[0 .. lags.maximum + 1];
    const tracking: f32 = @floatFromInt(options.tracking_percent);
    const threshold = threshold_relaxed - threshold_span * tracking / 100;
    const dip = dip_find(normalized, lags, threshold);
    const found = detector.octave_check(dip, lags);
    const coarse = @as(f32, @floatFromInt(found.lag)) + parabola(normalized, found.lag, lags);

    const period = refine(history, .{
        .end = history.written,
        .guess = 2 * coarse,
        .width = 2 * width,
    });

    const result: Estimate = .{
        .aperiodicity = normalized[found.lag],
        .period = period,
        .voiced = found.below,
    };

    assert(result.period > 0);
    assert(result.aperiodicity >= 0);

    return result;
}

fn differences_compute(detector: *Detector, window: []const f32, lags: Lags) void {
    assert(window.len == 2 * lags.maximum + 1);
    assert(lags.maximum <= lag_limit);

    const lag_maximum = lags.maximum;
    const width = lags.maximum;
    const differences = detector.scratch.differences[0 .. lag_maximum + 1];
    const normalized = detector.scratch.normalized[0 .. lag_maximum + 1];
    const base = window[0..width];
    const energy_base = dot(&.{ .left = base, .right = base });
    var energy_shifted = energy_base;
    var running: f32 = 0;

    differences[0] = 0;
    normalized[0] = 1;

    for (1..lag_maximum + 1) |lag| {
        const leaving = window[lag - 1];
        const entering = window[lag + width - 1];

        energy_shifted = @max(0, energy_shifted - leaving * leaving + entering * entering);

        const shifted = window[lag..][0..width];
        const product = dot(&.{ .left = base, .right = shifted });
        const difference = @max(0, energy_base + energy_shifted - 2 * product);

        differences[lag] = difference;
        running += difference;

        const lag_float: f32 = @floatFromInt(lag);

        normalized[lag] = if (running > 0) difference * lag_float / running else 1;
    }

    assert(normalized[0] == 1);
    assert(running >= 0);
}

fn dip_find(normalized: []const f32, lags: Lags, threshold: f32) Dip {
    assert(normalized.len == lags.maximum + 1);
    assert(threshold > 0);

    var lag = lags.minimum;

    while (lag < lags.maximum) : (lag += 1) {
        if (normalized[lag] >= threshold) continue;

        while (lag + 1 < lags.maximum) : (lag += 1) {
            if (normalized[lag + 1] >= normalized[lag]) break;
        }

        return .{ .below = true, .lag = lag };
    }

    var best = lags.minimum;

    for (lags.minimum..lags.maximum) |candidate| {
        if (normalized[candidate] < normalized[best]) best = @intCast(candidate);
    }

    assert(best >= lags.minimum);
    assert(best < lags.maximum);

    return .{ .below = false, .lag = best };
}

fn octave_check(detector: *const Detector, dip: Dip, lags: Lags) Dip {
    assert(dip.lag >= lags.minimum);
    assert(dip.lag < lags.maximum);

    if (!dip.below) return dip;
    if (2 * dip.lag + octave_radius >= lags.maximum) return dip;
    if (detector.scratch.normalized[dip.lag] < octave_floor) return dip;

    const differences = detector.scratch.differences[0 .. lags.maximum + 1];
    var lower = 2 * dip.lag;

    for (2 * dip.lag - octave_radius..2 * dip.lag + octave_radius + 1) |candidate| {
        if (differences[candidate] < differences[lower]) lower = @intCast(candidate);
    }

    if (differences[lower] >= octave_share * differences[dip.lag]) return dip;

    const result: Dip = .{ .below = true, .lag = lower };

    assert(result.lag > dip.lag);

    return result;
}

fn parabola(values: []const f32, lag: u32, lags: Lags) f32 {
    assert(lag >= lags.minimum);
    assert(lag + 1 < values.len);

    return vertex_of(.{ values[lag - 1], values[lag], values[lag + 1] });
}

fn refine(history: *const History, refinement: Refinement) f32 {
    assert(refinement.guess > 2 * refine_radius);
    assert(refinement.width > 0);

    const center: u32 = @intFromFloat(@round(refinement.guess));
    const lag_first = center - refine_radius;
    const reach = center + refine_radius;
    const start = refinement.end - refinement.width - reach;
    var scores: [2 * refine_radius + 1]f32 = undefined;

    for (&scores, 0..) |*score, offset| {
        const lag: u64 = lag_first + offset;
        var total: f32 = 0;

        for (0..refinement.width) |index| {
            const position = start + index;
            const difference = history.at(position) - history.at(position + lag);

            total += difference * difference;
        }

        score.* = total;
    }

    var best: u32 = 0;

    for (scores, 0..) |score, index| {
        if (score < scores[best]) best = @intCast(index);
    }

    const lag_best: f32 = @floatFromInt(lag_first + best);
    const inner = best > 0 and best + 1 < scores.len;
    const neighbours: [3]f32 = if (inner) scores[best - 1 ..][0..3].* else @splat(0);
    const offset = if (inner) vertex_of(neighbours) else 0;
    const result = lag_best + offset;

    assert(result > 0);
    assert(@abs(result - refinement.guess) <= @as(f32, @floatFromInt(refine_radius)) + 1);

    return result;
}

fn vertex_of(values: [3]f32) f32 {
    assert(std.math.isFinite(values[0]));
    assert(std.math.isFinite(values[1]));
    assert(std.math.isFinite(values[2]));

    const before = values[0];
    const center = values[1];
    const after = values[2];

    if (center > before) return 0;
    if (center > after) return 0;

    const curvature: f32 = before - 2 * center + after;

    if (curvature <= 0) return 0;

    const slope: f32 = 0.5 * (before - after);
    const result = std.math.clamp(slope / curvature, -0.5, 0.5);

    assert(@abs(result) <= 0.5);

    return result;
}

fn dot(pair: *const Pair) f32 {
    assert(pair.left.len == pair.right.len);
    assert(pair.left.len <= window_limit);

    const left = pair.left;
    const right = pair.right;

    const Lane = @Vector(lanes, f32);
    var sum: Lane = @splat(0);
    var index: usize = 0;

    while (index + lanes <= left.len) : (index += lanes) {
        const first: Lane = left[index..][0..lanes].*;
        const second: Lane = right[index..][0..lanes].*;

        sum += first * second;
    }

    var result: f32 = @reduce(.Add, sum);

    while (index < left.len) : (index += 1) result += left[index] * right[index];

    assert(std.math.isFinite(result));

    return result;
}

fn rms_of(samples: []const f32) f32 {
    assert(samples.len > 0);
    assert(samples.len <= window_limit);

    const total = dot(&.{ .left = samples, .right = samples });
    const count: f32 = @floatFromInt(samples.len);
    const result = @sqrt(total / count);

    assert(result >= 0);

    return result;
}

const testing = std.testing;
const Singer = @import("testing/singer.zig");

const Fixture = struct {
    detector: Detector,
    history: History,
    singer: Singer,

    fn init(fixture: *Fixture) void {
        fixture.detector.init();
        fixture.history.init();
        fixture.singer.init(0x2545f491);
    }

    fn feed(fixture: *Fixture, phrase: Singer.Phrase, frames: u32, options: Options) Estimate {
        assert(phrase.frequency_start > 0);
        assert(frames > 0);
        assert(options.tracking_percent <= tracking_percent_max);

        var result: Estimate = .silent;
        var frame: [frame_samples]f32 = undefined;

        for (0..frames) |_| {
            fixture.singer.sing(&phrase, &frame);
            fixture.history.append(&frame);
            fixture.detector.push(&frame);
            result = fixture.detector.estimate(&fixture.history, options);
        }

        return result;
    }
};

fn cents_between(found: Estimate, frequency: f32) f32 {
    assert(found.period > 0);
    assert(frequency > 0);

    const rate: f32 = @floatFromInt(sample_rate);
    const measured: f32 = rate / found.period;
    const result = 1200 * std.math.log2(measured / frequency);

    assert(std.math.isFinite(result));

    return result;
}

test "a pure tone is found within a cent across the alto and tenor range" {
    const fixture = try testing.allocator.create(Fixture);
    defer testing.allocator.destroy(fixture);

    const options: Options = .{ .input = .alto_tenor, .tracking_percent = 50 };

    for ([_]f32{ 98, 147, 220, 330, 440, 660, 880 }) |frequency| {
        fixture.init();

        const phrase: Singer.Phrase = .{
            .frequency_end = frequency,
            .frequency_start = frequency,
            .vowel = .pure,
        };

        const found = fixture.feed(phrase, 8, options);

        try testing.expect(found.voiced);
        try testing.expect(@abs(cents_between(found, frequency)) < 1);
    }
}

test "a sung vowel rich in harmonics is found without octave errors" {
    const fixture = try testing.allocator.create(Fixture);
    defer testing.allocator.destroy(fixture);

    const vowels = [_]Singer.Vowel{ .close_back, .close_front, .open_central };
    const options: Options = .{ .input = .alto_tenor, .tracking_percent = 50 };

    for ([_]f32{ 110, 165, 247, 392, 587 }) |frequency| {
        for (vowels) |vowel| {
            fixture.init();

            const phrase: Singer.Phrase = .{
                .frequency_end = frequency,
                .frequency_start = frequency,
                .vowel = vowel,
            };

            const found = fixture.feed(phrase, 8, options);

            try testing.expect(found.voiced);
            try testing.expect(@abs(cents_between(found, frequency)) < 2);
        }
    }
}

test "each input type covers its own range" {
    const fixture = try testing.allocator.create(Fixture);
    defer testing.allocator.destroy(fixture);

    const cases = [_]struct { input: Input, frequency: f32 }{
        .{ .input = .soprano, .frequency = 1200 },
        .{ .input = .low_male, .frequency = 65 },
        .{ .input = .instrument, .frequency = 1600 },
        .{ .input = .bass_instrument, .frequency = 41 },
        .{ .input = .auto, .frequency = 41 },
        .{ .input = .auto, .frequency = 1600 },
    };

    for (cases) |case| {
        fixture.init();

        const phrase: Singer.Phrase = .{
            .frequency_end = case.frequency,
            .frequency_start = case.frequency,
            .vowel = .open_central,
        };

        const options: Options = .{ .input = case.input, .tracking_percent = 50 };
        const found = fixture.feed(phrase, 12, options);

        try testing.expect(found.voiced);
        try testing.expect(@abs(cents_between(found, case.frequency)) < 3);
    }
}

test "a voice whose fundamental is weaker than its second harmonic is not heard an octave up" {
    const fixture = try testing.allocator.create(Fixture);
    defer testing.allocator.destroy(fixture);

    const options: Options = .{ .input = .alto_tenor, .tracking_percent = 50 };
    const frequency: f32 = 150;
    const step = std.math.tau * frequency / @as(f32, @floatFromInt(sample_rate));
    var frame: [frame_samples]f32 = undefined;
    var phase: f32 = 0;
    var found = Estimate.silent;

    fixture.init();

    for (0..10) |_| {
        for (&frame) |*sample| {
            sample.* = 0.03 * @sin(phase) + 0.5 * @sin(2 * phase) + 0.08 * @sin(3 * phase);
            phase = @mod(phase + step, std.math.tau);
        }

        fixture.history.append(&frame);
        fixture.detector.push(&frame);
        found = fixture.detector.estimate(&fixture.history, options);
    }

    try testing.expect(found.voiced);
    try testing.expect(@abs(cents_between(found, frequency)) < 2);
}

test "silence and noise are unvoiced" {
    const fixture = try testing.allocator.create(Fixture);
    defer testing.allocator.destroy(fixture);

    const options: Options = .{ .input = .alto_tenor, .tracking_percent = 50 };
    var frame: [frame_samples]f32 = @splat(0);

    fixture.init();

    for (0..6) |_| {
        fixture.history.append(&frame);
        fixture.detector.push(&frame);
    }

    try testing.expect(!fixture.detector.estimate(&fixture.history, options).voiced);

    for (0..6) |_| {
        fixture.singer.noise(0.2, &frame);
        fixture.history.append(&frame);
        fixture.detector.push(&frame);
    }

    try testing.expect(!fixture.detector.estimate(&fixture.history, options).voiced);
}

test "silence after a phrase settles the decimators to exact zero without a subnormal state" {
    const fixture = try testing.allocator.create(Fixture);
    defer testing.allocator.destroy(fixture);

    const options: Options = .{ .input = .alto_tenor, .tracking_percent = 50 };
    const phrase: Singer.Phrase = .{ .frequency_end = 220, .frequency_start = 220 };
    const silent: [frame_samples]f32 = @splat(0);

    fixture.init();

    try testing.expect(fixture.feed(phrase, 20, options).voiced);
    try testing.expect(fixture.detector.decimators[0].residue() > 0);

    for (0..400) |_| {
        fixture.detector.push(&silent);

        for (fixture.detector.decimators) |decimator| {
            const residue = decimator.residue();

            if (residue != 0) try testing.expect(std.math.isNormal(residue));
        }
    }

    for (fixture.detector.decimators) |decimator| {
        try testing.expectEqual(@as(f32, 0), decimator.residue());
    }
}

test "a choosier tracking setting rejects a breathy tone that a relaxed one accepts" {
    const fixture = try testing.allocator.create(Fixture);
    defer testing.allocator.destroy(fixture);

    const phrase: Singer.Phrase = .{
        .amplitude = 0.2,
        .breath = 0.12,
        .frequency_end = 196,
        .frequency_start = 196,
        .vowel = .open_central,
    };

    fixture.init();

    const relaxed = fixture.feed(phrase, 8, .{ .input = .alto_tenor, .tracking_percent = 0 });

    fixture.init();

    const choosy = fixture.feed(phrase, 8, .{ .input = .alto_tenor, .tracking_percent = 100 });

    try testing.expect(relaxed.voiced);
    try testing.expect(!choosy.voiced);
}

test "a glide is tracked as it moves" {
    const fixture = try testing.allocator.create(Fixture);
    defer testing.allocator.destroy(fixture);

    const options: Options = .{ .input = .alto_tenor, .tracking_percent = 50 };
    const frames: u32 = 100;
    const total: f64 = @floatFromInt(frames * frame_samples);

    const phrase: Singer.Phrase = .{
        .frequency_end = 330,
        .frequency_start = 220,
        .vowel = .open_central,
    };

    fixture.init();

    var frame: [frame_samples]f32 = undefined;
    var whole: [frames * frame_samples]f32 = undefined;

    fixture.singer.sing(&phrase, &whole);

    for (0..frames) |index| {
        @memcpy(&frame, whole[index * frame_samples ..][0..frame_samples]);
        fixture.history.append(&frame);
        fixture.detector.push(&frame);

        const found = fixture.detector.estimate(&fixture.history, options);

        if (index < 4) continue;

        const center: f64 = @floatFromInt((index + 1) * frame_samples - period_max_of(.alto_tenor));
        const truth = Singer.frequency_at(&phrase, center / total);

        try testing.expect(found.voiced);
        try testing.expect(@abs(cents_between(found, truth)) < 6);
    }
}
