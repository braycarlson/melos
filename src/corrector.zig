const std = @import("std");

const Detector = @import("detector.zig");
const scale = @import("scale.zig");
const Track = @import("track.zig");

const assert = std.debug.assert;

const Corrector = @This();

clock: Clock,
correction: f32,
delays: [drifts_max]Drift,
detunes: [drifts_max]Drift,
glides: [harmony_voices]Glide,
note_frames: u32,
oscillator: Oscillator,
oscillators: [harmony_voices]Oscillator,
random: std.Random.DefaultPrng,
report: Report,
slow: Smoother,
target: ?i32,
voiced_frames: u32,

pub const Settings = struct {
    backing: Backing,
    bypassed: scale.Mask,
    classic: bool,
    detune_cents: i32,
    double: Double,
    enabled: bool,
    flex: f32,
    formant: bool,
    harmony: Harmony,
    humanize: f32,
    motion: Motion,
    natural_vibrato_db: f32,
    removed: scale.Mask,
    retune_ms: f32,
    temperament: scale.Temperament,
    throat: f32,
    transpose: f32,
    vibrato: Vibrato,

    pub const neutral: Settings = .{
        .backing = .neutral,
        .bypassed = 0,
        .classic = false,
        .detune_cents = 0,
        .double = .silent,
        .enabled = true,
        .flex = 0,
        .formant = true,
        .harmony = .silent,
        .humanize = 0,
        .motion = .off,
        .natural_vibrato_db = 0,
        .removed = 0,
        .retune_ms = 0,
        .temperament = .equal,
        .throat = 1,
        .transpose = 0,
        .vibrato = .none,
    };
};

pub const Backing = struct {
    glide_ms: f32,
    naturalize: f32,
    pitch_variation: f32,
    timing_variation: f32,
    vibrato: Vibrato,

    pub const neutral: Backing = .{
        .glide_ms = 0,
        .naturalize = 1,
        .pitch_variation = 0,
        .timing_variation = 0,
        .vibrato = .none,
    };
};

pub const Double = struct {
    level: f32,
    pitch_variation: f32,
    timbre: f32,
    timing_variation: f32,
    vibrato: f32,

    pub const silent: Double = .{
        .level = 0,
        .pitch_variation = 0,
        .timbre = 0,
        .timing_variation = 0,
        .vibrato = 0,
    };
};

pub const Harmony = struct {
    chord: scale.Chord,
    chord_root: scale.Key,
    degree: u32,
    intervals: [harmony_voices]i32,
    inversion: Inversion,
    levels: [harmony_voices]f32,
    mode: HarmonyMode,
    register: i32,
    spread: u32,
    throats: [harmony_voices]f32,

    pub const silent: Harmony = .{
        .chord = .major,
        .chord_root = .c_natural,
        .degree = 0,
        .intervals = @splat(0),
        .inversion = .root,
        .levels = @splat(0),
        .mode = .scale,
        .register = 3,
        .spread = 0,
        .throats = @splat(1),
    };
};

pub const HarmonyMode = enum(u2) {
    scale,
    fixed,
    chord,
    voicing,
};

pub const Inversion = enum(u2) {
    root,
    first,
    second,
    third,
};

pub const Vibrato = struct {
    amplitude: f32,
    formant: f32,
    onset_delay_ms: f32,
    onset_rate_ms: f32,
    pitch_cents: f32,
    rate_hz: f32,
    shape: Shape,
    variation: f32,

    pub const none: Vibrato = .{
        .amplitude = 0,
        .formant = 0,
        .onset_delay_ms = 0,
        .onset_rate_ms = 0,
        .pitch_cents = 0,
        .rate_hz = 5.5,
        .shape = .none,
        .variation = 0,
    };
};

pub const Shape = enum(u2) {
    none,
    sine,
    square,
    sawtooth,
};

pub const Motion = struct {
    pattern: Pattern,
    step_ms: f32,
    style: Style,
    trigger: Trigger,

    pub const off: Motion = .{
        .pattern = .off,
        .step_ms = 125,
        .style = .hard,
        .trigger = .auto,
    };
};

pub const Pattern = enum(u5) {
    off,
    arpeggio_up,
    arpeggio_down,
    trill,
    turn,
    octave,
    fifth,
    run,
    run_down,
    arpeggio_bounce,
    triad_bounce,
    octave_bounce,
    grace,
    mordent,
    fall,
    climb,
    pedal,
    skip,
    octave_echo,
    sequence,
    riff,
};

pub const Style = enum(u2) {
    hard,
    soft,
    legato,
};

pub const Trigger = enum(u2) {
    auto,
    momentary,
    latch,
};

pub const Input = struct {
    center: u64,
    estimate: Detector.Estimate,
    frozen: bool,
    key: scale.Key,
    playing: bool,
    scale: scale.Scale,
    scale_known: bool,
};

pub const Report = struct {
    correction_cents: f32,
    input_pitch: f32,
    target: ?i32,
    voiced: bool,

    pub const silent: Report = .{
        .correction_cents = 0,
        .input_pitch = 0,
        .target = null,
        .voiced = false,
    };
};

const Clock = struct {
    armed: bool,
    frames: u32,
    gap_frames: u32,
    offset: f32,
    playing: bool,
    running: bool,

    const stopped: Clock = .{
        .armed = false,
        .frames = 0,
        .gap_frames = 0,
        .offset = 0,
        .playing = false,
        .running = false,
    };

    fn step(clock: *Clock, trigger: Trigger, signal: Signal) ?f32 {
        assert(clock.frames <= std.math.maxInt(u32));
        assert(!clock.armed or !clock.running);

        const pressed = signal.playing and !clock.playing;

        clock.playing = signal.playing;
        clock.gap_frames = if (signal.voiced) 0 else clock.gap_frames +| 1;

        switch (trigger) {
            .auto => {
                clock.armed = false;

                if (clock.gap_frames >= gap_frames_reset) clock.running = false;

                if (!clock.running) {
                    if (signal.voiced) clock.start();
                }
            },
            .momentary => {
                clock.armed = false;

                if (!signal.playing) clock.running = false;
                if (pressed) clock.start();
            },
            .latch => {
                if (!signal.playing) clock.running = false;
                if (!signal.playing) clock.armed = false;
                if (pressed) clock.armed = true;

                if (clock.armed) {
                    if (signal.voiced) clock.start();
                }
            },
        }

        if (!clock.running) return null;

        const result = elapsed_ms_of(clock.frames);

        clock.frames +|= 1;

        assert(result >= 0);

        return result;
    }

    fn start(clock: *Clock) void {
        assert(clock.frames <= std.math.maxInt(u32));
        assert(clock.gap_frames <= std.math.maxInt(u32));

        clock.armed = false;
        clock.frames = 0;
        clock.running = true;
    }

    fn glide(clock: *Clock, offset: f32, style: Style) f32 {
        assert(std.math.isFinite(offset));
        assert(std.math.isFinite(clock.offset));

        clock.offset += alpha_of(style_ms.get(style)) * (offset - clock.offset);

        return clock.offset;
    }
};

const Signal = struct {
    playing: bool,
    voiced: bool,
};

const Drift = struct {
    frames_left: u32,
    goal: f32,
    value: f32,

    const still: Drift = .{ .frames_left = 0, .goal = 0, .value = 0 };

    fn step(drift: *Drift, random: std.Random) f32 {
        assert(@abs(drift.value) <= 1);
        assert(@abs(drift.goal) <= 1);

        if (drift.frames_left == 0) {
            drift.goal = random.float(f32) * 2 - 1;
            drift.frames_left = 30 + random.uintLessThan(u32, 50);
        }

        drift.frames_left -= 1;
        drift.value += (drift.goal - drift.value) * drift_rate;

        return drift.value;
    }
};

