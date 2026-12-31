const std = @import("std");

const History = @import("history.zig");

const assert = std.debug.assert;

const Splicer = @This();

delays: [2]f64,
phases: [2]u32,

pub const Frame = struct {
    gain_end: f32,
    gain_start: f32,
    period: f32,
    ratio_end: f32,
    ratio_start: f32,
};

const Comparison = struct {
    candidate: *const [splice_length]f32,
    reference: *const [splice_length]f32,
};

const Lines = struct {
    anchor: f64,
    now: u64,
    search: u32,
};

const Step = struct {
    now: u64,
    ratio: f32,
    search: u32,
};

const Lanes = @Vector(lane_count, f32);

pub const delay_max: f64 = 4096;
pub const delay_min: f64 = 2;
pub const frame_samples: u32 = 480;
pub const grain_samples: u32 = 960;
pub const period_max: f32 = 1300;
pub const ratio_max: f32 = 2.05;
pub const ratio_min: f32 = 0.48;
const half_samples: u32 = @divExact(grain_samples, 2);
const lane_count: u32 = 32;
const span_capacity: u32 = splice_search_max + splice_length;
const splice_length: u32 = 192;
const splice_search_max: u32 = @intFromFloat(period_max);
const splice_search_unvoiced: u32 = 480;

const window = window: {
    @setEvalBranchQuota(20_000);

    var result: [grain_samples]f32 = undefined;

    for (&result, 0..) |*weight, index| {
        const position: f64 = @floatFromInt(index);
        const share: f64 = position / @as(f64, @floatFromInt(grain_samples));
        const sine = @sin(std.math.pi * share);

        weight.* = @floatCast(sine * sine);
    }

    break :window result;
};

comptime {
    const travel: f64 = @as(f64, @floatFromInt(grain_samples)) * (ratio_max - 1);
    const search: f64 = @floatFromInt(splice_search_max + splice_length);
    const reach: f64 = delay_min + travel + search;

    assert(reach < delay_max);
    assert(delay_max + frame_samples + 4 < History.capacity);
    assert(grain_samples % 2 == 0);
    assert(splice_length % lane_count == 0);
}

pub fn init(splicer: *Splicer) void {
    assert(half_samples * 2 == grain_samples);
    assert(window.len == grain_samples);

    splicer.delays = @splat(delay_min);
    splicer.phases = .{ 0, half_samples };

    assert(splicer.phases[1] < grain_samples);
}

pub fn render(
    splicer: *Splicer,
    history: *const History,
    frame: *const Frame,
    output: *[frame_samples]f32,
) void {
    assert(frame.ratio_start >= ratio_min);
    assert(frame.ratio_end <= ratio_max);
    assert(frame.period >= 0);
    assert(frame.period <= period_max);
    assert(history.written >= History.start + frame_samples);

    const first = history.written - frame_samples;
    const count: f32 = @floatFromInt(frame_samples);
    const search = search_of(frame.period);

    for (output, 0..) |*sample, offset| {
        const share = @as(f32, @floatFromInt(offset + 1)) / count;
        const ratio = frame.ratio_start + (frame.ratio_end - frame.ratio_start) * share;
        const gain = frame.gain_start + (frame.gain_end - frame.gain_start) * share;
        const step: Step = .{ .now = first + offset, .ratio = ratio, .search = search };

        sample.* = gain * splicer.sample_next(history, step);
    }

    for (splicer.delays) |delay| assert(delay >= delay_min);
}

fn search_of(period: f32) u32 {
    assert(period >= 0);
    assert(period <= period_max);

    if (period <= 0) return splice_search_unvoiced;

    const result: u32 = @max(2, @as(u32, @intFromFloat(@ceil(period))));

    assert(result <= splice_search_max);

    return result;
}

