const std = @import("std");

const History = @import("history.zig");
const Marks = @import("marks.zig");
const Track = @import("track.zig");

const assert = std.debug.assert;

const Synthesis = @This();

accumulator: [capacity]f32,
mark: f64,

pub const Context = struct {
    delay: f64,
    end: u64,
    history: *const History,
    latency: u32,
    marks: *const Marks,
    reach: u32,
    track: *const Track,
    voice: u32,
};

const Grain = struct {
    center: f64,
    floor: f64,
    left: f64,
    mark: f64,
    right: f64,
};

const Segment = struct {
    end: f64,
    first: f64,
    half: f64,
};

const Shape = struct {
    formant: f64,
    gain: f32,
    stretch: f64,
};

const Span = struct {
    spacing: f64,
    width: f64,
};

pub const capacity: u32 = 8192;
pub const frame_samples: u32 = 480;
pub const frequency_max: f32 = 4000;
pub const sample_rate: u32 = 48000;
const grains_max: u32 = 512;
const mask: u64 = capacity - 1;
const overlap_exponent: f32 = -0.75;

comptime {
    assert(std.math.isPowerOfTwo(capacity));
    assert(capacity >= 4 * frame_samples);
}

pub fn init(synthesis: *Synthesis, start: f64) void {
    assert(start > 0);
    assert(synthesis.accumulator.len == capacity);

    synthesis.accumulator = @splat(0);
    synthesis.mark = start;
}

pub fn render(synthesis: *Synthesis, context: *const Context, output: *[frame_samples]f32) void {
    assert(context.voice < Track.voices_max);
    assert(context.end >= frame_samples);

    const end: f64 = @floatFromInt(context.end);
    const reach: f64 = @floatFromInt(context.reach);
    var added: u32 = 0;

    while (synthesis.mark - reach < end) {
        assert(added < grains_max);

        synthesis.grain_add(context);
        added += 1;
    }

    const first = context.end - frame_samples;

    for (output, 0..) |*sample, index| {
        const slot = (first + index) & mask;

        sample.* = synthesis.accumulator[slot];
        synthesis.accumulator[slot] = 0;
    }

    assert(synthesis.mark - reach >= end);
}

fn grain_add(synthesis: *Synthesis, context: *const Context) void {
    assert(context.latency > context.reach);
    assert(context.delay >= 0);

    const latency: f64 = @floatFromInt(context.latency);
    const analysis = synthesis.mark - latency - context.delay;
    const index = context.marks.nearest(analysis);
    const current = context.marks.get(index);
    const next = context.marks.get(index + 1);
    const point = context.track.point(analysis, context.voice);
    const right: f64 = @floatFromInt(next.position - current.position);
    const rate: f64 = @floatFromInt(sample_rate);
    const frequency: f64 = @min(point.frequency, frequency_max);
    const spacing = if (frequency > 0) rate / frequency else right;

    if (point.gain > 0) {
        const previous = context.marks.get(index - 1);
        const left: f64 = @floatFromInt(current.position - previous.position);
        const shape = shape_of(point, .{ .spacing = spacing, .width = left + right });

        const grain: Grain = .{
            .center = @floatFromInt(current.position),
            .floor = @floatFromInt(context.end - frame_samples),
            .left = left,
            .mark = synthesis.mark,
            .right = right,
        };

        synthesis.grain_write(context.history, &grain, &shape);
    }

    synthesis.mark += spacing;

    assert(spacing > 0);
}

fn shape_of(point: Track.Point, span: Span) Shape {
    assert(span.width > 0);
    assert(span.spacing > 0);
    assert(point.formant > 0);

    const formant: f64 = point.formant;
    const stretch = @max(formant, 1);

    if (point.frequency <= 0) {
        return .{ .formant = formant, .gain = point.gain, .stretch = stretch };
    }

    const covered: f64 = 2 * stretch * span.spacing;
    const overlap: f32 = @floatCast(span.width / covered);
    const compensation = std.math.pow(f32, overlap, overlap_exponent);

    const result: Shape = .{
        .formant = formant,
        .gain = point.gain * compensation,
        .stretch = stretch,
    };

    assert(result.gain >= 0);
    assert(std.math.isFinite(result.gain));

    return result;
}