const Glide = struct {
    pitch: f32,
    valid: bool,

    const empty: Glide = .{ .pitch = 0, .valid = false };

    fn toward(glide: *Glide, approach: Approach) f32 {
        assert(std.math.isFinite(approach.target));
        assert(approach.alpha > 0);
        assert(approach.alpha <= 1);

        if (glide.valid) {
            glide.pitch += approach.alpha * (approach.target - glide.pitch);
        } else {
            glide.pitch = approach.target;
            glide.valid = true;
        }

        return glide.pitch;
    }
};

const Approach = struct {
    alpha: f32,
    target: f32,
};

const Oscillator = struct {
    depth_scale: f32,
    phase: f32,
    rate_scale: f32,

    const rest: Oscillator = .{ .depth_scale = 1, .phase = 0, .rate_scale = 1 };
};

const Smoother = struct {
    stages: [2]f32,

    const rest: Smoother = .{ .stages = .{ 0, 0 } };

    fn reset(smoother: *Smoother, value: f32) void {
        assert(std.math.isFinite(value));
        assert(smoother.stages.len == 2);

        smoother.stages = .{ value, value };
    }

    fn step(smoother: *Smoother, value: f32) f32 {
        assert(std.math.isFinite(value));
        assert(natural_cutoff_hz > 0);

        const rate: f32 = 1.0 / frame_seconds;
        const coefficient: f32 = 1 - @exp(-std.math.tau * natural_cutoff_hz / rate);

        smoother.stages[0] += coefficient * (value - smoother.stages[0]);
        smoother.stages[1] += coefficient * (smoother.stages[0] - smoother.stages[1]);

        assert(std.math.isFinite(smoother.stages[1]));

        return smoother.stages[1];
    }
};

const Wobble = struct {
    formant: f32,
    gain: f32,
    pitch: f32,

    const flat: Wobble = .{ .formant = 1, .gain = 1, .pitch = 0 };
};

const Lead = struct {
    formant: f32,
    frequency: f32,
    gain: f32,
    note: f32,
    pitch: f32,
    target: ?i32,
};

pub const harmony_voices: u32 = 4;
pub const double_voice: u32 = harmony_voices + 1;
pub const drifts_max: u32 = harmony_voices + 1;
pub const degree_max: u32 = 7;
pub const delay_ms_max: f32 = 30;
pub const double_detune_semitones: f32 = 0.15;
pub const frame_seconds: f32 = 0.01;
pub const humanize_detune_semitones: f32 = 0.12;
pub const register_max: i32 = 5;
pub const register_min: i32 = 1;
pub const sample_rate: u32 = 48000;
pub const spread_max: u32 = 3;
pub const timbre_octaves: f32 = 0.25;
const degrees_max: u32 = 16;
const double_drift: u32 = harmony_voices;
const drift_rate: f32 = 0.04;
const flex_zone_max: f32 = 0.5;
const flex_zone_min: f32 = 0.05;
const frame_ms: u32 = 10;
const gap_frames_reset: u32 = 10;
const humanize_retune_ms: f32 = 150;
const humanize_span_ms: f32 = 280;
const humanize_start_ms: f32 = 120;
const hysteresis: f32 = 0.08;
const natural_cutoff_hz: f32 = 3;
const reference_hz: f32 = 440;
const reference_note: f32 = 69;
const retune_share: f32 = 0.5;
const tonic_note: i32 = 60;

const style_ms = std.EnumArray(Style, f32).init(.{
    .hard = 0,
    .soft = 30,
    .legato = 90,
});

const patterns = std.EnumArray(Pattern, []const Degree).init(.{
    .off = &.{.{}},
    .arpeggio_up = &.{ .{}, .{ .steps = 2 }, .{ .steps = 4 }, .{ .octaves = 1 } },
    .arpeggio_down = &.{ .{}, .{ .steps = -3 }, .{ .steps = -5 }, .{ .octaves = -1 } },
    .trill = &.{ .{}, .{ .steps = 1 } },
    .turn = &.{ .{}, .{ .steps = 1 }, .{}, .{ .steps = -1 } },
    .octave = &.{ .{}, .{ .octaves = 1 } },
    .fifth = &.{ .{}, .{ .steps = 4 } },
    .run = &.{
        .{},
        .{ .steps = 1 },
        .{ .steps = 2 },
        .{ .steps = 3 },
        .{ .steps = 4 },
        .{ .steps = 5 },
        .{ .steps = 6 },
        .{ .octaves = 1 },
    },
    .run_down = &.{
        .{},
        .{ .steps = -1 },
        .{ .steps = -2 },
        .{ .steps = -3 },
        .{ .steps = -4 },
        .{ .steps = -5 },
        .{ .steps = -6 },
        .{ .octaves = -1 },
    },
    .arpeggio_bounce = &.{
        .{},
        .{ .steps = 2 },
        .{ .steps = 4 },
        .{ .octaves = 1 },
        .{ .steps = 4 },
        .{ .steps = 2 },
    },
    .triad_bounce = &.{ .{}, .{ .steps = 2 }, .{ .steps = 4 }, .{ .steps = 2 } },
    .octave_bounce = &.{ .{ .length = 2 }, .{ .octaves = 1 }, .{} },
    .grace = &.{ .{ .steps = 1 }, .{ .length = 3 } },
    .mordent = &.{ .{}, .{ .steps = 1 }, .{ .length = 2 } },
    .fall = &.{
        .{ .length = 4 },
        .{ .steps = -1 },
        .{ .steps = -2 },
        .{ .steps = -3 },
        .{ .steps = -4 },
    },
    .climb = &.{
        .{},
        .{ .steps = 1 },
        .{ .steps = 2 },
        .{ .steps = 3 },
        .{ .length = 4, .steps = 4 },
    },
    .pedal = &.{ .{ .length = 3 }, .{ .steps = 4 } },
    .skip = &.{
        .{},
        .{ .steps = 2 },
        .{ .steps = 1 },
        .{ .steps = 3 },
        .{ .steps = 2 },
        .{ .steps = 4 },
        .{ .steps = 3 },
        .{ .steps = 1 },
    },
    .octave_echo = &.{ .{}, .{ .octaves = 1 }, .{}, .{ .octaves = -1 } },
    .sequence = &.{
        .{},
        .{ .steps = 1 },
        .{ .steps = 2 },
        .{ .steps = 1 },
        .{ .steps = 2 },
        .{ .steps = 3 },
        .{ .steps = 2 },
        .{ .steps = 3 },
        .{ .steps = 4 },
    },
    .riff = &.{
        .{},
        .{ .steps = 2 },
        .{ .length = 2, .steps = 4 },
        .{ .steps = 2 },
        .{ .steps = 1 },
        .{ .length = 2 },
    },
});

const Degree = struct {
    length: u32 = 1,
    octaves: i32 = 0,
    steps: i32 = 0,
};

const Step = struct {
    elapsed_ms: ?f32,
    pattern: Pattern,
    pitch: f32,
    tuning: *const scale.Tuning,
};

const Moment = struct {
    elapsed_ms: ?f32,
    pattern: Pattern,
    step_ms: f32,
};

const Fill = struct {
    entry: *Track.Entry,
    frequency_input: f32,
    frozen: bool,
    key: scale.Key,
    note: f32,
    scale_known: bool,
    settings: *const Settings,
    source: f32,
    target: ?i32,
    tuning: *const scale.Tuning,
};

const Parts = struct {
    entry: *Track.Entry,
    frequency_input: f32,
    input: *const Input,
    lead: *const Lead,
    pitch_input: f32,
    settings: *const Settings,
    tuning: *const scale.Tuning,
};

const Place = struct {
    key: scale.Key,
    mask: scale.Mask,
};

const Tones = struct {
    classes: [tones_max]u4,
    count: u32,
    mask: scale.Mask,

    const tones_max: u32 = 4;
    const empty: Tones = .{ .classes = @splat(0), .count = 0, .mask = 0 };

    fn add(tones: *Tones, note: i32) void {
        assert(tones.count < tones_max);
        assert(note >= scale.note_min);

        const class = scale.class_of(note);
        const bit = @as(scale.Mask, 1) << class;

        if (tones.mask & bit != 0) return;

        tones.classes[tones.count] = class;
        tones.count += 1;
        tones.mask |= bit;

        assert(@popCount(tones.mask) == tones.count);
    }
};