fn sample_next(splicer: *Splicer, history: *const History, step: Step) f32 {
    assert(step.ratio >= ratio_min);
    assert(step.ratio <= ratio_max);
    assert(step.now < history.written);

    const now = step.now;
    const ratio = step.ratio;
    const position: f64 = @floatFromInt(now);
    var result: f32 = 0;

    for (0..2) |tap| {
        const phase = splicer.phases[tap];
        const delay = splicer.delays[tap];

        result += window[phase] * history.interpolated(position - delay);
        splicer.delays[tap] = std.math.clamp(delay + 1 - ratio, delay_min, delay_max);

        if (phase + 1 < grain_samples) {
            splicer.phases[tap] = phase + 1;
        } else {
            const lines: Lines = .{
                .anchor = splicer.delays[1 - tap],
                .now = now,
                .search = step.search,
            };

            splicer.phases[tap] = 0;
            splicer.delays[tap] = splice(history, &lines, ratio);
        }
    }

    assert(std.math.isFinite(result));

    return result;
}

fn splice(history: *const History, lines: *const Lines, ratio: f32) f64 {
    assert(lines.anchor >= delay_min);
    assert(lines.search >= 2);
    assert(lines.search <= splice_search_max);
    assert(ratio > 0);

    const grain: f64 = @floatFromInt(grain_samples);
    const travel: f64 = grain * @max(0, ratio - 1);
    const base: f64 = @ceil(delay_min + travel);
    const now: f64 = @floatFromInt(lines.now);
    const reference_last: u64 = @intFromFloat(@round(now - lines.anchor));
    const offset_last: u32 = @divFloor(lines.search - 1, 2) * 2;
    const span_length = offset_last + splice_length;
    const span_first = lines.now - @as(u64, @intFromFloat(base)) - span_length + 1;
    var reference: [splice_length]f32 = undefined;
    var span: [span_capacity]f32 = undefined;

    history.read(reference_last + 1 - splice_length, &reference);
    history.read(span_first, span[0..span_length]);

    var best = base;
    var score_best = -std.math.inf(f32);

    for (0..@divExact(offset_last, 2) + 1) |candidate| {
        const offset: u32 = @intCast(candidate * 2);

        const score = score_of(.{
            .candidate = span[offset_last - offset ..][0..splice_length],
            .reference = &reference,
        });

        if (score > score_best) {
            score_best = score;
            best = base + @as(f64, @floatFromInt(offset));
        }
    }

    assert(best >= base);
    assert(best < delay_max);

    return best;
}

fn score_of(comparison: Comparison) f32 {
    assert(std.math.isFinite(comparison.reference[splice_length - 1]));
    assert(std.math.isFinite(comparison.candidate[splice_length - 1]));

    var products: Lanes = @splat(0);
    var energies: Lanes = @splat(0);

    for (0..@divExact(splice_length, lane_count)) |chunk| {
        const first = chunk * lane_count;
        const reference_lanes: Lanes = comparison.reference[first..][0..lane_count].*;
        const candidate_lanes: Lanes = comparison.candidate[first..][0..lane_count].*;

        products += reference_lanes * candidate_lanes;
        energies += candidate_lanes * candidate_lanes;
    }

    const energy = @reduce(.Add, energies);
    const result: f32 = @reduce(.Add, products) / @sqrt(energy + 1e-9);

    assert(energy >= 0);
    assert(!std.math.isNan(result));

    return result;
}

const testing = std.testing;
const Detector = @import("detector.zig");
const Singer = @import("testing/singer.zig");

