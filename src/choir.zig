const std = @import("std");

const Biquad = @import("biquad.zig");
const History = @import("history.zig");
const Stereo = @import("stereo.zig");

const assert = std.debug.assert;

const Choir = @This();

lines: [voices_max]Line,
primed: bool,
random: std.Random.DefaultPrng,
settle: Settle,
singers: [voices_max][singers_max]Singer,
voices: [voices_max]Voice,
written: u64,

pub const Settings = struct {
    flags: [voices_max]bool,
    level: f32,
    pans: [voices_max]f32,
    pitch: f32,
    singers: u32,
    spread: f32,
    timing: f32,
    vibrato: f32,
};

pub const Outputs = struct {
    harmony: *Stereo,
    lead: *Stereo,
};

const Singer = struct {
    delay: f64,
    gains: Stereo.Gains,
    goal: f32,
    slope: f64,
    timing: f32,
    vibrato: Phasor,
    vibrato_omega: f32,
    vibrato_step: Phasor,
    vibrato_swing: f32,
    wander: Follower,
};

const Phasor = struct {
    cosine: f32,
    sine: f32,
};

const Follower = struct {
    first: f32,
    second: f32,
};

const Settle = struct {
    pitch: Follower,
    timing: Follower,
    vibrato: Follower,
};

const Motion = struct {
    decay: f32,
    omega: f32,
    reach: f32,
};

const Knob = struct {
    speed: f32,
    value: f32,
};

const Knobs = struct {
    pitch: Knob,
    timing: Knob,
    vibrato: Knob,
};

const Point = struct {
    delay: f64,
    slope: f64,
};

const Segment = struct {
    end: Point,
    start: Point,
};

const Path = struct {
    cubic: f64,
    linear: f64,
    quadratic: f64,
    start: f64,
};

const Voice = struct {
    amplitude: f32,
    count: u32,
    pan: f32,
    spread: f32,
};

const Part = struct {
    first: u64,
    index: u32,
    knobs: Knobs,
    voice: Voice,
};

const Render = struct {
    first: u64,
    path: Path,
    ramp: Stereo.Ramp,
};

const Line = [capacity + mirror_samples]f32;
const Lane = @Vector(lanes, f32);
const Places = @Vector(lanes, i32);

const Reading = struct {
    fraction: Lane,
    places: Places,
};

pub const voices_max: u32 = 5;
pub const singers_max: u32 = 32;
pub const frame_samples: u32 = 480;
pub const sample_rate: u32 = 48000;
const capacity: u32 = 4096;
const delay_base_ms: f32 = 16;
const goal_chance: f32 = 0.01;
const lanes: u32 = 8;
const pitch_cents_max: f32 = 30;
const settle_hz: f32 = 0.25;
const singers_min: u32 = 2;
const timing_ms_max: f32 = 40;
const vibrato_cents_max: f32 = 40;
const vibrato_hz_max: f32 = 6.4;
const vibrato_hz_min: f32 = 4.6;
const wander_hz: f32 = 0.3;
const blocks: u32 = @divExact(frame_samples, lanes);
const pairs: u32 = @divExact(blocks, 2);
const mirror_samples: u32 = lanes + 4;
const mask: u64 = capacity - 1;
const place_max: i32 = @as(i32, frame_samples) - 3;
const place_min: i32 = @as(i32, frame_samples) + 1 - @as(i32, capacity);
const position_bias: i32 = 64;
const rate: f32 = @floatFromInt(sample_rate);
const frame_length: f32 = @floatFromInt(frame_samples);
const frame_seconds: f32 = frame_length * (1.0 / rate);
const samples_per_ms: f32 = rate * 0.001;
const delay_base: f32 = delay_base_ms * samples_per_ms;
const delay_limit: f32 = @floatFromInt(capacity - frame_samples - 2);
const timing_span: f32 = timing_ms_max * samples_per_ms;
const pitch_slope_max: f32 = 1 - @exp2(pitch_cents_max * (-1.0 / 1200.0));
const vibrato_slope_max: f32 = 1 - @exp2(vibrato_cents_max * (-1.0 / 1200.0));
const wander_omega: f32 = std.math.tau * wander_hz;
const settle_omega: f32 = std.math.tau * settle_hz;
const lag_max: f32 = 2.0 / std.math.e;
const wander_speed_max: f32 = wander_omega * lag_max;
const settle_speed_max: f32 = settle_omega * (0.5 * lag_max);
const pitch_span: f32 = pitch_slope_max * rate * (1.0 / wander_speed_max);
const vibrato_span_max: f32 = vibrato_slope_max * rate * (1.0 / (std.math.tau * vibrato_hz_min));
const delay_max: f32 = delay_base + timing_span + pitch_span + vibrato_span_max;
const delay_min: f32 = delay_base - pitch_span - vibrato_span_max;
const knob_slope_max: f32 = settle_speed_max * (delay_max - delay_base) * (1.0 / rate);
const slope_max: f32 = knob_slope_max + pitch_slope_max + vibrato_slope_max;
const gains_silent: Stereo.Gains = .{ .left = 0, .right = 0 };
const voice_silent: Voice = .{ .amplitude = 0, .count = singers_min, .pan = 0, .spread = 0 };
const follower_rest: Follower = .{ .first = 0, .second = 0 };
const wander_motion = motion_of(wander_omega);
const settle_motion = motion_of(settle_omega);

const shares_squared = shares_squared: {
    var result: [frame_samples]f32 = undefined;

    for (&result, Stereo.shares) |*value, share| value.* = share * share;

    break :shares_squared result;
};

const shares_cubed = shares_cubed: {
    var result: [frame_samples]f32 = undefined;

    for (&result, Stereo.shares) |*value, share| value.* = share * share * share;

    break :shares_cubed result;
};

comptime {
    assert(std.math.isPowerOfTwo(capacity));
    assert(std.math.isPowerOfTwo(singers_max));
    assert(singers_min == 2);
    assert(voices_max == 5);
    assert(frame_samples == Stereo.frame_samples);
    assert(sample_rate == 48000);
    assert(delay_min > 64);
    assert(delay_max + 64 < delay_limit);
    assert(vibrato_hz_min < vibrato_hz_max);
    assert(goal_chance > 0);
    assert(goal_chance < 1);
    assert(slope_max < 0.1);
    assert(lanes * blocks == frame_samples);
    assert(2 * pairs == blocks);
    assert(place_min < 0);
    assert(slope_max * (lanes - 1) < 1);
    assert(1.5 * slope_max * frame_length + 1 < position_bias);
    assert(wander_motion.decay < 1);
    assert(settle_motion.decay < 1);
}