fn grain_write(
    synthesis: *Synthesis,
    history: *const History,
    grain: *const Grain,
    shape: *const Shape,
) void {
    assert(grain.left > 0);
    assert(grain.right > 0);
    assert(shape.stretch >= 1);

    const first = @ceil(grain.mark - grain.left / shape.stretch);
    const last = @floor(grain.mark + grain.right / shape.stretch);
    const split = std.math.clamp(@ceil(grain.mark), first, last + 1);

    assert(first >= grain.floor);
    assert(last < grain.floor + @as(f64, @floatFromInt(capacity)));

    const rising: Segment = .{ .end = split, .first = first, .half = grain.left };
    const falling: Segment = .{ .end = last + 1, .first = split, .half = grain.right };

    synthesis.segment_write(history, grain, shape, &rising);
    synthesis.segment_write(history, grain, shape, &falling);
}

fn segment_write(
    synthesis: *Synthesis,
    history: *const History,
    grain: *const Grain,
    shape: *const Shape,
    segment: *const Segment,
) void {
    assert(segment.half > 0);
    assert(segment.first <= segment.end);
    assert(segment.first >= grain.floor);
    assert(shape.stretch >= 1);

    const step: f64 = std.math.pi * shape.stretch / segment.half;
    const angle: f64 = step * (segment.first - grain.mark);
    const rotation: f64 = 2 * @cos(step);
    var cosine: f64 = @cos(angle);
    var cosine_before: f64 = @cos(angle - step);
    var position = segment.first;

    while (position < segment.end) : (position += 1) {
        const offset = position - grain.mark;
        const window: f32 = @floatCast(std.math.clamp(0.5 + 0.5 * cosine, 0, 1));
        const sample = history.interpolated(grain.center + offset * shape.formant);
        const slot = @as(u64, @intFromFloat(position)) & mask;
        const cosine_next = rotation * cosine - cosine_before;

        synthesis.accumulator[slot] += shape.gain * window * sample;
        cosine_before = cosine;
        cosine = cosine_next;
    }

    assert(position >= segment.end);
}

const testing = std.testing;
const Detector = @import("detector.zig");
const Singer = @import("testing/singer.zig");

const centroid_samples: u32 = 4096;
const rms_samples: u32 = 9600;

const Shift = struct {
    formant: f32,
    ratio: f32,

    const none: Shift = .{ .formant = 1, .ratio = 1 };
};

const Rig = struct {
    detector: Detector,
    history: History,
    marks: Marks,
    singer: Singer,
    synthesis: Synthesis,
    track: Track,

    const input: Detector.Input = .alto_tenor;

    fn init(rig: *Rig) void {
        assert(Detector.period_max_of(input) > 0);
        assert(latency_of() > 0);

        rig.detector.init();
        rig.history.init();
        rig.marks.init(History.start, Detector.period_max_of(input));
        rig.singer.init(0x77aa1);
        rig.track.init(History.start - 2 * Detector.period_max_of(input));
        rig.synthesis.init(@floatFromInt(History.start + latency_of()));
    }

    fn latency_of() u32 {
        const spacing = Marks.spacing_max_of(Detector.period_max_of(input));
        const spacing_float: f32 = @floatFromInt(spacing);
        const scaled: u32 = @intFromFloat(@ceil(3.5 * spacing_float));
        const result = scaled + 24;

        assert(result > 3 * spacing);

        return result;
    }

    fn step(rig: *Rig, frame: *const [frame_samples]f32, shift: Shift) [frame_samples]f32 {
        assert(shift.ratio > 0);
        assert(shift.formant > 0);

        rig.history.append(frame);
        rig.detector.push(frame);

        const options: Detector.Options = .{ .input = input, .tracking_percent = 50 };
        const found = rig.detector.estimate(&rig.history, options);
        const period_max = Detector.period_max_of(input);
        var entry = Track.Entry.silent;

        entry.center = rig.history.written - period_max;
        entry.voiced = found.voiced;
        entry.period = if (found.voiced) found.period else 0;
        entry.formants[0] = shift.formant;

        if (found.voiced) {
            const rate: f32 = @floatFromInt(sample_rate);

            if (shift.ratio != 1) entry.frequencies[0] = shift.ratio * rate / found.period;
        }

        rig.track.push(&entry);
        rig.marks.update(&rig.history, &rig.track);

        var output: [frame_samples]f32 = undefined;

        const context: Context = .{
            .delay = 0,
            .end = rig.history.written,
            .history = &rig.history,
            .latency = latency_of(),
            .marks = &rig.marks,
            .reach = Marks.spacing_max_of(period_max),
            .track = &rig.track,
            .voice = 0,
        };

        rig.synthesis.render(&context, &output);

        return output;
    }
};