comptime {
    assert(harmony_voices == 4);
    assert(double_voice + 1 == Track.voices_max);
    assert(flex_zone_min < flex_zone_max);
    assert(drift_rate > 0);
    assert(drift_rate < 1);
    assert(register_min < register_max);

    for (std.enums.values(Pattern)) |pattern| {
        const degrees = patterns.get(pattern);

        assert(degrees.len > 0);
        assert(degrees.len <= degrees_max);

        for (degrees) |degree| assert(degree.length > 0);
    }
}

pub fn init(corrector: *Corrector, seed: u64) void {
    assert(seed != 0);
    assert(harmony_voices > 0);

    corrector.clock = .stopped;
    corrector.correction = 0;
    corrector.delays = @splat(.still);
    corrector.detunes = @splat(.still);
    corrector.glides = @splat(.empty);
    corrector.note_frames = 0;
    corrector.oscillator = .rest;
    corrector.random = .init(seed);
    corrector.report = .silent;
    corrector.slow = .rest;
    corrector.target = null;
    corrector.voiced_frames = 0;

    const random = corrector.random.random();

    for (&corrector.oscillators) |*oscillator| {
        oscillator.* = .{
            .depth_scale = 1,
            .phase = random.float(f32),
            .rate_scale = 1 + 0.1 * (random.float(f32) * 2 - 1),
        };
    }

    assert(corrector.clock.offset == 0);
}

pub fn delay_samples(corrector: *const Corrector, drift: u32, amount: f32) f64 {
    assert(drift < drifts_max);
    assert(amount >= 0);

    const value: f32 = corrector.delays[drift].value + 1;
    const share: f32 = value / 2;
    const rate: f32 = @floatFromInt(sample_rate);
    const result: f64 = share * amount * delay_ms_max * 0.001 * rate;

    assert(result >= 0);

    return result;
}

pub fn moving(corrector: *const Corrector) bool {
    assert(corrector.clock.frames <= std.math.maxInt(u32));
    assert(!corrector.clock.armed or !corrector.clock.running);

    return corrector.clock.running;
}

pub fn update(corrector: *Corrector, settings: *const Settings, input: Input) Track.Entry {
    assert(settings.throat > 0);
    assert(input.center > 0);
    assert(!input.estimate.voiced or input.estimate.period > 0);

    var entry = Track.Entry.silent;

    entry.center = input.center;

    for (&corrector.delays, &corrector.detunes) |*delay, *detune| {
        _ = delay.step(corrector.random.random());
        _ = detune.step(corrector.random.random());
    }

    const signal: Signal = .{ .playing = input.playing, .voiced = input.estimate.voiced };
    const elapsed_ms = corrector.clock.step(settings.motion.trigger, signal);

    if (!input.estimate.voiced) {
        corrector.unvoiced(input.frozen);

        return entry;
    }

    const frequency_input = @as(f32, @floatFromInt(sample_rate)) / input.estimate.period;
    const pitch_input = pitch_of(frequency_input);
    const tuning = tuning_of(settings, input);

    const lead = corrector.lead_update(settings, &.{
        .elapsed_ms = elapsed_ms,
        .pattern = if (input.scale_known) settings.motion.pattern else .off,
        .pitch = pitch_input,
        .tuning = &tuning,
    });

    entry.voiced = true;
    entry.period = input.estimate.period;

    if (settings.enabled) {
        entry.frequencies[0] = lead.frequency;
        entry.formants[0] = lead.formant;
        entry.gains[0] = lead.gain;
    }

    const fill = fill_of(&.{
        .entry = &entry,
        .frequency_input = frequency_input,
        .input = &input,
        .lead = &lead,
        .pitch_input = pitch_input,
        .settings = settings,
        .tuning = &tuning,
    });

    corrector.harmony_fill(&fill);
    corrector.double_fill(&fill);

    corrector.report = .{
        .correction_cents = std.math.clamp(corrector.correction * 100, -100, 100),
        .input_pitch = pitch_input,
        .target = lead.target,
        .voiced = true,
    };

    return entry;
}

fn unvoiced(corrector: *Corrector, frozen: bool) void {
    assert(corrector.voiced_frames <= std.math.maxInt(u32));
    assert(@abs(corrector.correction) < 100);

    corrector.clock.offset = 0;
    corrector.correction = 0;
    corrector.note_frames = 0;
    corrector.oscillator = .rest;
    corrector.report = .silent;
    corrector.target = null;
    corrector.voiced_frames = 0;

    if (!frozen) corrector.glides = @splat(.empty);
}

fn tuning_of(settings: *const Settings, input: Input) scale.Tuning {
    assert(@abs(settings.detune_cents) <= 100);
    assert(@backingInt(input.key) < scale.pitch_classes);

    const result: scale.Tuning = .{
        .mask = scale.mask_of(input.scale, input.key) & ~settings.removed,
        .offsets = scale.offsets_of(settings.temperament, input.key, settings.detune_cents),
    };

    assert(result.mask & settings.removed == 0);

    return result;
}

fn lead_update(corrector: *Corrector, settings: *const Settings, step: *const Step) Lead {
    assert(std.math.isFinite(step.pitch));
    assert(settings.flex >= 0);
    assert(settings.motion.step_ms > 0);

    const tuning = step.tuning;
    const onset = corrector.voiced_frames == 0;
    const shaped = corrector.natural(settings, step.pitch, onset);
    const previous = if (onset) null else corrector.target;

    const target = scale.nearest(tuning, .{
        .hysteresis = hysteresis,
        .pitch = shaped,
        .previous = previous,
    });

    if (onset) {
        corrector.note_frames = 0;
        corrector.correction = 0;
    } else {
        if (target != corrector.target) corrector.note_frames = 0;
    }

    const elapsed_ms = elapsed_ms_of(corrector.note_frames);
    const desired = desired_of(settings, tuning, target, shaped);
    const alpha = retune_alpha(settings, elapsed_ms);

    corrector.correction += alpha * (desired - corrector.correction);
    corrector.target = target;

    const random = corrector.random.random();
    const wobble = oscillator_step(&corrector.oscillator, random, &settings.vibrato, elapsed_ms);

    const moment: Moment = .{
        .elapsed_ms = step.elapsed_ms,
        .pattern = step.pattern,
        .step_ms = settings.motion.step_ms,
    };

    const goal = motion_offset(moment, tuning, target);
    const moved = corrector.clock.glide(goal, settings.motion.style);
    const offset = settings.transpose + moved;
    const pitch_out = shaped + corrector.correction + offset + wobble.pitch;
    const frequency: f32 = frequency_of(pitch_out);
    const ratio: f32 = frequency / frequency_of(step.pitch);
    const follows = settings.classic or !settings.formant;
    const formant = if (follows) ratio * wobble.formant else wobble.formant / settings.throat;

    corrector.note_frames +|= 1;
    corrector.voiced_frames +|= 1;

    const result: Lead = .{
        .formant = formant,
        .frequency = frequency,
        .gain = wobble.gain,
        .note = if (target) |note| tuning.pitch_of(note) + offset else pitch_out,
        .pitch = pitch_out,
        .target = target,
    };

    assert(result.frequency > 0);
    assert(result.formant > 0);

    return result;
}

fn natural(corrector: *Corrector, settings: *const Settings, pitch: f32, onset: bool) f32 {
    assert(std.math.isFinite(pitch));
    assert(@abs(settings.natural_vibrato_db) <= 12);

    if (onset) corrector.slow.reset(pitch);

    const slow = corrector.slow.step(pitch);

    if (settings.classic) return pitch;
    if (settings.natural_vibrato_db == 0) return pitch;

    const gain = std.math.pow(f32, 10, settings.natural_vibrato_db / 20);
    const result = slow + gain * (pitch - slow);

    assert(std.math.isFinite(result));

    return result;
}