pub fn init(choir: *Choir, seed: u64) void {
    assert(seed != 0);
    assert(choir.singers.len == voices_max);

    choir.lines = @splat(@splat(0));
    choir.primed = false;
    choir.random = .init(seed);
    choir.settle = .{ .pitch = follower_rest, .timing = follower_rest, .vibrato = follower_rest };
    choir.voices = @splat(voice_silent);
    choir.written = capacity;

    const random = choir.random.random();

    for (&choir.singers) |*singers| {
        for (singers) |*singer| singer.* = singer_of(random);
    }

    assert(choir.written == capacity);
    assert(!choir.primed);
}

pub fn process(
    choir: *Choir,
    settings: *const Settings,
    voices: *const [voices_max][frame_samples]f32,
    outputs: Outputs,
) void {
    assert(choir.written >= capacity);
    assert(voices.len == voices_max);
    assert(outputs.lead.finite());
    assert(outputs.harmony.finite());

    settings_assert(settings);

    const first = choir.written;

    choir.lines_write(voices);

    const knobs = choir.settle_step(settings);

    for (0..voices_max) |index| {
        const output = if (index == 0) outputs.lead else outputs.harmony;

        const part: Part = .{
            .first = first,
            .index = @intCast(index),
            .knobs = knobs,
            .voice = voice_of(settings, @intCast(index)),
        };

        choir.voice_render(&part, output);
    }

    choir.primed = true;

    assert(choir.written == first + frame_samples);
    assert(outputs.lead.finite());
    assert(outputs.harmony.finite());
}

fn singer_of(random: std.Random) Singer {
    const goal = 2 * random.float(f32) - 1;
    const timing = random.float(f32);
    const vibrato_depth = random.float(f32);
    const vibrato_hz = vibrato_hz_min + (vibrato_hz_max - vibrato_hz_min) * random.float(f32);
    const vibrato_angle: f32 = std.math.tau * random.float(f32);
    const vibrato_omega: f32 = std.math.tau * vibrato_hz;
    const vibrato_turn: f32 = vibrato_omega * frame_seconds;

    const result: Singer = .{
        .delay = delay_base,
        .gains = gains_silent,
        .goal = goal,
        .slope = 0,
        .timing = timing,
        .vibrato = .{ .cosine = @cos(vibrato_angle), .sine = @sin(vibrato_angle) },
        .vibrato_omega = vibrato_omega,
        .vibrato_step = .{ .cosine = @cos(vibrato_turn), .sine = @sin(vibrato_turn) },
        .vibrato_swing = vibrato_slope_max * rate * vibrato_depth * (1.0 / vibrato_omega),
        .wander = .{ .first = goal, .second = goal },
    };

    assert(result.goal >= -1);
    assert(result.goal < 1);
    assert(result.vibrato_omega >= std.math.tau * vibrato_hz_min);
    assert(result.vibrato_omega <= std.math.tau * vibrato_hz_max);
    assert(result.vibrato_swing <= vibrato_span_max);

    return result;
}

fn settings_assert(settings: *const Settings) void {
    assert(settings.level >= 0);
    assert(settings.level <= 1);
    assert(settings.pitch >= 0);
    assert(settings.pitch <= 1);
    assert(settings.spread >= 0);
    assert(settings.spread <= 1);
    assert(settings.timing >= 0);
    assert(settings.timing <= 1);
    assert(settings.vibrato >= 0);
    assert(settings.vibrato <= 1);
    assert(settings.singers >= singers_min);
    assert(settings.singers <= singers_max);
    assert(std.math.isPowerOfTwo(settings.singers));

    for (settings.pans) |pan| {
        assert(pan >= -1);
        assert(pan <= 1);
    }
}

fn lines_write(choir: *Choir, voices: *const [voices_max][frame_samples]f32) void {
    assert(choir.written >= capacity);
    assert(voices.len == choir.lines.len);

    for (&choir.lines, voices) |*line, *voice| {
        var position = choir.written;

        for (voice) |sample| {
            assert(std.math.isFinite(sample));

            line[position & mask] = sample;
            position += 1;
        }

        @memcpy(line[capacity..], line[0..mirror_samples]);
    }

    choir.written += frame_samples;
}

fn settle_step(choir: *Choir, settings: *const Settings) Knobs {
    assert(settings.pitch >= 0);
    assert(settings.timing >= 0);
    assert(settings.vibrato >= 0);

    if (!choir.primed) {
        choir.settle.pitch = .{ .first = settings.pitch, .second = settings.pitch };
        choir.settle.timing = .{ .first = settings.timing, .second = settings.timing };
        choir.settle.vibrato = .{ .first = settings.vibrato, .second = settings.vibrato };
    }

    follower_step(&choir.settle.pitch, settings.pitch, settle_motion);
    follower_step(&choir.settle.timing, settings.timing, settle_motion);
    follower_step(&choir.settle.vibrato, settings.vibrato, settle_motion);

    return .{
        .pitch = knob_of(choir.settle.pitch),
        .timing = knob_of(choir.settle.timing),
        .vibrato = knob_of(choir.settle.vibrato),
    };
}

fn follower_step(follower: *Follower, goal: f32, motion: Motion) void {
    assert(goal >= -1);
    assert(goal <= 1);
    assert(motion.decay < 1);

    const offset_first = follower.first - goal;
    const offset_second = follower.second - goal;
    const first = goal + motion.decay * offset_first;
    const second = goal + motion.decay * (offset_second + motion.reach * offset_first);

    follower.first = flushed_of(std.math.clamp(first, -1, 1));
    follower.second = flushed_of(std.math.clamp(second, -1, 1));

    assert(@abs(follower.first - follower.second) <= lag_max + 1e-4);
}

fn flushed_of(value: f32) f32 {
    assert(value >= -1);
    assert(value <= 1);

    const result = if (@abs(value) < Biquad.flush_level) 0 else value;

    if (result != 0) assert(std.math.isNormal(result));

    return result;
}

fn knob_of(follower: Follower) Knob {
    assert(follower.first >= 0);
    assert(follower.second >= 0);

    const result: Knob = .{
        .speed = settle_omega * (follower.first - follower.second),
        .value = follower.second,
    };

    assert(result.value <= 1);
    assert(@abs(result.speed) <= settle_speed_max * 1.001);

    return result;
}

fn voice_of(settings: *const Settings, index: u32) Voice {
    assert(index < voices_max);
    assert(settings.singers >= singers_min);

    const count: f32 = @floatFromInt(settings.singers);
    const level: f32 = settings.level;
    const amplitude: f32 = if (settings.flags[index]) level * (1.0 / @sqrt(count)) else 0;

    return .{
        .amplitude = amplitude,
        .count = settings.singers,
        .pan = settings.pans[index],
        .spread = settings.spread,
    };
}