const Rig = struct {
    history: History,
    singer: Singer,
    splicer: Splicer,

    fn init(rig: *Rig) void {
        assert(grain_samples > 0);
        assert(frame_samples > 0);

        rig.history.init();
        rig.singer.init(0x5a1ce);
        rig.splicer.init();
    }

    fn run(rig: *Rig, phrase: Singer.Phrase, ratio: f32, output: []f32) void {
        assert(output.len % frame_samples == 0);
        assert(ratio >= ratio_min);
        assert(phrase.frequency_start > 0);

        var index: usize = 0;
        const rate: f32 = 48000;

        const frame: Frame = .{
            .gain_end = 1,
            .gain_start = 1,
            .period = rate / phrase.frequency_start,
            .ratio_end = ratio,
            .ratio_start = ratio,
        };

        while (index < output.len) : (index += frame_samples) {
            var input: [frame_samples]f32 = undefined;

            rig.singer.sing(&phrase, &input);
            rig.history.append(&input);
            rig.splicer.render(&rig.history, &frame, output[index..][0..frame_samples]);
        }
    }
};

fn pitch_of(samples: []const f32, input: Detector.Input) !f32 {
    assert(samples.len >= 8 * frame_samples);
    assert(samples.len % frame_samples == 0);

    const history = try testing.allocator.create(History);
    defer testing.allocator.destroy(history);

    var detector: Detector = undefined;
    var found = Detector.Estimate.silent;
    var index: usize = 0;

    history.init();
    detector.init();

    while (index < samples.len) : (index += frame_samples) {
        const frame = samples[index..][0..frame_samples];

        history.append(frame);
        detector.push(frame);
        found = detector.estimate(history, .{ .input = input, .tracking_percent = 50 });
    }

    try testing.expect(found.voiced);

    const rate: f32 = 48000;
    const result: f32 = rate / found.period;

    assert(result > 0);

    return result;
}

test "at a ratio of one the splicer passes the voice two samples late" {
    const rig = try testing.allocator.create(Rig);
    defer testing.allocator.destroy(rig);

    rig.init();

    const output = try testing.allocator.alloc(f32, 40 * frame_samples);
    defer testing.allocator.free(output);

    rig.run(.{ .frequency_end = 220, .frequency_start = 180, .vibrato_cents = 40 }, 1, output);

    const latest = rig.history.written;
    const start = output.len - 20 * frame_samples;

    for (output[start..], start..) |sample, index| {
        const position = latest - output.len + index - 2;

        try testing.expectApproxEqAbs(rig.history.at(position), sample, 1e-4);
    }
}

test "a shift lands on its new pitch with little delay" {
    for ([_]f32{ 0.5, 0.9439, 1.0595, 1.4983, 2 }) |ratio| {
        const rig = try testing.allocator.create(Rig);
        defer testing.allocator.destroy(rig);

        rig.init();

        const output = try testing.allocator.alloc(f32, 40 * frame_samples);
        defer testing.allocator.free(output);

        rig.run(.{ .frequency_end = 196, .frequency_start = 196 }, ratio, output);

        const found: f32 = try pitch_of(output[output.len - 24 * frame_samples ..], .alto_tenor);
        const wanted: f32 = 196 * ratio;
        const cents = 1200 * std.math.log2(found / wanted);

        try testing.expect(@abs(cents) < 4);

        for (rig.splicer.delays) |delay| try testing.expect(delay < 1500);
    }
}

test "a low voice splices within one of its periods and lands on its new pitch" {
    const rig = try testing.allocator.create(Rig);
    defer testing.allocator.destroy(rig);

    const output = try testing.allocator.alloc(f32, 60 * frame_samples);
    defer testing.allocator.free(output);

    const frequency: f32 = 55;
    const ratio: f32 = 1.4983;
    const period: f32 = 48000 / frequency;
    const grain: f32 = @floatFromInt(grain_samples);
    const base: f32 = @ceil(delay_min + grain * (ratio - 1));

    rig.init();
    rig.run(.{ .frequency_end = frequency, .frequency_start = frequency }, ratio, output);

    const found: f32 = try pitch_of(output[output.len - 30 * frame_samples ..], .bass_instrument);
    const cents = 1200 * std.math.log2(found / (frequency * ratio));

    try testing.expect(period > splice_search_unvoiced);
    try testing.expect(@abs(cents) < 4);

    for (rig.splicer.delays) |delay| try testing.expect(delay < base + @ceil(period));
}