fn desired_of(
    settings: *const Settings,
    tuning: *const scale.Tuning,
    target: ?i32,
    pitch: f32,
) f32 {
    assert(std.math.isFinite(pitch));
    assert(settings.flex <= 1);

    if (target) |note| assert(tuning.allowed(note));

    const note = target orelse return 0;

    if (scale.contains(settings.bypassed, note)) return 0;

    const difference: f32 = tuning.pitch_of(note) - pitch;

    assert(@abs(difference) <= scale.pitch_classes);

    if (settings.classic) return difference;
    if (settings.flex <= 0) return difference;

    const zone: f32 = flex_zone_max - (flex_zone_max - flex_zone_min) * settings.flex;
    const share: f32 = @abs(difference) / zone;

    if (share >= 1) return 0;

    const strength = (1 - share * share) * (1 - share * share);
    const result = strength * difference;

    assert(@abs(result) <= @abs(difference));

    return result;
}

fn retune_alpha(settings: *const Settings, elapsed_ms: f32) f32 {
    assert(settings.retune_ms >= 0);
    assert(elapsed_ms >= 0);

    const past: f32 = elapsed_ms - humanize_start_ms;
    const held: f32 = past / humanize_span_ms;
    const sustain = std.math.clamp(held, 0, 1);
    const humanizing = settings.humanize * humanize_retune_ms * sustain;
    const humanized: f32 = if (settings.classic) 0 else humanizing;
    const milliseconds: f32 = settings.retune_ms * retune_share + humanized;
    const seconds: f32 = milliseconds / 1000;

    if (seconds <= 0) return 1;

    const result: f32 = 1 - @exp(-frame_seconds / seconds);

    assert(result > 0);
    assert(result <= 1);

    return result;
}

fn oscillator_step(
    oscillator: *Oscillator,
    random: std.Random,
    vibrato: *const Vibrato,
    elapsed_ms: f32,
) Wobble {
    assert(vibrato.rate_hz > 0);
    assert(elapsed_ms >= 0);

    if (vibrato.shape == .none) return .flat;

    const envelope = onset_envelope(vibrato, elapsed_ms);
    const swing = shape_value(vibrato.shape, oscillator.phase) * oscillator.depth_scale;
    const value: f32 = swing * envelope;

    oscillator.phase += vibrato.rate_hz * oscillator.rate_scale * frame_seconds;

    if (oscillator.phase >= 1) {
        oscillator.phase -= @floor(oscillator.phase);
        oscillator.rate_scale = 1 + vibrato.variation * 0.25 * (random.float(f32) * 2 - 1);
        oscillator.depth_scale = 1 + vibrato.variation * 0.5 * (random.float(f32) * 2 - 1);
    }

    const result: Wobble = .{
        .formant = std.math.exp2(vibrato.formant * value / 12),
        .gain = @max(0, 1 + 0.5 * vibrato.amplitude * value),
        .pitch = vibrato.pitch_cents / 100 * value,
    };

    assert(result.formant > 0);
    assert(oscillator.phase < 1);

    return result;
}

fn elapsed_ms_of(frames: u32) f32 {
    assert(frame_ms == 10);

    const result: f32 = @floatFromInt(@as(u64, frames) * frame_ms);

    assert(result >= @as(f32, @floatFromInt(frames)));

    return result;
}

fn onset_envelope(vibrato: *const Vibrato, elapsed_ms: f32) f32 {
    assert(vibrato.onset_delay_ms >= 0);
    assert(elapsed_ms >= 0);

    if (elapsed_ms < vibrato.onset_delay_ms) return 0;
    if (vibrato.onset_rate_ms <= 0) return 1;

    const progress = (elapsed_ms - vibrato.onset_delay_ms) / vibrato.onset_rate_ms;
    const result = std.math.clamp(progress, 0, 1);

    assert(result >= 0);

    return result;
}

fn shape_value(shape: Shape, phase: f32) f32 {
    assert(phase >= 0);
    assert(phase < 1);

    const result: f32 = switch (shape) {
        .none => 0,
        .sine => @sin(std.math.tau * phase),
        .square => if (phase < 0.5) 1 else -1,
        .sawtooth => 2 * phase - 1,
    };

    assert(@abs(result) <= 1);

    return result;
}

fn alpha_of(time_ms: f32) f32 {
    assert(time_ms >= 0);
    assert(std.math.isFinite(time_ms));

    if (time_ms <= 0) return 1;

    const result: f32 = 1 - @exp(-@as(f32, @floatFromInt(frame_ms)) / time_ms);

    assert(result > 0);
    assert(result <= 1);

    return result;
}

fn motion_offset(moment: Moment, tuning: *const scale.Tuning, target: ?i32) f32 {
    assert(moment.step_ms > 0);
    assert(@popCount(tuning.mask) <= scale.pitch_classes);

    if (target) |note| assert(tuning.allowed(note));
    if (moment.pattern == .off) return 0;

    const elapsed_ms = moment.elapsed_ms orelse return 0;
    const note = target orelse return 0;
    const degree = degree_at(patterns.get(moment.pattern), elapsed_ms / moment.step_ms);
    const size: i32 = @popCount(tuning.mask);
    const span = degree.steps + degree.octaves * size;
    const steps = std.math.clamp(span, -scale.steps_max, scale.steps_max);
    const moved = scale.step(tuning.mask, .{ .note = note, .steps = steps });
    const result = tuning.pitch_of(moved) - tuning.pitch_of(note);

    assert(std.math.isFinite(result));

    return result;
}

fn degree_at(degrees: []const Degree, steps_done: f32) Degree {
    assert(degrees.len > 0);
    assert(degrees.len <= degrees_max);
    assert(steps_done >= 0);

    var total: u32 = 0;

    for (degrees) |degree| total += degree.length;

    const position: u32 = @as(u32, @intFromFloat(@floor(steps_done))) % total;
    var start: u32 = 0;

    for (degrees[0 .. degrees.len - 1]) |degree| {
        if (position < start + degree.length) return degree;

        start += degree.length;
    }

    assert(position >= start);
    assert(position < total);

    return degrees[degrees.len - 1];
}

fn fill_of(parts: *const Parts) Fill {
    assert(parts.frequency_input > 0);
    assert(std.math.isFinite(parts.pitch_input));

    const enabled = parts.settings.enabled;
    const source = if (enabled) parts.lead.pitch else parts.pitch_input;
    const plain = if (parts.lead.target) |note| parts.tuning.pitch_of(note) else source;

    const result: Fill = .{
        .entry = parts.entry,
        .frequency_input = parts.frequency_input,
        .frozen = parts.input.frozen,
        .key = parts.input.key,
        .note = if (enabled) parts.lead.note else plain,
        .scale_known = parts.input.scale_known,
        .settings = parts.settings,
        .source = source,
        .target = parts.lead.target,
        .tuning = parts.tuning,
    };

    assert(std.math.isFinite(result.note));

    return result;
}

fn harmony_fill(corrector: *Corrector, fill: *const Fill) void {
    assert(fill.frequency_input > 0);
    assert(std.math.isFinite(fill.source));

    const harmony = &fill.settings.harmony;
    const backing = &fill.settings.backing;
    const alpha = alpha_of(backing.glide_ms);
    const deviation = if (fill.frozen) 0 else fill.source - fill.note;
    const notes = notes_of(harmony, fill);
    const waiting = waits(harmony, fill.scale_known);
    const follows = fill.settings.classic or !fill.settings.formant;
    const elapsed_ms = elapsed_ms_of(corrector.note_frames);

    for (0..harmony_voices) |index| {
        const level = if (waiting) 0 else harmony.levels[index];
        const glide = &corrector.glides[index];

        if (level <= 0) {
            if (!fill.frozen) glide.* = .empty;

            continue;
        }

        const held = fill.frozen and glide.valid;
        const approach: Approach = .{ .alpha = alpha, .target = notes[index] };
        const base = if (held) glide.pitch else glide.toward(approach);
        const drift = corrector.detunes[index].value * backing.pitch_variation;
        const oscillator = &corrector.oscillators[index];
        const random = corrector.random.random();
        const wobble = oscillator_step(oscillator, random, &backing.vibrato, elapsed_ms);
        const detune = drift * humanize_detune_semitones + wobble.pitch;
        const pitch = base + backing.naturalize * deviation + detune;
        const frequency = frequency_of(pitch);
        const throat = harmony.throats[index];
        const formant = if (follows) frequency / fill.frequency_input else 1.0 / throat;

        fill.entry.frequencies[index + 1] = frequency;
        fill.entry.formants[index + 1] = formant;
        fill.entry.gains[index + 1] = level * wobble.gain;
    }

    for (fill.entry.gains) |gain| assert(gain >= 0);
}