fn voice_render(choir: *Choir, part: *const Part, output: *Stereo) void {
    assert(part.index < voices_max);
    assert(part.first + frame_samples == choir.written);
    assert(std.math.isFinite(output.left[0]));

    const random = choir.random.random();
    const line = &choir.lines[part.index];
    const singers = &choir.singers[part.index];
    const steady = std.meta.eql(choir.voices[part.index], part.voice);

    choir.voices[part.index] = part.voice;

    for (singers, 0..) |*singer, number| {
        const path = singer_advance(singer, &part.knobs, choir.primed, random);
        const gains = if (steady) singer.gains else singer_gains_of(part.voice, @intCast(number));

        const render: Render = .{
            .first = part.first,
            .path = path,
            .ramp = .{ .end = gains, .start = singer.gains },
        };

        singer.gains = gains;

        if (silent(render.ramp)) continue;

        line_render(line, &render, output);
    }

    if (steady) assert(std.meta.eql(singers[0].gains, singer_gains_of(part.voice, 0)));
}

fn singer_advance(singer: *Singer, knobs: *const Knobs, primed: bool, random: std.Random) Path {
    assert(singer.vibrato_omega > 0);
    assert(singer.vibrato_swing >= 0);
    assert(knobs.timing.value >= 0);

    if (random.float(f32) < goal_chance) singer.goal = 2 * random.float(f32) - 1;

    follower_step(&singer.wander, singer.goal, wander_motion);

    vibrato_advance(singer);

    const end = point_of(singer, knobs);
    const start: Point = if (primed) .{ .delay = singer.delay, .slope = singer.slope } else end;

    singer.delay = end.delay;
    singer.slope = end.slope;

    return path_of(&.{ .end = end, .start = start });
}

fn vibrato_advance(singer: *Singer) void {
    assert(@abs(magnitude_squared_of(singer.vibrato) - 1) < 1e-4);
    assert(@abs(magnitude_squared_of(singer.vibrato_step) - 1) < 1e-4);

    const phasor = singer.vibrato;
    const step = singer.vibrato_step;
    const cosine = phasor.cosine * step.cosine - phasor.sine * step.sine;
    const sine = phasor.sine * step.cosine + phasor.cosine * step.sine;
    const correction = 1.5 - 0.5 * (cosine * cosine + sine * sine);

    singer.vibrato = .{ .cosine = cosine * correction, .sine = sine * correction };

    assert(@abs(magnitude_squared_of(singer.vibrato) - 1) < 1e-5);
}

fn magnitude_squared_of(phasor: Phasor) f32 {
    assert(std.math.isFinite(phasor.cosine));
    assert(std.math.isFinite(phasor.sine));

    return phasor.cosine * phasor.cosine + phasor.sine * phasor.sine;
}

fn point_of(singer: *const Singer, knobs: *const Knobs) Point {
    assert(singer.timing >= 0);
    assert(singer.timing < 1);
    assert(knobs.pitch.value >= 0);
    assert(knobs.vibrato.value >= 0);

    const sine = singer.vibrato.sine;
    const cosine = singer.vibrato.cosine;
    const cycle = singer.vibrato_omega;
    const swing = singer.vibrato_swing;
    const timing: f32 = timing_span * singer.timing;
    const wander = singer.wander.second;
    const wander_speed = wander_omega * (singer.wander.first - singer.wander.second);
    const timing_part = timing * knobs.timing.value;
    const pitch_part = pitch_span * knobs.pitch.value * wander;
    const vibrato_part = swing * knobs.vibrato.value * sine;
    const pitch_motion = knobs.pitch.speed * wander + knobs.pitch.value * wander_speed;
    const vibrato_motion = knobs.vibrato.speed * sine + knobs.vibrato.value * cycle * cosine;
    const speed = timing * knobs.timing.speed + pitch_span * pitch_motion + swing * vibrato_motion;
    const delay: f32 = delay_base + timing_part + pitch_part + vibrato_part;
    const slope: f32 = speed * (1.0 / rate);

    assert(delay >= delay_min - 1);
    assert(delay <= delay_max + 1);
    assert(@abs(slope) <= slope_max * 1.001);

    return .{ .delay = delay, .slope = slope };
}

fn path_of(segment: *const Segment) Path {
    assert(segment.start.delay >= delay_min - 1);
    assert(segment.end.delay >= delay_min - 1);

    const start_tangent = segment.start.slope * frame_length;
    const end_tangent = segment.end.slope * frame_length;
    const rise = segment.end.delay - segment.start.delay;

    const result: Path = .{
        .cubic = start_tangent + end_tangent - 2 * rise,
        .linear = start_tangent,
        .quadratic = 3 * rise - 2 * start_tangent - end_tangent,
        .start = segment.start.delay,
    };

    assert(path_at(&result, 0) == segment.start.delay);
    assert(@abs(path_at(&result, 1) - segment.end.delay) < 1e-6);

    return result;
}

fn path_at(path: *const Path, share: f32) f64 {
    assert(share >= 0);
    assert(share <= 1);
    assert(std.math.isFinite(path.start));

    const curve = path.quadratic + share * path.cubic;
    const result = path.start + share * (path.linear + share * curve);

    assert(std.math.isFinite(result));

    return result;
}

fn singer_gains_of(voice: Voice, index: u32) Stereo.Gains {
    assert(voice.count >= singers_min);
    assert(voice.count <= singers_max);
    assert(index < singers_max);

    if (voice.amplitude == 0) return gains_silent;
    if (index >= voice.count) return gains_silent;

    const span: i32 = @intCast(voice.count - 1);
    const step: i32 = 2 * @as(i32, @intCast(index)) - span;
    const offset: f32 = @as(f32, @floatFromInt(step)) / @as(f32, @floatFromInt(span));
    const pan = std.math.clamp(voice.pan + voice.spread * offset, -1, 1);
    const gains = Stereo.gains_of(pan);

    const result: Stereo.Gains = .{
        .left = voice.amplitude * @max(gains.left, 0),
        .right = voice.amplitude * @max(gains.right, 0),
    };

    assert(result.left >= 0);
    assert(result.right >= 0);

    return result;
}

fn silent(ramp: Stereo.Ramp) bool {
    assert(ramp.start.left >= 0);
    assert(ramp.start.right >= 0);
    assert(ramp.end.left >= 0);
    assert(ramp.end.right >= 0);

    return ramp.start.left + ramp.start.right + ramp.end.left + ramp.end.right == 0;
}