test "a grain written over a constant signal traces the raised cosine window" {
    const history = try testing.allocator.create(History);
    defer testing.allocator.destroy(history);

    const synthesis = try testing.allocator.create(Synthesis);
    defer testing.allocator.destroy(synthesis);

    const ones: [2048]f32 = @splat(1);

    history.init();
    history.append(&ones);
    synthesis.init(1);

    const base: f64 = @floatFromInt(History.start + 1024);

    const grain: Grain = .{
        .center = base,
        .floor = base - 1000,
        .left = 301.7,
        .mark = base + 0.375,
        .right = 187.2,
    };

    const shape: Shape = .{ .formant = 1, .gain = 1, .stretch = 1.25 };
    const last = @floor(grain.mark + grain.right / shape.stretch);
    var position = @ceil(grain.mark - grain.left / shape.stretch);
    var count: u32 = 0;

    synthesis.grain_write(history, &grain, &shape);

    while (position <= last) : (position += 1) {
        const offset = position - grain.mark;
        const half = if (offset < 0) grain.left else grain.right;
        const share = std.math.clamp(offset * shape.stretch / half, -1, 1);
        const expected: f32 = @floatCast(0.5 + 0.5 * @cos(std.math.pi * share));
        const slot = @as(u64, @intFromFloat(position)) & mask;

        try testing.expectApproxEqAbs(expected, synthesis.accumulator[slot], 1e-6);

        count += 1;
    }

    try testing.expect(count > 380);
}

test "with no shift asked for, the output is the input delayed by the latency, sample for sample" {
    const rig = try testing.allocator.create(Rig);
    defer testing.allocator.destroy(rig);

    rig.init();

    const frames: u32 = 60;
    const inputs = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(inputs);

    const outputs = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(outputs);

    rig.singer.sing(
        &.{ .frequency_end = 260, .frequency_start = 180, .vibrato_cents = 40 },
        inputs,
    );

    for (0..frames) |index| {
        const frame = inputs[index * frame_samples ..][0..frame_samples];

        outputs[index * frame_samples ..][0..frame_samples].* = rig.step(frame, .none);
    }

    const latency = Rig.latency_of();

    for (latency + 1000..frames * frame_samples) |index| {
        try testing.expectApproxEqAbs(inputs[index - latency], outputs[index], 1e-5);
    }
}

fn pitch_of(samples: []const f32, input: Detector.Input) !f32 {
    assert(samples.len >= 8 * frame_samples);
    assert(samples.len % frame_samples == 0);

    const history = try testing.allocator.create(History);
    defer testing.allocator.destroy(history);

    var detector: Detector = undefined;

    history.init();
    detector.init();

    var found = Detector.Estimate.silent;
    var index: usize = 0;

    while (index + frame_samples <= samples.len) : (index += frame_samples) {
        const frame = samples[index..][0..frame_samples];

        history.append(frame);
        detector.push(frame);
        found = detector.estimate(history, .{ .input = input, .tracking_percent = 50 });
    }

    try testing.expect(found.voiced);

    const rate: f32 = @floatFromInt(sample_rate);
    const result: f32 = rate / found.period;

    assert(result > 0);

    return result;
}