fn waits(harmony: *const Harmony, scale_known: bool) bool {
    assert(harmony.degree <= degree_max);
    assert(harmony.spread <= spread_max);

    if (scale_known) return false;

    return switch (harmony.mode) {
        .scale => true,
        .voicing => harmony.degree > 0,
        .fixed, .chord => false,
    };
}

fn notes_of(harmony: *const Harmony, fill: *const Fill) [harmony_voices]f32 {
    assert(std.math.isFinite(fill.note));
    assert(@popCount(fill.tuning.mask) <= scale.pitch_classes);

    var result: [harmony_voices]f32 = undefined;

    if (harmony.mode == .voicing) {
        const voicing = voicing_of(harmony, .{ .key = fill.key, .mask = fill.tuning.mask });

        for (&result, voicing) |*pitch, note| pitch.* = fill.tuning.pitch_of(note);

        return result;
    }

    for (&result, 0..) |*pitch, index| {
        pitch.* = fill.note + harmony_offset(harmony, fill.tuning, fill.target, index);
    }

    return result;
}

fn harmony_offset(
    harmony: *const Harmony,
    tuning: *const scale.Tuning,
    target: ?i32,
    index: usize,
) f32 {
    assert(index < harmony_voices);
    assert(@abs(harmony.intervals[index]) <= scale.steps_max);

    if (target) |note| assert(tuning.allowed(note));

    const interval = harmony.intervals[index];
    const fixed: f32 = @floatFromInt(interval);

    assert(@abs(fixed) <= scale.steps_max);

    if (harmony.mode == .fixed) return fixed;

    const note = target orelse return fixed;

    const mask = switch (harmony.mode) {
        .scale => tuning.mask,
        .chord => scale.chord_mask_of(harmony.chord, harmony.chord_root),
        .fixed, .voicing => unreachable,
    };

    const moved = scale.step(mask, .{ .note = note, .steps = interval });
    const result = tuning.pitch_of(moved) - tuning.pitch_of(note);

    assert(std.math.isFinite(result));

    return result;
}

fn voicing_of(harmony: *const Harmony, place: Place) [harmony_voices]i32 {
    assert(harmony.register >= register_min);
    assert(harmony.register <= register_max);
    assert(harmony.spread <= spread_max);
    assert(@backingInt(place.key) < scale.pitch_classes);

    const tones = tones_of(harmony, place);
    const inversion = @min(@as(u32, @backingInt(harmony.inversion)), tones.count - 1);
    const bass: i32 = 12 * (harmony.register + 1) + @as(i32, tones.classes[inversion]);
    const steps: i32 = @intCast(1 + harmony.spread);
    var note = bass;
    var result: [harmony_voices]i32 = undefined;

    for (&result) |*slot| {
        slot.* = note;
        note = scale.step(tones.mask, .{ .note = note, .steps = steps });
    }

    assert(result[0] == bass);

    for (result[1..], result[0 .. harmony_voices - 1]) |upper, lower| assert(upper >= lower);

    return result;
}

fn tones_of(harmony: *const Harmony, place: Place) Tones {
    assert(harmony.degree <= degree_max);
    assert(@backingInt(place.key) < scale.pitch_classes);

    const size: u32 = @popCount(scale.chord_mask_of(harmony.chord, .c_natural));
    var result = Tones.empty;

    if (chord_rooted(harmony, place)) {
        const mask = scale.chord_mask_of(harmony.chord, harmony.chord_root);
        var note: i32 = tonic_note + @as(i32, @backingInt(harmony.chord_root));

        for (0..size) |_| {
            result.add(note);
            note = scale.step(mask, .{ .note = note, .steps = 1 });
        }
    } else {
        const tonic: i32 = tonic_note + @as(i32, @backingInt(place.key));
        const present = scale.contains(place.mask, tonic);
        const next = scale.step(place.mask, .{ .note = tonic, .steps = 1 });
        const first = if (present) tonic else next;
        const degree: i32 = @intCast(harmony.degree - 1);
        const root = scale.step(place.mask, .{ .note = first, .steps = degree });

        for (0..size) |third| {
            const steps: i32 = @intCast(2 * third);

            result.add(scale.step(place.mask, .{ .note = root, .steps = steps }));
        }
    }

    assert(result.count > 0);
    assert(result.count <= size);

    return result;
}

fn chord_rooted(harmony: *const Harmony, place: Place) bool {
    assert(harmony.degree <= degree_max);
    assert(@backingInt(place.key) < scale.pitch_classes);

    if (harmony.degree == 0) return true;

    return place.mask == 0;
}

fn double_fill(corrector: *Corrector, fill: *const Fill) void {
    assert(fill.frequency_input > 0);
    assert(std.math.isFinite(fill.source));

    const double = &fill.settings.double;

    if (double.level <= 0) return;

    const drift = corrector.detunes[double_drift].value * double.pitch_variation;
    const deviation = fill.source - fill.note;
    const pitch = fill.source + double.vibrato * deviation + drift * double_detune_semitones;
    const frequency = frequency_of(pitch);
    const throat = fill.settings.throat * std.math.exp2(timbre_octaves * double.timbre);
    const follows = fill.settings.classic or !fill.settings.formant;
    const formant = if (follows) frequency / fill.frequency_input else 1.0 / throat;

    fill.entry.frequencies[double_voice] = frequency;
    fill.entry.formants[double_voice] = formant;
    fill.entry.gains[double_voice] = double.level;

    assert(fill.entry.formants[double_voice] > 0);
}

pub fn pitch_of(frequency: f32) f32 {
    assert(frequency > 0);
    assert(std.math.isFinite(frequency));

    const ratio: f32 = frequency / reference_hz;
    const result: f32 = reference_note + 12 * std.math.log2(ratio);

    assert(std.math.isFinite(result));

    return result;
}

pub fn frequency_of(pitch: f32) f32 {
    assert(std.math.isFinite(pitch));
    assert(pitch > -60);

    const semitones: f32 = pitch - reference_note;
    const octaves: f32 = semitones / 12;
    const result: f32 = reference_hz * std.math.exp2(octaves);

    assert(result > 0);

    return result;
}

const testing = std.testing;

fn voiced_input(center: u64, frequency: f32) Input {
    assert(center > 0);
    assert(frequency > 0);

    const period: f32 = @as(f32, @floatFromInt(sample_rate)) / frequency;

    return .{
        .center = center,
        .estimate = .{ .aperiodicity = 0.05, .period = period, .voiced = true },
        .frozen = false,
        .key = .c_natural,
        .playing = false,
        .scale = .major,
        .scale_known = true,
    };
}

fn silent_input(center: u64) Input {
    assert(center > 0);
    assert(Detector.Estimate.silent.period == 0);

    return .{
        .center = center,
        .estimate = .silent,
        .frozen = false,
        .key = .c_natural,
        .playing = false,
        .scale = .major,
        .scale_known = true,
    };
}

fn run(corrector: *Corrector, settings: *const Settings, frequency: f32, frames: u32) Track.Entry {
    assert(frequency > 0);
    assert(frames > 0);

    var entry = Track.Entry.silent;

    for (0..frames) |index| {
        entry = corrector.update(settings, voiced_input(480 * (index + 1), frequency));
    }

    return entry;
}