fn line_render(line: *const Line, render: *const Render, output: *Stereo) void {
    assert(render.first >= capacity);
    assert(std.math.isFinite(output.left[0]));

    const anchor: u32 = @intCast(render.first & mask);
    var mono: [frame_samples]f32 = undefined;

    for (0..pairs) |pair| {
        const first: u32 = @intCast(pair * 2 * lanes);
        const second: u32 = first + lanes;
        const reading_first = reading_of(&render.path, first);
        const reading_second = reading_of(&render.path, second);
        const points_first = points_of(line, anchor, &reading_first.places);
        const points_second = points_of(line, anchor, &reading_second.places);

        mono[first..][0..lanes].* = hermite_of(&points_first, &reading_first.fraction);
        mono[second..][0..lanes].* = hermite_of(&points_second, &reading_second.fraction);
    }

    output.add_ramp(&mono, render.ramp);
}

fn reading_of(path: *const Path, first: u32) Reading {
    assert(first + lanes <= frame_samples);
    assert(@mod(first, lanes) == 0);
    assert(path.start >= 2);
    assert(path.start <= delay_limit);

    const bias: f32 = @floatFromInt(position_bias);
    const start_whole: i32 = @intFromFloat(path.start);
    const start_fraction: f32 = @floatCast(path.start - @as(f64, @floatFromInt(start_whole)));
    const steps: Places = std.simd.iota(i32, lanes) + @as(Places, @splat(@intCast(first)));
    const share: Lane = Stereo.shares[first..][0..lanes].*;
    const share_squared: Lane = shares_squared[first..][0..lanes].*;
    const share_cubed: Lane = shares_cubed[first..][0..lanes].*;
    const linear: Lane = @splat(@floatCast(path.linear));
    const quadratic: Lane = @splat(@floatCast(path.quadratic));
    const cubic: Lane = @splat(@floatCast(path.cubic));
    const rise = linear * share + quadratic * share_squared + cubic * share_cubed;
    const shifted = @as(Lane, @splat(bias - start_fraction)) - rise;
    const shifted_whole: Places = @intFromFloat(shifted);

    assert(@reduce(.And, shifted >= @as(Lane, @splat(1))));

    const result: Reading = .{
        .fraction = shifted - @as(Lane, @floatFromInt(shifted_whole)),
        .places = steps + shifted_whole - @as(Places, @splat(start_whole + position_bias)),
    };

    assert(@reduce(.And, result.places <= @as(Places, @splat(place_max))));
    assert(@reduce(.And, result.places >= @as(Places, @splat(place_min))));

    return result;
}

fn points_of(line: *const Line, anchor: u32, places: *const Places) [4]Lane {
    assert(anchor < capacity);
    assert(places[0] >= place_min);

    const run = std.simd.iota(i32, lanes) + @as(Places, @splat(places[0]));
    const deviation = places.* - run;

    assert(@reduce(.And, deviation >= @as(Places, @splat(-1))));
    assert(@reduce(.And, deviation <= @as(Places, @splat(1))));

    const window: u32 = @bitCast(@as(i32, @intCast(anchor)) + places[0] - 2);
    const start = window & mask;
    const steady = deviation == @as(Places, @splat(0));
    const ahead = deviation > @as(Places, @splat(0));
    var loads: [6]Lane = undefined;
    var result: [4]Lane = undefined;

    for (&loads, 0..) |*load, offset| load.* = line[start + offset ..][0..lanes].*;

    for (&result, 0..) |*point, index| {
        const moved = @select(f32, ahead, loads[index + 2], loads[index]);

        point.* = @select(f32, steady, loads[index + 1], moved);
    }

    return result;
}

fn hermite_of(points: *const [4]Lane, fraction: *const Lane) Lane {
    const infinity: Lane = @splat(std.math.inf(f32));

    assert(@reduce(.And, fraction.* >= @as(Lane, @splat(0))));
    assert(@reduce(.And, fraction.* < @as(Lane, @splat(1))));
    assert(@reduce(.And, @abs(points[0] + points[1] + points[2] + points[3]) < infinity));

    const half: Lane = @splat(0.5);
    const one_and_half: Lane = @splat(1.5);
    const two: Lane = @splat(2);
    const two_and_half: Lane = @splat(2.5);
    const slope = half * (points[2] - points[0]);
    const curve = points[0] - two_and_half * points[1] + two * points[2] - half * points[3];
    const twist = half * (points[3] - points[0]) + one_and_half * (points[1] - points[2]);
    const result = ((twist * fraction.* + curve) * fraction.* + slope) * fraction.* + points[1];

    assert(@reduce(.And, @abs(result) < infinity));

    return result;
}

fn motion_of(omega: f32) Motion {
    assert(omega > 0);
    assert(omega * frame_seconds < 1);

    return .{
        .decay = @exp(-omega * frame_seconds),
        .omega = omega,
        .reach = omega * frame_seconds,
    };
}

const testing = std.testing;

const settings_plain: Settings = .{
    .flags = @splat(false),
    .level = 0.5,
    .pans = @splat(0),
    .pitch = 0,
    .singers = 8,
    .spread = 0,
    .timing = 0,
    .vibrato = 0,
};

const Tone = struct {
    amplitude: f32,
    frequency_hz: f32,
};

const Frame = struct {
    harmony: Stereo,
    lead: Stereo,
    voices: [voices_max][frame_samples]f32,

    fn process(frame: *Frame, choir: *Choir, settings: *const Settings) void {
        assert(choir.written >= capacity);
        assert(settings.singers >= singers_min);

        frame.harmony = Stereo.silent;
        frame.lead = Stereo.silent;
        choir.process(settings, &frame.voices, .{ .harmony = &frame.harmony, .lead = &frame.lead });
    }
};

const Correlation = struct {
    end: u32,
    input: []const f32,
    lag_max: u32,
    lag_min: u32,
    output: []const f32,
    start: u32,
};

const Peak = struct {
    concentration: f32,
    lag: u32,
};

fn share_of(index: u32) f32 {
    assert(index < frame_samples);

    const position: f32 = @floatFromInt(index + 1);
    const result = position / frame_length;

    assert(result > 0);
    assert(result <= 1);

    return result;
}

fn tone_fill(samples: *[frame_samples]f32, tone: Tone, origin: u32) void {
    assert(tone.frequency_hz > 0);
    assert(origin < 10 * sample_rate);

    for (samples, 0..) |*sample, offset| {
        const index: f64 = @floatFromInt(origin + offset);
        const angle = std.math.tau * @as(f64, tone.frequency_hz) * index / rate;

        sample.* = @floatCast(@as(f64, tone.amplitude) * @sin(angle));
    }
}

fn stereo_noise_fill(stereo: *Stereo, random: std.Random) void {
    assert(stereo.left.len == frame_samples);
    assert(stereo.right.len == frame_samples);

    noise_fill(&stereo.left, random);
    noise_fill(&stereo.right, random);
}