fn shifted(shift: Shift, frequency: f32) ![]f32 {
    assert(shift.ratio > 0);
    assert(frequency > 0);

    const rig = try testing.allocator.create(Rig);
    defer testing.allocator.destroy(rig);

    rig.init();

    const frames: u32 = 50;
    const outputs = try testing.allocator.alloc(f32, frames * frame_samples);
    var frame: [frame_samples]f32 = undefined;

    for (0..frames) |index| {
        rig.singer.sing(&.{ .frequency_end = frequency, .frequency_start = frequency }, &frame);
        outputs[index * frame_samples ..][0..frame_samples].* = rig.step(&frame, shift);
    }

    return outputs;
}

test "a shift lands on its new pitch for a sung vowel" {
    for ([_]f32{ 0.5, 0.75, 0.9439, 1.0595, 1.3348, 2 }) |ratio| {
        const outputs = try shifted(.{ .formant = 1, .ratio = ratio }, 196);
        defer testing.allocator.free(outputs);

        const found: f32 = try pitch_of(outputs[outputs.len - 24 * frame_samples ..], .alto_tenor);
        const wanted: f32 = 196 * ratio;
        const cents = 1200 * std.math.log2(found / wanted);

        try testing.expect(@abs(cents) < 3);
    }
}

fn centroid_of(samples: []const f32) f32 {
    assert(samples.len >= centroid_samples);
    assert(std.math.isPowerOfTwo(centroid_samples));

    const start = samples.len - centroid_samples;
    const count: f64 = @floatFromInt(centroid_samples);
    var weighted: f64 = 0;
    var total: f64 = 0;

    for (1..400) |bin| {
        var real: f64 = 0;
        var imaginary: f64 = 0;
        const frequency = @as(f64, @floatFromInt(bin)) * 12;

        for (0..centroid_samples) |index| {
            const position: f64 = @floatFromInt(index);
            const phase: f64 = std.math.tau * frequency * position / 48000;
            const window: f64 = 0.5 - 0.5 * @cos(std.math.tau * position / count);
            const sample: f64 = samples[start + index];

            real += window * sample * @cos(phase);
            imaginary += window * sample * @sin(phase);
        }

        const power = real * real + imaginary * imaginary;

        weighted += frequency * power;
        total += power;
    }

    const result: f32 = @floatCast(weighted / total);

    assert(result > 0);

    return result;
}

test "formant correction keeps the vowel while the pitch moves, and the classic shift moves both" {
    const plain = try shifted(.none, 196);
    defer testing.allocator.free(plain);

    const kept = try shifted(.{ .formant = 1, .ratio = 1.4983 }, 196);
    defer testing.allocator.free(kept);

    const moved = try shifted(.{ .formant = 1.4983, .ratio = 1.4983 }, 196);
    defer testing.allocator.free(moved);

    const original: f32 = centroid_of(plain);
    const preserved: f32 = centroid_of(kept);
    const resampled: f32 = centroid_of(moved);
    const kept_share: f32 = preserved / original;
    const moved_share: f32 = resampled / original;

    try testing.expect(@abs(kept_share - 1) < 0.12);
    try testing.expect(moved_share > 1.3);
}

test "a shifted vowel keeps its loudness within two decibels" {
    const plain = try shifted(.none, 196);
    defer testing.allocator.free(plain);

    const reference: f32 = rms_tail(plain);

    for ([_]f32{ 0.5, 0.75, 1.3348, 2 }) |ratio| {
        const outputs = try shifted(.{ .formant = 1, .ratio = ratio }, 196);
        defer testing.allocator.free(outputs);

        const level: f32 = rms_tail(outputs);
        const decibels = 20 * std.math.log10(level / reference);

        try testing.expect(@abs(decibels) < 2);
    }
}

fn rms_tail(samples: []const f32) f32 {
    assert(samples.len >= rms_samples);
    assert(rms_samples > 0);

    const count: f64 = @floatFromInt(rms_samples);
    var total: f64 = 0;

    for (samples[samples.len - rms_samples ..]) |sample| total += sample * sample;

    const result: f32 = @floatCast(@sqrt(total / count));

    assert(result >= 0);

    return result;
}