fn cents_of(entry: *const Track.Entry, voice: u32, pitch: f32) f32 {
    assert(voice < Track.voices_max);
    assert(std.math.isFinite(pitch));
    assert(entry.frequencies[voice] > 0);

    const result = 100 * (pitch_of(entry.frequencies[voice]) - pitch);

    assert(std.math.isFinite(result));

    return result;
}

const Sweep = struct {
    corrector: Corrector,
    frames: u64,

    fn open(sweep: *Sweep) void {
        assert(Track.voices_max == 6);
        assert(harmony_voices == 4);

        sweep.corrector.init(1);
        sweep.frames = 0;
    }

    fn next(sweep: *Sweep, settings: *const Settings, input: Input) Track.Entry {
        assert(settings.motion.step_ms > 0);
        assert(input.estimate.period >= 0);
        assert(sweep.frames < 1_000_000);

        sweep.frames += 1;

        var moved = input;

        moved.center = 480 * sweep.frames;

        return sweep.corrector.update(settings, moved);
    }

    fn lead(sweep: *Sweep, settings: *const Settings, input: Input) f32 {
        assert(input.estimate.voiced);
        assert(settings.motion.step_ms > 0);

        const entry = sweep.next(settings, input);
        const result = pitch_of(entry.frequencies[0]);

        assert(std.math.isFinite(result));

        return result;
    }
};

test "a fast retune lands a flat note on the scale note at once, and a slow one glides there" {
    var corrector: Corrector = undefined;
    var settings = Settings.neutral;
    const flat = frequency_of(64 - 0.3);

    corrector.init(1);

    const instant = corrector.update(&settings, voiced_input(480, flat));

    try testing.expect(@abs(cents_of(&instant, 0, 64)) < 0.5);

    settings.retune_ms = 200;
    corrector.init(1);

    const early = corrector.update(&settings, voiced_input(480, flat));
    const later = run(&corrector, &settings, flat, 100);

    try testing.expect(@abs(cents_of(&early, 0, 64)) > 20);
    try testing.expect(@abs(cents_of(&later, 0, 64)) < 1);
}

test "a note between two scale notes moves to the nearer, and a removed note is never a target" {
    var corrector: Corrector = undefined;
    var settings = Settings.neutral;

    corrector.init(1);

    const sharp_f = run(&corrector, &settings, frequency_of(66.2), 3);

    try testing.expect(@abs(cents_of(&sharp_f, 0, 67)) < 0.5);

    settings.removed = 1 << 7;
    corrector.init(1);

    const without_g = run(&corrector, &settings, frequency_of(66.8), 3);

    try testing.expect(@abs(cents_of(&without_g, 0, 65)) < 0.5);
}

test "a bypassed note passes untouched, and flex-tune spares a far note but tunes a close one" {
    var corrector: Corrector = undefined;
    var settings = Settings.neutral;

    settings.bypassed = 1 << 4;
    corrector.init(1);

    const bypassed = run(&corrector, &settings, frequency_of(63.8), 3);

    try testing.expect(@abs(cents_of(&bypassed, 0, 63.8)) < 0.5);

    settings.bypassed = 0;
    settings.flex = 0.5;
    corrector.init(1);

    const far = run(&corrector, &settings, frequency_of(63.65), 3);

    try testing.expect(@abs(cents_of(&far, 0, 63.65)) < 0.5);

    corrector.init(1);

    const close = run(&corrector, &settings, frequency_of(63.95), 3);

    try testing.expect(@abs(cents_of(&close, 0, 64)) < 1);
}

test "humanize slows the retune once a note is held" {
    var corrector: Corrector = undefined;
    var settings = Settings.neutral;

    settings.humanize = 1;
    settings.retune_ms = 10;

    try testing.expect(retune_alpha(&settings, 0) > 0.6);
    try testing.expect(retune_alpha(&settings, 600) < 0.1);

    corrector.init(1);

    const held = run(&corrector, &settings, frequency_of(64), 80);

    try testing.expect(@abs(cents_of(&held, 0, 64)) < 0.5);
}

test "created vibrato swings the pitch by its depth at its rate once the onset passes" {
    var corrector: Corrector = undefined;
    var settings = Settings.neutral;

    settings.vibrato = .{
        .amplitude = 0,
        .formant = 0,
        .onset_delay_ms = 200,
        .onset_rate_ms = 0,
        .pitch_cents = 50,
        .rate_hz = 5,
        .shape = .sine,
        .variation = 0,
    };

    corrector.init(1);

    var highest: f32 = -100;
    var lowest: f32 = 100;
    var crossings: u32 = 0;
    var previous: f32 = 0;

    for (0..120) |index| {
        const input = voiced_input(480 * (index + 1), frequency_of(64));
        const entry = corrector.update(&settings, input);
        const cents = cents_of(&entry, 0, 64);

        if (index < 20) {
            try testing.expect(@abs(cents) < 0.5);

            continue;
        }

        highest = @max(highest, cents);
        lowest = @min(lowest, cents);

        if (previous <= 0) {
            if (cents > 0) crossings += 1;
        }

        previous = cents;
    }

    try testing.expect(highest > 45);
    try testing.expect(lowest < -45);
    try testing.expect(crossings >= 4);
    try testing.expect(crossings <= 6);
}

test "natural vibrato deepens the singer's own vibrato when the retune is slow" {
    var corrector: Corrector = undefined;
    var settings = Settings.neutral;

    settings.retune_ms = 400;
    settings.natural_vibrato_db = 6;
    corrector.init(1);

    var swing: f32 = 0;

    for (0..200) |index| {
        const time = @as(f32, @floatFromInt(index)) * frame_seconds;
        const pitch = 64 + 0.2 * @sin(std.math.tau * 5.5 * time);
        const input = voiced_input(480 * (index + 1), frequency_of(pitch));
        const entry = corrector.update(&settings, input);

        if (index > 100) swing = @max(swing, @abs(cents_of(&entry, 0, 64)));
    }

    try testing.expect(swing > 30);
    try testing.expect(swing < 50);
}

test "scale harmony stacks a diatonic third and a fifth over the corrected lead" {
    var corrector: Corrector = undefined;
    var settings = Settings.neutral;

    settings.harmony.levels = .{ 0.8, 0.6, 0, 0 };
    settings.harmony.intervals = .{ 2, 4, 0, 0 };
    corrector.init(1);

    const entry = run(&corrector, &settings, frequency_of(64.1), 3);

    try testing.expect(@abs(cents_of(&entry, 1, 67)) < 0.5);
    try testing.expect(@abs(cents_of(&entry, 2, 71)) < 0.5);
    try testing.expectEqual(@as(f32, 0.8), entry.gains[1]);
    try testing.expectEqual(@as(f32, 0), entry.gains[3]);

    settings.harmony.mode = .fixed;
    settings.harmony.intervals = .{ -12, 7, 0, 0 };

    const fixed = run(&corrector, &settings, frequency_of(64.1), 3);

    try testing.expect(@abs(cents_of(&fixed, 1, 52)) < 0.5);
    try testing.expect(@abs(cents_of(&fixed, 2, 71)) < 0.5);

    settings.harmony.mode = .chord;
    settings.harmony.chord = .minor;
    settings.harmony.chord_root = .a_natural;
    settings.harmony.intervals = .{ 1, -1, 0, 0 };

    const chord = run(&corrector, &settings, frequency_of(64.1), 3);

    try testing.expect(@abs(cents_of(&chord, 1, 69)) < 0.5);
    try testing.expect(@abs(cents_of(&chord, 2, 60)) < 0.5);
}

const VoicingCase = struct {
    chord: scale.Chord,
    degree: u32,
    inversion: Inversion,
    notes: [harmony_voices]f32,
    spread: u32,
};