fn noise_fill(samples: []f32, random: std.Random) void {
    assert(samples.len > 0);
    assert(samples.len <= 100 * frame_samples);

    for (samples) |*sample| sample.* = random.float(f32) - 0.5;
}

fn energy_of(samples: []const f32) f64 {
    assert(samples.len > 0);
    assert(std.math.isFinite(samples[0]));

    var result: f64 = 0;

    for (samples) |sample| result += @as(f64, sample) * sample;

    assert(result >= 0);

    return result;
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

fn singer_expect_normal(singer: *const Singer) !void {
    assert(singer.vibrato_omega > 0);
    assert(singer.vibrato_swing >= 0);

    try values_expect_normal(&.{ singer.goal, singer.timing });
    try values_expect_normal(&.{ singer.gains.left, singer.gains.right });
    try values_expect_normal(&.{ singer.vibrato.cosine, singer.vibrato.sine });
    try values_expect_normal(&.{ singer.vibrato_omega, singer.vibrato_swing });
    try values_expect_normal(&.{ singer.vibrato_step.cosine, singer.vibrato_step.sine });
    try values_expect_normal(&.{ singer.wander.first, singer.wander.second });

    for ([_]f64{ singer.delay, singer.slope }) |value| {
        if (value != 0) try testing.expect(std.math.isNormal(value));
    }
}

fn values_expect_normal(values: []const f32) !void {
    assert(values.len > 0);
    assert(values.len <= 8);

    for (values) |value| {
        if (value != 0) try testing.expect(std.math.isNormal(value));
    }
}

fn cents_max_of(samples: []const f32, frequency_hz: f32) f32 {
    assert(samples.len > 1);
    assert(frequency_hz > 0);

    var previous: ?f64 = null;
    var result: f32 = 0;

    for (1..samples.len) |index| {
        const before: f32 = samples[index - 1];
        const sample: f32 = samples[index];

        if (before >= 0) continue;
        if (sample < 0) continue;

        const fraction: f64 = before / (before - sample);
        const crossing: f64 = @as(f64, @floatFromInt(index - 1)) + fraction;

        if (previous) |last| {
            const period: f64 = crossing - last;
            const measured_hz: f64 = rate / period;
            const cents: f32 = @floatCast(1200 * @log2(measured_hz / frequency_hz));

            result = @max(result, @abs(cents));
        }

        previous = crossing;
    }

    assert(result >= 0);

    return result;
}

fn correlation_peak_of(correlation: *const Correlation) Peak {
    assert(correlation.lag_min + 2 < correlation.lag_max);
    assert(correlation.lag_max + 2 <= correlation.start);

    var lag_best: u32 = correlation.lag_min;
    var value_best: f32 = -1;

    for (correlation.lag_min..correlation.lag_max + 1) |lag| {
        const value = correlation_at(correlation, @intCast(lag));

        if (value > value_best) {
            value_best = value;
            lag_best = @intCast(lag);
        }
    }

    var concentration: f32 = 0;

    for (lag_best - 2..lag_best + 3) |lag| {
        const value = correlation_at(correlation, @intCast(lag));

        concentration += value * value;
    }

    assert(value_best > -1);
    assert(concentration >= 0);

    return .{ .concentration = @sqrt(concentration), .lag = lag_best };
}

fn correlation_at(correlation: *const Correlation, lag: u32) f32 {
    assert(lag <= correlation.start);
    assert(correlation.end <= correlation.output.len);

    const window = correlation.output[correlation.start..correlation.end];
    const shifted = correlation.input[correlation.start - lag .. correlation.end - lag];
    var product: f64 = 0;

    for (window, shifted) |output, input| product += @as(f64, output) * input;

    const norm = @sqrt(energy_of(window) * energy_of(shifted));
    const result: f32 = @floatCast(product / norm);

    assert(@abs(result) <= 1.0001);

    return result;
}

test "unflagged voices add nothing to either output" {
    const choir = try testing.allocator.create(Choir);
    defer testing.allocator.destroy(choir);

    choir.init(11);

    var settings = settings_plain;

    settings.flags[2] = true;
    settings.pitch = 1;
    settings.timing = 1;
    settings.vibrato = 1;

    var prng = std.Random.DefaultPrng.init(13);
    var voices: [voices_max][frame_samples]f32 = undefined;

    for (0..24) |frame| {
        if (frame == 12) settings.flags[2] = false;

        for (&voices) |*voice| noise_fill(voice, prng.random());

        var lead_before: Stereo = undefined;
        var harmony_before: Stereo = undefined;

        stereo_noise_fill(&lead_before, prng.random());
        stereo_noise_fill(&harmony_before, prng.random());

        var lead: Stereo = undefined;
        var harmony: Stereo = undefined;

        @memcpy(&lead.left, &lead_before.left);
        @memcpy(&lead.right, &lead_before.right);
        @memcpy(&harmony.left, &harmony_before.left);
        @memcpy(&harmony.right, &harmony_before.right);
        choir.process(&settings, &voices, .{ .harmony = &harmony, .lead = &lead });

        try testing.expectEqualSlices(f32, &lead_before.left, &lead.left);
        try testing.expectEqualSlices(f32, &lead_before.right, &lead.right);

        if (frame == 6) {
            try testing.expect(!std.mem.eql(f32, &harmony_before.left, &harmony.left));
            try testing.expect(!std.mem.eql(f32, &harmony_before.right, &harmony.right));
        }

        if (frame > 12) {
            try testing.expectEqualSlices(f32, &harmony_before.left, &harmony.left);
            try testing.expectEqualSlices(f32, &harmony_before.right, &harmony.right);
        }
    }
}

test "with spread 0 a centred voice lands identically in both channels" {
    const choir = try testing.allocator.create(Choir);
    defer testing.allocator.destroy(choir);

    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);

    choir.init(17);

    var settings = settings_plain;

    settings.flags[0] = true;
    settings.pitch = 1;
    settings.singers = 16;
    settings.timing = 1;
    settings.vibrato = 1;

    var prng = std.Random.DefaultPrng.init(19);

    for (0..12) |_| {
        noise_fill(&frame.voices[0], prng.random());
        frame.process(choir, &settings);

        try testing.expectEqualSlices(f32, &frame.lead.left, &frame.lead.right);
    }

    try testing.expect(energy_of(&frame.lead.left) > 1);
}

test "with spread 1 a centred voice balances the channels and its singers span the field" {
    const choir = try testing.allocator.create(Choir);
    defer testing.allocator.destroy(choir);

    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);

    choir.init(23);

    var settings = settings_plain;

    settings.flags[1] = true;
    settings.pitch = 0.5;
    settings.spread = 1;
    settings.timing = 0.5;
    settings.vibrato = 0.5;

    var prng = std.Random.DefaultPrng.init(29);
    var energy_left: f64 = 0;
    var energy_right: f64 = 0;

    for (0..60) |index| {
        noise_fill(&frame.voices[1], prng.random());
        frame.process(choir, &settings);

        if (index < 20) continue;

        energy_left += energy_of(&frame.harmony.left);
        energy_right += energy_of(&frame.harmony.right);
    }

    const balance_db: f64 = 10 * @log10(energy_left / energy_right);

    try testing.expect(@abs(balance_db) < 1);

    for (choir.singers[1][0..settings.singers], 0..) |singer, number| {
        const angle = std.math.atan2(singer.gains.right, singer.gains.left);
        const pan = angle * (4.0 / std.math.pi) - 1;
        const step: f32 = @floatFromInt(2 * number);
        const expected = step * (1.0 / 7.0) - 1;

        try testing.expectApproxEqAbs(expected, pan, 1e-4);
    }

    try testing.expectEqual(@as(f32, 0), choir.singers[1][0].gains.right);
    try testing.expectEqual(@as(f32, 0), choir.singers[1][7].gains.left);
}

test "two and thirty-two singers sum to the level times the voice level" {
    const choir = try testing.allocator.create(Choir);
    defer testing.allocator.destroy(choir);

    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);

    for ([_]u32{ 2, 32 }) |singers| {
        var settings = settings_plain;

        settings.flags[0] = true;
        settings.level = 0.5;
        settings.pitch = 1;
        settings.singers = singers;
        settings.timing = 1;
        settings.vibrato = 1;
        choir.init(37);

        var prng = std.Random.DefaultPrng.init(31);
        var energy_input: f64 = 0;
        var energy_output: f64 = 0;

        for (0..120) |index| {
            noise_fill(&frame.voices[0], prng.random());
            frame.process(choir, &settings);

            if (index < 20) continue;

            energy_input += energy_of(&frame.voices[0]);
            energy_output += energy_of(&frame.lead.left);
        }

        const level_db: f64 = 20 * @log10(@as(f64, settings.level));
        const ratio_db: f64 = 10 * @log10(energy_output / energy_input);

        try testing.expect(@abs(ratio_db - level_db) < 3);
    }
}

test "with no pitch or vibrato variation each singer is a pure delay of the voice" {
    const choir = try testing.allocator.create(Choir);
    defer testing.allocator.destroy(choir);

    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);

    const frames: u32 = 18;
    const recording = try testing.allocator.alloc(f32, 3 * frames * frame_samples);
    defer testing.allocator.free(recording);

    const input = recording[0 .. frames * frame_samples];
    const left = recording[frames * frame_samples .. 2 * frames * frame_samples];
    const right = recording[2 * frames * frame_samples ..];
    var concentrations: [2]f32 = undefined;

    for ([_]f32{ 0, 1 }, &concentrations) |variation, *concentration| {
        var settings = settings_plain;

        settings.flags[0] = true;
        settings.pitch = variation;
        settings.singers = 2;
        settings.spread = 1;
        settings.timing = 1;
        settings.vibrato = variation;
        choir.init(43);

        var prng = std.Random.DefaultPrng.init(41);

        for (0..frames) |index| {
            const offset = index * frame_samples;

            noise_fill(&frame.voices[0], prng.random());
            frame.process(choir, &settings);
            @memcpy(input[offset..][0..frame_samples], &frame.voices[0]);
            @memcpy(left[offset..][0..frame_samples], &frame.lead.left);
            @memcpy(right[offset..][0..frame_samples], &frame.lead.right);
        }

        const channels = [_][]const f32{ left, right };

        concentration.* = 1;

        for (channels, choir.singers[0][0..2]) |channel, singer| {
            const correlation: Correlation = .{
                .end = frames * frame_samples,
                .input = input,
                .lag_max = @intFromFloat(delay_base + timing_span + 2),
                .lag_min = @intFromFloat(delay_base - 2),
                .output = channel,
                .start = 8 * frame_samples,
            };

            const peak = correlation_peak_of(&correlation);
            const lag: f64 = @floatFromInt(peak.lag);

            concentration.* = @min(concentration.*, peak.concentration);

            if (variation == 0) try testing.expect(@abs(lag - singer.delay) < 1);
        }
    }

    try testing.expect(concentrations[0] > 0.95);
    try testing.expect(concentrations[1] < 0.6);
}

test "the delay lines keep each voice while it is unflagged" {
    const choir = try testing.allocator.create(Choir);
    defer testing.allocator.destroy(choir);

    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);

    choir.init(47);

    const tone: Tone = .{ .amplitude = 0.5, .frequency_hz = 330 };
    var settings = settings_plain;

    for (0..11) |index| {
        const origin: u32 = @intCast(index * frame_samples);

        if (index == 10) settings.flags[3] = true;

        frame.voices = @splat(@splat(0));
        tone_fill(&frame.voices[3], tone, origin);

        if (index == 10) frame.voices[3] = @splat(0);

        frame.process(choir, &settings);
    }

    const tone_energy: f64 = 0.5 * frame_length * tone.amplitude * tone.amplitude;
    const floor: f64 = 0.01 * tone_energy * settings.level * settings.level;

    try testing.expect(energy_of(&frame.harmony.left) > floor);
    try testing.expect(energy_of(&frame.harmony.right) > floor);
    try testing.expectEqual(@as(f32, 0), peak_of(&frame.lead.left));
}