const voicing_cases = [_]VoicingCase{
    .{
        .chord = .major,
        .degree = 0,
        .inversion = .root,
        .notes = .{ 48, 52, 55, 60 },
        .spread = 0,
    },
    .{
        .chord = .major,
        .degree = 0,
        .inversion = .first,
        .notes = .{ 52, 55, 60, 64 },
        .spread = 0,
    },
    .{
        .chord = .major,
        .degree = 0,
        .inversion = .root,
        .notes = .{ 48, 55, 64, 72 },
        .spread = 1,
    },
    .{
        .chord = .major,
        .degree = 5,
        .inversion = .root,
        .notes = .{ 55, 59, 62, 67 },
        .spread = 0,
    },
    .{
        .chord = .minor,
        .degree = 2,
        .inversion = .root,
        .notes = .{ 50, 53, 57, 62 },
        .spread = 0,
    },
    .{
        .chord = .dominant_seventh,
        .degree = 5,
        .inversion = .third,
        .notes = .{ 53, 55, 59, 62 },
        .spread = 0,
    },
};

test "a chord voicing sings the chord's tones up from its register whatever the lead sings" {
    var corrector: Corrector = undefined;
    var settings = Settings.neutral;

    settings.harmony.mode = .voicing;
    settings.harmony.levels = @splat(0.5);

    for (voicing_cases) |case| {
        settings.harmony.chord = case.chord;
        settings.harmony.degree = case.degree;
        settings.harmony.inversion = case.inversion;
        settings.harmony.spread = case.spread;

        for ([_]f32{ 64.1, 69.2 }) |sung| {
            corrector.init(1);

            const entry = run(&corrector, &settings, frequency_of(sung), 3);

            for (case.notes, 1..) |note, voice| {
                try testing.expect(@abs(cents_of(&entry, @intCast(voice), note)) < 0.5);
            }
        }
    }
}

test "frozen harmony voices hold their pitch while the lead moves on" {
    const sweep = try testing.allocator.create(Sweep);
    defer testing.allocator.destroy(sweep);

    var settings = Settings.neutral;

    settings.harmony.mode = .fixed;
    settings.harmony.levels = .{ 1, 0, 0, 0 };
    settings.harmony.intervals = .{ 7, 0, 0, 0 };
    sweep.open();

    var input = voiced_input(480, frequency_of(64));
    var entry = Track.Entry.silent;

    for (0..5) |_| entry = sweep.next(&settings, input);

    try testing.expect(@abs(cents_of(&entry, 1, 71)) < 0.5);

    input = voiced_input(480, frequency_of(67));
    input.frozen = true;

    for (0..5) |_| {
        entry = sweep.next(&settings, input);

        try testing.expect(@abs(cents_of(&entry, 0, 67)) < 0.5);
        try testing.expect(@abs(cents_of(&entry, 1, 71)) < 0.5);
    }

    var quiet = silent_input(480);

    quiet.frozen = true;
    _ = sweep.next(&settings, quiet);
    entry = sweep.next(&settings, input);

    try testing.expect(@abs(cents_of(&entry, 1, 71)) < 0.5);

    input.frozen = false;
    entry = sweep.next(&settings, input);

    try testing.expect(@abs(cents_of(&entry, 1, 74)) < 0.5);
}

test "glide carries a harmony voice to its new note with the glide time constant" {
    const sweep = try testing.allocator.create(Sweep);
    defer testing.allocator.destroy(sweep);

    var settings = Settings.neutral;

    settings.harmony.mode = .fixed;
    settings.harmony.levels = .{ 1, 0, 0, 0 };
    settings.harmony.intervals = .{ 7, 0, 0, 0 };
    settings.backing.glide_ms = 100;
    sweep.open();

    var entry = Track.Entry.silent;

    for (0..5) |_| entry = sweep.next(&settings, voiced_input(480, frequency_of(64)));

    try testing.expect(@abs(cents_of(&entry, 1, 71)) < 0.5);

    for (0..10) |_| entry = sweep.next(&settings, voiced_input(480, frequency_of(67)));

    const expected: f32 = 74 - 3 * @exp(@as(f32, -1));

    try testing.expect(@abs(cents_of(&entry, 0, 67)) < 0.5);
    try testing.expect(@abs(cents_of(&entry, 1, expected)) < 1);
}

test "naturalize sets how much of the singer's vibrato the harmony voices keep" {
    const sweep = try testing.allocator.create(Sweep);
    defer testing.allocator.destroy(sweep);

    var settings = Settings.neutral;

    settings.retune_ms = 400;
    settings.harmony.mode = .fixed;
    settings.harmony.levels = .{ 1, 0, 0, 0 };
    settings.harmony.intervals = .{ 7, 0, 0, 0 };

    for ([_]f32{ 1, 0 }) |naturalize| {
        settings.backing.naturalize = naturalize;
        sweep.open();

        var lead_swing: f32 = 0;
        var harmony_swing: f32 = 0;

        for (0..150) |index| {
            const time = @as(f32, @floatFromInt(index)) * frame_seconds;
            const sung = 64 + 0.3 * @sin(std.math.tau * 5.5 * time);
            const entry = sweep.next(&settings, voiced_input(480, frequency_of(sung)));
            const lead = pitch_of(entry.frequencies[0]);

            if (index < 50) continue;

            lead_swing = @max(lead_swing, @abs(cents_of(&entry, 0, 64)));
            harmony_swing = @max(harmony_swing, @abs(cents_of(&entry, 1, 71)));

            if (naturalize == 1) try testing.expect(@abs(cents_of(&entry, 1, lead + 7)) < 0.5);
        }

        try testing.expect(lead_swing > 15);

        if (naturalize == 0) try testing.expect(harmony_swing < 0.5);
    }
}

test "backing vibrato swings each harmony voice by its depth, out of step with the others" {
    const sweep = try testing.allocator.create(Sweep);
    defer testing.allocator.destroy(sweep);

    var settings = Settings.neutral;

    settings.harmony.mode = .fixed;
    settings.harmony.levels = .{ 1, 1, 0, 0 };
    settings.harmony.intervals = .{ 7, 12, 0, 0 };

    settings.backing.vibrato = .{
        .amplitude = 0,
        .formant = 0,
        .onset_delay_ms = 0,
        .onset_rate_ms = 0,
        .pitch_cents = 50,
        .rate_hz = 5,
        .shape = .sine,
        .variation = 0,
    };

    sweep.open();

    var highest: f32 = -100;
    var lowest: f32 = 100;
    var apart: f32 = 0;

    for (0..100) |_| {
        const entry = sweep.next(&settings, voiced_input(480, frequency_of(64)));
        const fifth = cents_of(&entry, 1, 71);
        const octave = cents_of(&entry, 2, 76);

        try testing.expect(@abs(cents_of(&entry, 0, 64)) < 0.5);

        highest = @max(highest, fifth);
        lowest = @min(lowest, fifth);
        apart = @max(apart, @abs(fifth - octave));
    }

    try testing.expect(highest > 45);
    try testing.expect(highest < 50.5);
    try testing.expect(lowest < -45);
    try testing.expect(apart > 10);
}

test "the double follows the lead, and its vibrato and timbre scale against it" {
    const sweep = try testing.allocator.create(Sweep);
    defer testing.allocator.destroy(sweep);

    var settings = Settings.neutral;

    settings.retune_ms = 400;

    settings.double = .{
        .level = 0.7,
        .pitch_variation = 0,
        .timbre = 1,
        .timing_variation = 0,
        .vibrato = 0,
    };

    for ([_]f32{ 0, -1, 1 }) |vibrato| {
        settings.double.vibrato = vibrato;
        sweep.open();

        for (0..120) |index| {
            const time = @as(f32, @floatFromInt(index)) * frame_seconds;
            const sung = 64 + 0.3 * @sin(std.math.tau * 5.5 * time);
            const entry = sweep.next(&settings, voiced_input(480, frequency_of(sung)));
            const lead = cents_of(&entry, 0, 64);
            const double = cents_of(&entry, double_voice, 64);
            const formant = std.math.exp2(-timbre_octaves);

            try testing.expectEqual(@as(f32, 0.7), entry.gains[double_voice]);
            try testing.expectApproxEqAbs(formant, entry.formants[double_voice], 1e-5);
            try testing.expect(@abs(double - (1 + vibrato) * lead) < 0.5);
        }
    }

    settings.double.level = 0;

    const entry = sweep.next(&settings, voiced_input(480, frequency_of(64)));

    try testing.expectEqual(@as(f32, 0), entry.gains[double_voice]);
}