test "flag, singer count, and level changes fade instead of jumping" {
    const choir = try testing.allocator.create(Choir);
    defer testing.allocator.destroy(choir);

    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);

    const Change = struct {
        flags: [2]bool,
        level: f32,
        singers: u32,
    };

    const changes = [_]Change{
        .{ .flags = .{ true, false }, .level = 0.5, .singers = 8 },
        .{ .flags = .{ true, false }, .level = 0.5, .singers = 32 },
        .{ .flags = .{ true, false }, .level = 1, .singers = 32 },
        .{ .flags = .{ false, true }, .level = 1, .singers = 32 },
        .{ .flags = .{ false, true }, .level = 1, .singers = 2 },
        .{ .flags = .{ false, false }, .level = 1, .singers = 2 },
    };

    const frames_per_change: u32 = 6;
    const samples = changes.len * frames_per_change * frame_samples;
    const recording = try testing.allocator.alloc(f32, 2 * samples);
    defer testing.allocator.free(recording);

    const tone: Tone = .{ .amplitude = 0.5, .frequency_hz = 110 };
    var settings = settings_plain;

    settings.pitch = 0.5;
    settings.timing = 0.5;
    settings.vibrato = 0.5;
    choir.init(53);

    for (0..changes.len * frames_per_change) |index| {
        const change = changes[@divFloor(index, frames_per_change)];
        const origin: u32 = @intCast(index * frame_samples);

        settings.flags[0] = change.flags[0];
        settings.flags[1] = change.flags[1];
        settings.level = change.level;
        settings.singers = change.singers;
        tone_fill(&frame.voices[0], tone, origin);
        tone_fill(&frame.voices[1], tone, origin);
        frame.process(choir, &settings);
        @memcpy(recording[origin..][0..frame_samples], &frame.lead.left);
        @memcpy(recording[samples + origin ..][0..frame_samples], &frame.harmony.left);
    }

    for ([_][]const f32{ recording[0..samples], recording[samples..] }) |bus| {
        for (1..changes.len) |position| {
            const first = position * frames_per_change * frame_samples;
            const before = bus[first - frame_samples .. first];
            const switched = bus[first - 1 .. first + frame_samples];
            const after = bus[first + frame_samples .. first + 4 * frame_samples];
            const around = bus[first - frame_samples .. first + 2 * frame_samples];
            const own: f32 = @max(step_max_of(before), step_max_of(after));
            const crossing: f32 = peak_of(around) * (2.0 / frame_length);

            try testing.expect(step_max_of(switched) <= own + crossing);
        }
    }
}

test "the wander follows the exact critically damped path and never outruns its bound" {
    var follower: Follower = .{ .first = -1, .second = -1 };
    var lag_largest: f32 = 0;

    for (1..200) |frame| {
        follower_step(&follower, 1, wander_motion);

        const time: f64 = @as(f64, @floatFromInt(frame)) * frame_seconds;
        const decay: f64 = @exp(-wander_omega * time);
        const first: f64 = 1 - 2 * decay;
        const second: f64 = 1 - 2 * (1 + wander_omega * time) * decay;

        try testing.expectApproxEqAbs(first, follower.first, 1e-5);
        try testing.expectApproxEqAbs(second, follower.second, 1e-5);

        lag_largest = @max(lag_largest, follower.first - follower.second);
    }

    try testing.expect(lag_largest > 0.99 * lag_max);

    var prng = std.Random.DefaultPrng.init(59);
    const random = prng.random();
    var goal: f32 = 0;

    for (0..100_000) |_| {
        if (random.float(f32) < 0.05) goal = if (random.boolean()) 1 else -1;

        follower_step(&follower, goal, wander_motion);

        try testing.expect(@abs(follower.first - follower.second) <= lag_max + 1e-5);
    }
}

test "pitch and vibrato variation stay within their ranges in cents" {
    const choir = try testing.allocator.create(Choir);
    defer testing.allocator.destroy(choir);

    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);

    const frames: u32 = 300;
    const recording = try testing.allocator.alloc(f32, 2 * frames * frame_samples);
    defer testing.allocator.free(recording);

    const Case = struct {
        cents_max: f32,
        pitch: f32,
        vibrato: f32,
    };

    const cases = [_]Case{
        .{ .cents_max = pitch_cents_max, .pitch = 1, .vibrato = 0 },
        .{ .cents_max = vibrato_cents_max, .pitch = 0, .vibrato = 1 },
    };

    const tone: Tone = .{ .amplitude = 0.5, .frequency_hz = 1000 };

    for (cases) |case| {
        var settings = settings_plain;

        settings.flags[0] = true;
        settings.level = 1;
        settings.pitch = case.pitch;
        settings.singers = 2;
        settings.spread = 1;
        settings.timing = 0.5;
        settings.vibrato = case.vibrato;
        choir.init(61);

        for (0..frames) |index| {
            const origin: u32 = @intCast(index * frame_samples);

            tone_fill(&frame.voices[0], tone, origin);
            frame.process(choir, &settings);
            @memcpy(recording[2 * origin ..][0..frame_samples], &frame.lead.left);
            @memcpy(recording[2 * origin + frame_samples ..][0..frame_samples], &frame.lead.right);
        }

        var cents: f32 = 0;

        for (10..frames) |index| {
            const start = 2 * index * frame_samples;
            const left = recording[start .. start + frame_samples];
            const right = recording[start + frame_samples .. start + 2 * frame_samples];

            cents = @max(cents, @max(cents_max_of(left, 1000), cents_max_of(right, 1000)));
        }

        try testing.expect(cents <= case.cents_max + 0.5);
        try testing.expect(cents > 3);
    }
}

test "the lane interpolation matches the house Hermite interpolation exactly" {
    var prng = std.Random.DefaultPrng.init(67);
    const random = prng.random();

    for (0..1000) |_| {
        var rows: [lanes][4]f32 = undefined;
        var columns: [4][lanes]f32 = undefined;
        var fractions: [lanes]f32 = undefined;

        for (&rows, &fractions, 0..) |*row, *fraction, lane| {
            for (row, &columns) |*point, *column| {
                point.* = 2 * random.float(f32) - 1;
                column[lane] = point.*;
            }

            fraction.* = random.float(f32);
        }

        const points: [4]Lane = .{ columns[0], columns[1], columns[2], columns[3] };
        const results: [lanes]f32 = hermite_of(&points, &@as(Lane, fractions));

        for (rows, fractions, results) |row, fraction, result| {
            try testing.expectEqual(History.hermite(row, fraction), result);
        }
    }
}

test "a reading lands where the delay path points" {
    var prng = std.Random.DefaultPrng.init(71);
    const random = prng.random();
    const rise_max: f64 = slope_max * frame_length;

    for (0..1000) |_| {
        const start: f64 = std.math.lerp(delay_min, delay_max, random.float(f64));
        const rise: f64 = rise_max * (2 * random.float(f64) - 1);
        const end: f64 = std.math.clamp(start + rise, delay_min, delay_max);

        const segment: Segment = .{
            .end = .{ .delay = end, .slope = slope_max * (2 * random.float(f64) - 1) },
            .start = .{ .delay = start, .slope = slope_max * (2 * random.float(f64) - 1) },
        };

        const path = path_of(&segment);

        for (0..blocks) |block| {
            const first: u32 = @intCast(block * lanes);
            const reading = reading_of(&path, first);
            const places: [lanes]i32 = reading.places;
            const fractions: [lanes]f32 = reading.fraction;

            for (places, fractions, first..) |place, fraction, index| {
                const delay = path_at(&path, share_of(@intCast(index)));
                const expected = @as(f64, @floatFromInt(index)) - delay;
                const position = @as(f64, @floatFromInt(place)) + fraction;

                try testing.expectApproxEqAbs(expected, position, 1e-4);
            }
        }
    }
}

test "a block read matches a sample by sample read of the ring" {
    const line = try testing.allocator.create(Line);
    defer testing.allocator.destroy(line);

    var prng = std.Random.DefaultPrng.init(73);
    const random = prng.random();

    noise_fill(line[0..capacity], random);
    @memcpy(line[capacity..], line[0..mirror_samples]);

    for (0..20_000) |round| {
        const anchor = random.uintLessThan(u32, capacity);
        const base = random.intRangeAtMost(i32, place_min + 1, place_max - @as(i32, lanes));
        const wrap = random.uintLessThan(u32, lanes);
        const jump: i32 = if (round % 3 == 0) 0 else if (random.boolean()) 1 else -1;
        var offsets: [lanes]i32 = undefined;

        for (&offsets, 0..) |*offset, lane| {
            const shift: i32 = if (lane >= wrap) jump else 0;

            offset.* = base + @as(i32, @intCast(lane)) + shift;
        }

        const points = points_of(line, anchor, &@as(Places, offsets));
        const columns: [4][lanes]f32 = .{ points[0], points[1], points[2], points[3] };

        for (columns, 0..) |column, index| {
            for (column, offsets) |value, offset| {
                const position = @as(i64, anchor) + offset + @as(i64, @intCast(index)) - 1;
                const expected = line[@intCast(@mod(position, capacity))];

                try testing.expectEqual(expected, value);
            }
        }
    }
}

test "the vibrato phasor turns at its rate and keeps unit length" {
    var prng = std.Random.DefaultPrng.init(79);
    const random = prng.random();

    for (0..16) |_| {
        var singer = singer_of(random);
        const step = singer.vibrato_step;
        const turn: f64 = std.math.atan2(@as(f64, step.sine), @as(f64, step.cosine));
        const origin: f64 = std.math.atan2(@as(f64, singer.vibrato.sine), singer.vibrato.cosine);

        try testing.expectApproxEqAbs(singer.vibrato_omega * frame_seconds, turn, 1e-6);

        for (1..100_001) |frame| {
            vibrato_advance(&singer);

            if (@mod(frame, 1000) != 0) continue;

            const angle = origin + @as(f64, @floatFromInt(frame)) * turn;

            try testing.expectApproxEqAbs(@cos(angle), singer.vibrato.cosine, 1e-3);
            try testing.expectApproxEqAbs(@sin(angle), singer.vibrato.sine, 1e-3);
        }
    }
}

test "a pan, spread, or singer count change retargets every singer's gains" {
    const choir = try testing.allocator.create(Choir);
    defer testing.allocator.destroy(choir);

    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);

    const Layout = struct {
        pan: f32,
        singers: u32,
        spread: f32,
    };

    const layouts = [_]Layout{
        .{ .pan = 0, .singers = 8, .spread = 1 },
        .{ .pan = -0.5, .singers = 8, .spread = 0.5 },
        .{ .pan = 0.25, .singers = 4, .spread = 0.75 },
        .{ .pan = 0.25, .singers = 4, .spread = 0.75 },
        .{ .pan = 0.25, .singers = 32, .spread = 0.75 },
    };

    var prng = std.Random.DefaultPrng.init(83);
    var settings = settings_plain;

    settings.flags[2] = true;
    choir.init(89);

    for (layouts) |layout| {
        settings.pans[2] = layout.pan;
        settings.singers = layout.singers;
        settings.spread = layout.spread;
        noise_fill(&frame.voices[2], prng.random());
        frame.process(choir, &settings);

        const count: f32 = @floatFromInt(layout.singers);
        const span: f32 = count - 1;
        const magnitude_expected: f32 = Stereo.gain_max * settings.level * (1.0 / @sqrt(count));

        for (choir.singers[2][0..layout.singers], 0..) |singer, number| {
            const step: f32 = @floatFromInt(2 * number);
            const offset: f32 = (step - span) / span;
            const pan_expected = std.math.clamp(layout.pan + layout.spread * offset, -1, 1);
            const angle = std.math.atan2(singer.gains.right, singer.gains.left);
            const pan = angle * (4.0 / std.math.pi) - 1;
            const left = singer.gains.left;
            const right = singer.gains.right;
            const magnitude = @sqrt(left * left + right * right);

            try testing.expectApproxEqAbs(pan_expected, pan, 1e-4);
            try testing.expectApproxEqAbs(magnitude_expected, magnitude, 1e-5);
        }

        for (choir.singers[2][layout.singers..]) |singer| {
            try testing.expectEqual(gains_silent, singer.gains);
        }
    }
}

test "silence after a tone with the variation turned down settles the knobs to exact zero" {
    const choir = try testing.allocator.create(Choir);
    defer testing.allocator.destroy(choir);

    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);

    const tone: Tone = .{ .amplitude = 0.5, .frequency_hz = 220 };
    var settings = settings_plain;

    settings.flags[0] = true;
    settings.singers = 2;
    settings.pitch = 1;
    settings.timing = 1;
    settings.vibrato = 1;
    choir.init(97);
    frame.voices = @splat(@splat(0));

    for (0..20) |index| {
        tone_fill(&frame.voices[0], tone, @intCast(index * frame_samples));
        frame.process(choir, &settings);
    }

    try testing.expect(energy_of(&frame.lead.left) > 0);
    try testing.expectEqual(@as(f32, 1), choir.settle.pitch.second);

    settings.pitch = 0;
    settings.timing = 0;
    settings.vibrato = 0;
    frame.voices[0] = @splat(0);

    for (0..6000) |_| {
        frame.process(choir, &settings);

        const settle = choir.settle;

        try values_expect_normal(&.{ settle.pitch.first, settle.pitch.second });
        try values_expect_normal(&.{ settle.timing.first, settle.timing.second });
        try values_expect_normal(&.{ settle.vibrato.first, settle.vibrato.second });

        for (&choir.singers) |*singers| {
            for (singers) |*singer| try singer_expect_normal(singer);
        }
    }

    for ([_]Follower{ choir.settle.pitch, choir.settle.timing, choir.settle.vibrato }) |follower| {
        try testing.expectEqual(@as(f32, 0), follower.first);
        try testing.expectEqual(@as(f32, 0), follower.second);
    }

    for (&choir.singers) |*singers| {
        for (singers) |*singer| {
            try testing.expectEqual(@as(f64, 0), singer.slope);
            try testing.expectEqual(@as(f64, delay_base), singer.delay);
        }
    }

    for (&choir.lines) |*line| try testing.expectEqual(@as(f32, 0), peak_of(line));

    for ([_]*const Stereo{ &frame.lead, &frame.harmony }) |output| {
        try testing.expectEqual(@as(f32, 0), peak_of(&output.left));
        try testing.expectEqual(@as(f32, 0), peak_of(&output.right));
    }
}