test "motion steps through its pattern while the note is held" {
    var corrector: Corrector = undefined;
    var settings = Settings.neutral;

    settings.motion = .{
        .pattern = .arpeggio_up,
        .step_ms = 100,
        .style = .hard,
        .trigger = .auto,
    };

    corrector.init(1);

    const expected = [_]f32{ 60, 64, 67, 72 };

    for (0..40) |index| {
        const input = voiced_input(480 * (index + 1), frequency_of(60));
        const entry = corrector.update(&settings, input);
        const step_index = @divFloor(index, 10);

        try testing.expect(@abs(cents_of(&entry, 0, expected[step_index])) < 0.5);
    }
}

test "a momentary pattern plays from its first note while Play is held" {
    const sweep = try testing.allocator.create(Sweep);
    defer testing.allocator.destroy(sweep);

    var settings = Settings.neutral;

    settings.motion = .{
        .pattern = .arpeggio_up,
        .step_ms = 100,
        .style = .hard,
        .trigger = .momentary,
    };

    sweep.open();

    var input = voiced_input(480, frequency_of(60));

    for (0..25) |_| try testing.expectApproxEqAbs(@as(f32, 60), sweep.lead(&settings, input), 5e-3);

    input.playing = true;

    for ([_]f32{ 60, 64, 67 }) |note| {
        for (0..10) |_| try testing.expectApproxEqAbs(note, sweep.lead(&settings, input), 5e-3);
    }

    input.playing = false;

    try testing.expectApproxEqAbs(@as(f32, 60), sweep.lead(&settings, input), 5e-3);

    input.playing = true;

    try testing.expectApproxEqAbs(@as(f32, 60), sweep.lead(&settings, input), 5e-3);
}

test "a latched pattern waits for a voice, then keeps time through gaps" {
    const sweep = try testing.allocator.create(Sweep);
    defer testing.allocator.destroy(sweep);

    var settings = Settings.neutral;

    settings.motion = .{ .pattern = .octave, .step_ms = 100, .style = .hard, .trigger = .latch };
    sweep.open();

    var quiet = silent_input(480);

    quiet.playing = true;

    for (0..7) |_| _ = sweep.next(&settings, quiet);

    var input = voiced_input(480, frequency_of(60));

    input.playing = true;

    for (0..10) |_| try testing.expectApproxEqAbs(@as(f32, 60), sweep.lead(&settings, input), 5e-3);
    for (0..25) |_| _ = sweep.next(&settings, quiet);

    try testing.expectApproxEqAbs(@as(f32, 72), sweep.lead(&settings, input), 5e-3);

    for (0..9) |_| _ = sweep.next(&settings, input);

    try testing.expectApproxEqAbs(@as(f32, 60), sweep.lead(&settings, input), 5e-3);
}

test "an automatic pattern starts again after a pause, but not after a short break" {
    const sweep = try testing.allocator.create(Sweep);
    defer testing.allocator.destroy(sweep);

    var settings = Settings.neutral;

    settings.motion = .{ .pattern = .octave, .step_ms = 100, .style = .hard, .trigger = .auto };
    sweep.open();

    const input = voiced_input(480, frequency_of(60));

    for (0..12) |_| _ = sweep.next(&settings, input);
    for (0..5) |_| _ = sweep.next(&settings, silent_input(480));

    try testing.expectApproxEqAbs(@as(f32, 72), sweep.lead(&settings, input), 5e-3);

    for (0..10) |_| _ = sweep.next(&settings, silent_input(480));

    try testing.expectApproxEqAbs(@as(f32, 60), sweep.lead(&settings, input), 5e-3);
}

test "a pattern holds each note for its length, and a soft style eases between notes" {
    const sweep = try testing.allocator.create(Sweep);
    defer testing.allocator.destroy(sweep);

    var settings = Settings.neutral;

    settings.motion = .{ .pattern = .pedal, .step_ms = 100, .style = .hard, .trigger = .auto };
    sweep.open();

    const input = voiced_input(480, frequency_of(60));

    for (0..30) |_| try testing.expectApproxEqAbs(@as(f32, 60), sweep.lead(&settings, input), 5e-3);
    for (0..10) |_| try testing.expectApproxEqAbs(@as(f32, 67), sweep.lead(&settings, input), 5e-3);

    try testing.expectApproxEqAbs(@as(f32, 60), sweep.lead(&settings, input), 5e-3);

    settings.motion.style = .soft;
    sweep.open();

    for (0..32) |_| _ = sweep.next(&settings, input);

    const eased = sweep.lead(&settings, input);
    const expected: f32 = 67 - 7 * @exp(@as(f32, -1));

    try testing.expectApproxEqAbs(expected, eased, 0.02);
}

test "until the key is known, scale harmony and motion wait while a fixed interval sounds" {
    var corrector: Corrector = undefined;
    var settings = Settings.neutral;

    settings.harmony.levels = .{ 0.8, 0, 0, 0 };
    settings.harmony.intervals = .{ 2, 0, 0, 0 };
    settings.motion = .{ .pattern = .octave, .step_ms = 10, .style = .hard, .trigger = .auto };
    corrector.init(1);

    var input = voiced_input(480, frequency_of(64.1));

    input.scale = .chromatic;
    input.scale_known = false;

    for (0..6) |index| {
        input.center = 480 * (index + 1);

        const waiting = corrector.update(&settings, input);

        try testing.expect(@abs(cents_of(&waiting, 0, 64)) < 0.5);
        try testing.expectEqual(@as(f32, 0), waiting.gains[1]);
    }

    settings.harmony.mode = .fixed;
    input.center += 480;

    const fixed = corrector.update(&settings, input);

    try testing.expect(@abs(cents_of(&fixed, 1, 66)) < 0.5);
    try testing.expectEqual(@as(f32, 0.8), fixed.gains[1]);

    settings.harmony.mode = .scale;
    input.scale = .major;
    input.scale_known = true;

    var leaps: u32 = 0;

    for (0..2) |_| {
        input.center += 480;

        const known = corrector.update(&settings, input);
        const lead = pitch_of(known.frequencies[0]);

        if (@abs(lead - 76) < 0.01) leaps += 1;

        try testing.expect(@abs(cents_of(&known, 1, lead + 3)) < 0.5);
        try testing.expectEqual(@as(f32, 0.8), known.gains[1]);
    }

    try testing.expectEqual(@as(u32, 1), leaps);
}

test "classic mode moves the formants with the pitch, and formant correction holds them" {
    var corrector: Corrector = undefined;
    var settings = Settings.neutral;

    settings.transpose = 12;
    settings.throat = 1.25;
    corrector.init(1);

    const modern = run(&corrector, &settings, frequency_of(64), 3);

    try testing.expectApproxEqAbs(@as(f32, 0.8), modern.formants[0], 1e-4);

    settings.classic = true;
    corrector.init(1);

    const classic = run(&corrector, &settings, frequency_of(64), 3);

    try testing.expectApproxEqAbs(@as(f32, 2), classic.formants[0], 1e-3);
}

test "an unvoiced frame resets the lead to pass through and silences the harmony" {
    var corrector: Corrector = undefined;
    var settings = Settings.neutral;

    settings.harmony.levels = .{ 1, 0, 0, 0 };
    corrector.init(1);
    _ = run(&corrector, &settings, frequency_of(64.3), 5);

    const entry = corrector.update(&settings, silent_input(480 * 10));

    try testing.expect(!entry.voiced);
    try testing.expectEqual(@as(f32, 0), entry.frequencies[0]);
    try testing.expectEqual(@as(f32, 0), entry.gains[1]);
    try testing.expect(!corrector.report.voiced);
}
