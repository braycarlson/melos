const std = @import("std");

const Aspiration = @import("aspiration.zig");
const Choir = @import("choir.zig");
const Corrector = @import("corrector.zig");
const Detector = @import("detector.zig");
const History = @import("history.zig");
const KeyFinder = @import("key_finder.zig");
const Marks = @import("marks.zig");
const Master = @import("master.zig");
const Mutator = @import("mutator.zig");
const Rack = @import("rack.zig");
const RangeFinder = @import("range_finder.zig");
const scale = @import("scale.zig");
const Splicer = @import("splicer.zig");
const Synth = @import("synth.zig");
const Synthesis = @import("synthesis.zig");
const Track = @import("track.zig");
const Tract = @import("tract.zig");
const Vocoder = @import("vocoder.zig");

const assert = std.debug.assert;

const Tune = @This();

aspiration: Aspiration,
buses: Buses,
choir: Choir,
controls: Controls,
corrector: Corrector,
detector: Detector,
frames: u32,
gains: [Track.voices_max]Stereo.Gains,
history: History,
input: Input,
key_finder: KeyFinder,
latency: u32,
lead_level: f32,
low_latency: bool,
marks: Marks,
master: Master,
mix: f32,
mutator: Mutator,
performance: Performance,
place: Place,
playing: [Track.voices_max]bool,
quiet_frames: [Track.voices_max]u32,
rack: Rack,
range_finder: RangeFinder,
restarting: bool,
running: bool,
settings: Settings,
shape_lag: u32,
shaped: History,
splicers: [Track.voices_max]Splicer,
status: Status,
synth: Synth,
track: Track,
tract: Tract,
vocoder: Vocoder,
vocoder_level: f32,
voices: [Track.voices_max]Synthesis,

pub const Chord = scale.Chord;
pub const Control = @import("controls.zig").Control;
pub const Controls = @import("controls.zig").Controls;
pub const Division = @import("controls.zig").Division;
pub const Effect = Rack.Kind;
pub const Glottis = Tract.Glottis;
pub const HarmonyMode = Corrector.HarmonyMode;
pub const Input = Detector.Input;
pub const Inversion = Corrector.Inversion;
pub const Key = scale.Key;
pub const Model = Vocoder.Model;
pub const Notes = @import("controls.zig").Notes;
pub const Pattern = Corrector.Pattern;
pub const Preset = @import("controls.zig").Preset;
pub const Range = @import("controls.zig").Range;
pub const Scale = scale.Scale;
pub const Setup = @import("controls.zig").Setup;
pub const Shape = Corrector.Shape;
pub const Singers = @import("controls.zig").Singers;
pub const Stereo = @import("stereo.zig");
pub const Style = Corrector.Style;
pub const Temperament = scale.Temperament;
pub const Trigger = Corrector.Trigger;
pub const Wave = Synth.Wave;
pub const controls_of = @import("controls.zig").controls_of;
pub const preset_of = @import("controls.zig").preset_of;
pub const range_of = @import("controls.zig").range_of;
pub const setup_of = @import("controls.zig").setup_of;

pub const Performance = struct {
    freeze: bool,
    play: bool,

    pub const rest: Performance = .{ .freeze = false, .play = false };
};

pub const Status = packed struct(u64) {
    active: bool,
    voiced: bool,
    note: u7,
    cents: i8,
    correction_cents: i8,
    targeted: bool,
    target: u7,
    key: Key,
    key_known: bool,
    key_minor: bool,
    latency_ms: u8,
    input: Input,
    frozen: bool,
    moving: bool,
    padding: u12 = 0,

    pub const idle: Status = .{
        .active = false,
        .voiced = false,
        .note = 0,
        .cents = 0,
        .correction_cents = 0,
        .targeted = false,
        .target = 0,
        .key = .c_natural,
        .key_known = false,
        .key_minor = false,
        .latency_ms = 0,
        .input = .alto_tenor,
        .frozen = false,
        .moving = false,
    };
};

const Buses = struct {
    carrier: [frame_samples]f32,
    harmony: Stereo,
    key: [frame_samples]f32,
    lead: Stereo,
    modulator: [frame_samples]f32,
    vocoded: Stereo,
    voices: [Track.voices_max][frame_samples]f32,
    wet: Stereo,
};

const Place = struct {
    key: Key,
    known: bool,
    scale: Scale,

    const chromatic: Place = .{ .key = .c_natural, .known = false, .scale = .chromatic };
};

const Settings = struct {
    aspiration: Aspiration.Settings,
    choir: Choir.Settings,
    corrector: Corrector.Settings,
    lead_level: f32,
    master: Master.Settings,
    mutator: Mutator.Settings,
    pans: [Track.voices_max]f32,
    rack: Rack.Settings,
    synth: Synth.Settings,
    tract: Tract.Settings,
    vocoder: Vocoder.Settings,
    vocoder_level: f32,
};

const Blend = struct {
    dry: *const [frame_samples]f32,
    end: f32,
    start: f32,
    wet: *const Stereo,
};

const Point = struct {
    position: f32,
    width: f32,
};

pub const frame_samples: u32 = 480;
pub const sample_rate: u32 = 48000;
const backing_onset_rate_ms: f32 = 150;
const delay_bound: u32 = @intFromFloat(Corrector.delay_ms_max * 48);
const glide_step: f32 = 0.25;
const position_gap: f32 = 0.01;
const seed: u64 = 0x7475_6e65;

comptime {
    const modules = [_]type{
        Aspiration,
        Choir,
        Detector,
        Master,
        Mutator,
        Rack,
        Synth,
        Tract,
        Vocoder,
    };

    for (modules) |Module| {
        assert(Module.frame_samples == frame_samples);
        assert(Module.sample_rate == sample_rate);
    }

    assert(Stereo.frame_samples == frame_samples);
    assert(Splicer.frame_samples == frame_samples);
    assert(Synthesis.frame_samples == frame_samples);
    assert(Corrector.sample_rate == sample_rate);
    assert(Choir.voices_max == Corrector.harmony_voices + 1);
    assert(Synth.notes_max == Corrector.harmony_voices + 1);
    assert(Track.voices_max == Corrector.double_voice + 1);
    assert(Rack.slots_max == 4);
    assert(Tract.points_count == 5);
    assert(Tract.period_max == Aspiration.period_max);
    assert(Tract.period_min == Aspiration.period_min);
    assert(Aspiration.period_max >= @as(f32, @floatFromInt(Detector.period_max_of(.auto))));
}

pub fn latency_of(input: Input) u32 {
    const spacing = Marks.spacing_max_of(Detector.period_max_of(input));
    const scaled: u32 = @intFromFloat(@ceil(3.5 * @as(f32, @floatFromInt(spacing))));
    const result = scaled + 24;

    assert(result > 3 * spacing);
    assert(result + 2 * spacing + delay_bound < History.capacity);

    return result;
}

pub fn init(tune: *Tune, controls: *const Controls) void {
    assert(controls.valid());
    assert(Track.voices_max == tune.voices.len);

    tune.controls = controls.*;
    tune.frames = 0;
    tune.input = controls.correction.input;
    tune.key_finder.init();
    tune.latency = latency_of(controls.correction.input);
    tune.low_latency = controls.correction.low_latency;
    tune.mix = 0;
    tune.performance = .rest;
    tune.place = .chromatic;
    tune.playing = @splat(false);
    tune.quiet_frames = @splat(0);
    tune.range_finder.init();
    tune.restarting = false;
    tune.running = false;
    tune.settings = settings_of(controls);
    tune.shape_lag = 0;
    tune.status = .idle;

    assert(tune.idle());
}

pub fn configure(tune: *Tune, controls: *const Controls) void {
    assert(controls.valid());
    assert(tune.controls.valid());

    const before = tune.controls.correction;
    const after = controls.correction;

    if (after.input == .auto) {
        if (before.input != .auto) tune.range_finder.init();
    }

    if (after.key_detection) {
        if (!before.key_detection) tune.key_finder.init();
    }

    tune.controls = controls.*;
    tune.settings = settings_of(controls);

    assert(tune.controls == controls.*);
}

pub fn perform(tune: *Tune, performance: Performance) void {
    assert(tune.controls.valid());
    assert(@sizeOf(Performance) <= 2);

    tune.performance = performance;
}

pub fn idle(tune: *const Tune) bool {
    assert(tune.mix >= 0);
    assert(tune.mix <= 1);

    if (tune.running) return false;

    return tune.mix == 0;
}

pub fn process(tune: *Tune, input: *const [frame_samples]f32, output: *Stereo) void {
    assert(tune.controls.valid());
    assert(@intFromPtr(input) != @intFromPtr(&output.left));
    assert(@intFromPtr(input) != @intFromPtr(&output.right));

    const wanted = tune.controls.active();

    if (!tune.running) {
        if (!wanted) {
            tune.status = .idle;
            output.fill(input);

            return;
        }

        tune.start();
    }

    tune.analyze(input);

    if (tune.stale()) tune.restarting = true;

    tune.render();

    const warm = tune.frames * frame_samples > tune.latency + 2 * frame_samples;
    const sounding = wanted and !tune.restarting;
    var target: f32 = 0;

    if (sounding) {
        if (warm) target = 1;
    }

    const start_mix = tune.mix;
    const end_mix = start_mix + std.math.clamp(target - start_mix, -glide_step, glide_step);

    blend(&.{ .dry = input, .end = end_mix, .start = start_mix, .wet = &tune.buses.wet }, output);

    tune.mix = end_mix;
    tune.frames +|= 1;
    tune.status = tune.status_of(wanted);

    if (!sounding) {
        if (warm) {
            if (end_mix == 0) {
                tune.running = false;
                tune.restarting = false;
            }
        }
    }

    assert(output.finite());
}

fn blend(parts: *const Blend, output: *Stereo) void {
    assert(parts.start >= 0);
    assert(parts.end <= 1);

    const delta = parts.end - parts.start;

    for (parts.dry, &Stereo.shares, 0..) |dry, share, index| {
        const mix = parts.start + delta * share;

        output.left[index] = dry + (parts.wet.left[index] - dry) * mix;
        output.right[index] = dry + (parts.wet.right[index] - dry) * mix;
    }
}

fn input_wanted(tune: *const Tune) Input {
    assert(tune.controls.valid());
    assert(tune.range_finder.observed <= std.math.maxInt(u32));

    const requested = tune.controls.correction.input;

    if (requested != .auto) return requested;

    return tune.range_finder.found() orelse .auto;
}

fn stale(tune: *const Tune) bool {
    assert(tune.running);
    assert(tune.controls.valid());

    if (tune.controls.correction.low_latency != tune.low_latency) return true;

    return tune.input_wanted() != tune.input;
}

fn start(tune: *Tune) void {
    assert(!tune.running);
    assert(tune.controls.valid());

    const input = tune.input_wanted();

    tune.input = input;
    tune.low_latency = tune.controls.correction.low_latency;
    tune.latency = if (tune.low_latency) 0 else latency_of(input);
    tune.shape_lag = if (tune.low_latency) 0 else shape_lag_of(input);
    tune.history.init();
    tune.shaped.init();
    tune.detector.init();

    const period_max = Detector.period_max_of(input);

    tune.marks.init(History.start, period_max);
    tune.track.init(History.start - 2 * period_max);
    tune.corrector.init(seed);
    tune.aspiration.init();
    tune.tract.init();
    tune.choir.init(seed);
    tune.master.init();
    tune.synth.init();
    tune.vocoder.init();
    tune.mutator.init();
    tune.rack.init();
    tune.gains = gains_of(&tune.settings.pans);
    tune.lead_level = tune.settings.lead_level;
    tune.vocoder_level = tune.settings.vocoder_level;
    tune.playing = @splat(false);
    tune.quiet_frames = @splat(0);
    tune.frames = 0;
    tune.restarting = false;
    tune.running = true;
    tune.voices[0].init(@floatFromInt(History.start + latency_of(input)));
    tune.splicers[0].init();
    tune.playing[0] = true;

    assert(tune.playing[0]);
}

fn analyze(tune: *Tune, samples: *const [frame_samples]f32) void {
    assert(tune.running);
    assert(samples.len == frame_samples);

    const correction = tune.controls.correction;
    const period_max = Detector.period_max_of(tune.input);

    tune.history.append(samples);
    tune.detector.push(samples);

    const options: Detector.Options = .{
        .input = tune.input,
        .tracking_percent = correction.tracking_percent,
    };

    const estimate = tune.detector.estimate(&tune.history, options);
    const pitch: ?f32 = if (estimate.voiced) Corrector.pitch_of(frequency_of(estimate)) else null;

    tune.shape(estimate);
    tune.place = tune.place_of(pitch);

    if (correction.input == .auto) {
        if (pitch) |value| tune.range_finder.observe(value);
    }

    const entry = tune.corrector.update(&tune.settings.corrector, .{
        .center = tune.history.written - period_max,
        .estimate = estimate,
        .frozen = tune.performance.freeze,
        .key = tune.place.key,
        .playing = tune.performance.play,
        .scale = tune.place.scale,
        .scale_known = tune.place.known,
    });

    tune.track.push(&entry);

    if (!tune.low_latency) tune.marks.update(&tune.history, &tune.track);
}

fn shape(tune: *Tune, estimate: Detector.Estimate) void {
    assert(tune.running);
    assert(!estimate.voiced or estimate.period > 0);

    const lag = tune.shape_lag;

    if (tune.history.written < History.start + lag + frame_samples) return;

    const first = tune.history.written - lag - frame_samples;
    const period: f32 = if (estimate.voiced) estimate.period else 0;
    var block: [frame_samples]f32 = undefined;

    for (&block, 0..) |*sample, offset| sample.* = tune.history.at(first + offset);

    tune.aspiration.process(&tune.settings.aspiration, period, &block);
    tune.tract.process(&tune.settings.tract, period, &block);
    tune.shaped.append(&block);

    assert(tune.shaped.written + lag == tune.history.written);
}

fn shape_lag_of(input: Input) u32 {
    const period_max = Detector.period_max_of(input);
    const spacing = Marks.spacing_max_of(period_max);
    const result = @divFloor(period_max, frame_samples) * frame_samples;
    const centre_offset = @as(i64, period_max) - result - @divExact(frame_samples, 2);

    assert(@abs(centre_offset) <= @divExact(frame_samples, 2));
    assert(result < spacing);
    assert(latency_of(input) + 2 * spacing + delay_bound + result < History.capacity);

    return result;
}

fn place_of(tune: *Tune, pitch: ?f32) Place {
    assert(tune.running);
    assert(tune.controls.valid());

    if (pitch) |value| assert(std.math.isFinite(value));

    const correction = tune.controls.correction;

    if (!correction.key_detection) {
        return .{ .key = correction.key, .known = true, .scale = correction.scale };
    }

    if (pitch) |value| tune.key_finder.observe(value);

    const found = tune.key_finder.found;

    if (!found.known) return .{ .key = correction.key, .known = false, .scale = .chromatic };

    return .{ .key = found.key, .known = true, .scale = found.scale_of() };
}

fn render(tune: *Tune) void {
    assert(tune.running);
    assert(tune.playing[0]);

    tune.voices_render();
    tune.key_fill();
    tune.buses_mix();
    tune.vocode();

    const lead = tune.track.point(tune.render_time(), 0);

    tune.mutator.process(&tune.settings.mutator, frequency_of_point(lead), &tune.buses.wet);
    tune.rack.process(&tune.settings.rack, &tune.buses.wet);

    assert(tune.buses.wet.finite());
}

fn render_time(tune: *const Tune) f64 {
    assert(tune.history.written > tune.latency);
    assert(tune.running);

    const written: f64 = @floatFromInt(tune.history.written);
    const result = written - @as(f64, @floatFromInt(tune.latency));

    assert(result > 0);

    return result;
}

fn voices_render(tune: *Tune) void {
    assert(tune.running);
    assert(tune.playing[0]);

    const reach = Marks.spacing_max_of(Detector.period_max_of(tune.input));
    const tail_frames = @divFloor(tune.latency + 2 * reach, frame_samples) + 2;

    for (0..Track.voices_max) |index| {
        const voice: u32 = @intCast(index);
        const sounding = tune.voice_sounding(voice);
        const output = &tune.buses.voices[index];

        if (sounding) {
            if (!tune.playing[voice]) tune.voice_start(voice);
        }

        if (!tune.playing[voice]) {
            output.* = @splat(0);

            continue;
        }

        tune.voice_render(voice, output);

        if (voice == 0) continue;

        tune.quiet_frames[voice] = if (sounding) 0 else tune.quiet_frames[voice] + 1;

        if (tune.quiet_frames[voice] > tail_frames) tune.playing[voice] = false;
    }

    assert(tune.playing[0]);
}

fn voice_sounding(tune: *const Tune, voice: u32) bool {
    assert(voice < Track.voices_max);
    assert(Corrector.double_voice == Track.voices_max - 1);

    const settings = &tune.settings.corrector;

    if (voice == 0) return true;
    if (voice == Corrector.double_voice) return settings.double.level > 0;

    return settings.harmony.levels[voice - 1] > 0;
}

fn voice_render(tune: *Tune, voice: u32, output: *[frame_samples]f32) void {
    assert(voice < Track.voices_max);
    assert(tune.playing[voice]);

    if (!tune.low_latency) {
        tune.voices[voice].render(&tune.context_of(voice), output);

        return;
    }

    const newest = tune.track.newest();
    const earlier = tune.track.previous();

    const frame: Splicer.Frame = .{
        .gain_end = newest.gains[voice],
        .gain_start = earlier.gains[voice],
        .period = if (newest.voiced) newest.period else 0,
        .ratio_end = ratio_of(newest, voice),
        .ratio_start = ratio_of(earlier, voice),
    };

    tune.splicers[voice].render(&tune.shaped, &frame, output);
}

fn ratio_of(entry: *const Track.Entry, voice: u32) f32 {
    assert(voice < Track.voices_max);
    assert(entry.gains[voice] >= 0);

    if (!entry.voiced) return 1;
    if (entry.period <= 0) return 1;
    if (entry.frequencies[voice] <= 0) return 1;

    const input: f32 = frequency_of_period(entry.period);
    const output: f32 = entry.frequencies[voice];
    const ratio: f32 = output / input;
    const result = std.math.clamp(ratio, Splicer.ratio_min, Splicer.ratio_max);

    assert(result >= Splicer.ratio_min);

    return result;
}

fn context_of(tune: *const Tune, voice: u32) Synthesis.Context {
    assert(voice < Track.voices_max);
    assert(tune.running);

    return .{
        .delay = tune.delay_of(voice),
        .end = tune.history.written,
        .history = &tune.shaped,
        .latency = tune.latency,
        .marks = &tune.marks,
        .reach = Marks.spacing_max_of(Detector.period_max_of(tune.input)),
        .track = &tune.track,
        .voice = voice,
    };
}

fn delay_of(tune: *const Tune, voice: u32) f64 {
    assert(voice < Track.voices_max);
    assert(Corrector.drifts_max == Track.voices_max - 1);

    const settings = &tune.settings.corrector;

    if (voice == 0) return 0;

    const amount = if (voice == Corrector.double_voice)
        settings.double.timing_variation
    else
        settings.backing.timing_variation;

    const result = tune.corrector.delay_samples(voice - 1, amount);

    assert(result >= 0);
    assert(result <= delay_bound);

    return result;
}

fn voice_start(tune: *Tune, voice: u32) void {
    assert(voice < Track.voices_max);
    assert(!tune.playing[voice]);

    if (tune.low_latency) {
        tune.splicers[voice].init();
        tune.playing[voice] = true;

        return;
    }

    const context = tune.context_of(voice);
    const latency: f64 = @floatFromInt(tune.latency);
    const reach: f64 = @floatFromInt(context.reach);
    const floor = @as(f64, @floatFromInt(context.end)) + reach;
    var index = tune.marks.nearest(floor - latency - context.delay);
    var mark = @as(f64, @floatFromInt(tune.marks.get(index).position)) + latency + context.delay;

    while (mark - reach < @as(f64, @floatFromInt(context.end - frame_samples))) {
        index += 1;

        assert(index < tune.marks.count);

        mark = @as(f64, @floatFromInt(tune.marks.get(index).position)) + latency + context.delay;
    }

    tune.voices[voice].init(mark);
    tune.playing[voice] = true;

    assert(mark - reach >= @as(f64, @floatFromInt(context.end - frame_samples)));
}

fn key_fill(tune: *Tune) void {
    assert(tune.running);
    assert(tune.latency + frame_samples < History.capacity);

    const first = tune.history.written - tune.latency - frame_samples;

    for (&tune.buses.key, 0..) |*sample, offset| sample.* = tune.history.at(first + offset);
}

fn buses_mix(tune: *Tune) void {
    assert(tune.running);
    assert(Choir.voices_max <= Track.voices_max);

    const buses = &tune.buses;
    const targets = gains_of(&tune.settings.pans);
    const level_start = tune.lead_level;
    const level_delta = tune.settings.lead_level - level_start;

    buses.modulator = buses.voices[0];

    for (&buses.voices[0], &Stereo.shares) |*sample, share| {
        sample.* *= level_start + level_delta * share;
    }

    buses.lead = .silent;
    buses.harmony = .silent;

    for (&buses.voices, tune.gains, targets, 0..) |*voice, start_gains, end_gains, index| {
        const ramp: Stereo.Ramp = .{ .end = end_gains, .start = start_gains };
        const backing = index > 0 and index < Corrector.double_voice;
        const bus = if (backing) &buses.harmony else &buses.lead;

        bus.add_ramp(voice, ramp);
    }

    const singers: Choir.Outputs = .{ .harmony = &buses.harmony, .lead = &buses.lead };

    tune.choir.process(&tune.settings.choir, buses.voices[0..Choir.voices_max], singers);
    tune.master.process(&tune.settings.master, &buses.key, &buses.harmony);

    for (&buses.wet.left, buses.lead.left, buses.harmony.left) |*wet, lead, harmony| {
        wet.* = lead + harmony;
    }

    for (&buses.wet.right, buses.lead.right, buses.harmony.right) |*wet, lead, harmony| {
        wet.* = lead + harmony;
    }

    tune.gains = targets;
    tune.lead_level = tune.settings.lead_level;
}

fn gains_of(pans: *const [Track.voices_max]f32) [Track.voices_max]Stereo.Gains {
    assert(pans.len == Track.voices_max);
    assert(Track.voices_max == 6);

    var result: [Track.voices_max]Stereo.Gains = undefined;

    for (&result, pans) |*gains, pan| gains.* = Stereo.gains_of(pan);

    return result;
}

fn vocode(tune: *Tune) void {
    assert(tune.running);
    assert(tune.settings.vocoder_level >= 0);

    const level_start = tune.vocoder_level;
    const level_end = tune.settings.vocoder_level;

    tune.vocoder_level = level_end;

    if (level_start == 0) {
        if (level_end == 0) return;
    }

    const buses = &tune.buses;
    const notes = tune.notes_of();
    var synth = tune.settings.synth;

    synth.mask = tune.mask_of();
    tune.synth.process(&synth, &notes, &buses.carrier);

    const signals: Vocoder.Signals = .{
        .carrier = &buses.carrier,
        .modulator = &buses.modulator,
        .voiced = notes.voiced,
    };

    tune.vocoder.process(&tune.settings.vocoder, &signals, &buses.vocoded);

    const level_delta = level_end - level_start;

    for (&Stereo.shares, 0..) |share, index| {
        const level = level_start + level_delta * share;
        const left = &buses.wet.left[index];
        const right = &buses.wet.right[index];

        left.* += (buses.vocoded.left[index] - left.*) * level;
        right.* += (buses.vocoded.right[index] - right.*) * level;
    }
}

fn mask_of(tune: *const Tune) scale.Mask {
    assert(tune.running);
    assert(@backingInt(tune.place.key) < scale.pitch_classes);

    const allowed = scale.mask_of(tune.place.scale, tune.place.key);
    const result = allowed & ~tune.controls.tuning.removed;

    if (result == 0) return std.math.maxInt(scale.Mask);

    return result;
}

fn notes_of(tune: *const Tune) Synth.Notes {
    assert(tune.running);
    assert(Synth.notes_max == Corrector.harmony_voices + 1);

    const time = tune.render_time();
    var result: Synth.Notes = .{ .frequencies = @splat(0), .voiced = false };
    const lead = tune.track.point(time, 0);
    const base = frequency_of_point(lead);

    if (base <= 0) return result;

    result.voiced = true;
    result.frequencies[0] = base;

    switch (tune.controls.synth.notes) {
        .lead => {},
        .harmony => {
            for (1..Synth.notes_max) |voice| {
                const point = tune.track.point(time, @intCast(voice));

                if (point.gain > 0) result.frequencies[voice] = point.frequency;
            }
        },
        .chord => tune.chord_fill(&result, base),
    }

    return result;
}

fn chord_fill(tune: *const Tune, notes: *Synth.Notes, base: f32) void {
    assert(base > 0);
    assert(notes.voiced);

    const harmony = tune.controls.harmony;
    const mask = scale.chord_mask_of(harmony.chord, harmony.chord_root);
    const pitch = Corrector.pitch_of(base);
    const note: i32 = std.math.clamp(@as(i32, @intFromFloat(@round(pitch))), 24, 100);
    var current = scale.step(mask, .{ .note = note + 1, .steps = -1 });

    for (notes.frequencies[1..]) |*frequency| {
        current = scale.step(mask, .{ .note = current, .steps = 1 });
        frequency.* = Corrector.frequency_of(@floatFromInt(current - 12));
    }
}

fn frequency_of_point(point: Track.Point) f32 {
    assert(point.gain >= 0);
    assert(point.period >= 0);

    if (!point.voiced) return 0;
    if (point.period <= 0) return 0;

    const result = if (point.frequency > 0) point.frequency else frequency_of_period(point.period);

    assert(result > 0);

    return @min(result, Synthesis.frequency_max);
}

fn status_of(tune: *const Tune, wanted: bool) Status {
    assert(tune.running);
    assert(tune.latency < 48 * 255);

    const found = tune.key_finder.found;
    var result = Status.idle;

    result.active = wanted;
    result.latency_ms = @intCast(@divFloor(tune.latency, 48));
    result.key = found.key;
    result.key_known = found.known and tune.controls.correction.key_detection;
    result.key_minor = found.minor;
    result.input = tune.input;
    result.frozen = tune.performance.freeze;
    result.moving = tune.corrector.moving();

    const report = tune.corrector.report;

    if (!report.voiced) return result;

    const pitch = std.math.clamp(report.input_pitch, 0, 127);
    const note = @round(pitch);

    result.voiced = true;
    result.note = @intFromFloat(note);
    result.cents = @intFromFloat(std.math.clamp(@round((pitch - note) * 100), -50, 50));
    result.correction_cents = @intFromFloat(@round(report.correction_cents));

    if (report.target) |target| {
        result.targeted = true;
        result.target = @intCast(std.math.clamp(target, 0, 127));
    }

    return result;
}

fn frequency_of(estimate: Detector.Estimate) f32 {
    assert(estimate.voiced);
    assert(estimate.period > 0);

    return frequency_of_period(estimate.period);
}

fn frequency_of_period(period: f32) f32 {
    assert(period > 0);
    assert(std.math.isFinite(period));

    return @as(f32, @floatFromInt(sample_rate)) / period;
}

fn settings_of(controls: *const Controls) Settings {
    assert(controls.valid());
    assert(Corrector.harmony_voices == 4);

    const result: Settings = .{
        .aspiration = aspiration_settings_of(controls.aspiration),
        .choir = choir_settings_of(controls),
        .corrector = corrector_settings_of(controls),
        .lead_level = fraction_of(controls.lead.level),
        .master = master_settings_of(controls.master),
        .mutator = mutator_settings_of(controls),
        .pans = pans_of(controls),
        .rack = rack_settings_of(controls),
        .synth = synth_settings_of(controls.synth),
        .tract = tract_settings_of(controls),
        .vocoder = vocoder_settings_of(controls),
        .vocoder_level = fraction_of(controls.vocoder.level_percent),
    };

    assert(result.tract.valid());

    return result;
}

fn corrector_settings_of(controls: *const Controls) Corrector.Settings {
    assert(controls.valid());
    assert(controls.correction.throat_percent >= 50);

    const correction = controls.correction;
    const tuning = controls.tuning;
    const motion = controls.motion;

    const result: Corrector.Settings = .{
        .backing = backing_settings_of(controls.backing),
        .bypassed = tuning.bypassed,
        .classic = correction.classic,
        .detune_cents = tuning.detune_cents,
        .double = double_settings_of(controls.double),
        .enabled = correction.enabled,
        .flex = fraction_of(correction.flex_percent),
        .formant = correction.formant,
        .harmony = harmony_settings_of(controls),
        .humanize = fraction_of(correction.humanize_percent),
        .motion = .{
            .pattern = motion.pattern,
            .step_ms = motion.division.duration_ms(motion.tempo_bpm),
            .style = motion.style,
            .trigger = motion.trigger,
        },
        .natural_vibrato_db = @floatFromInt(correction.natural_vibrato_db),
        .removed = tuning.removed,
        .retune_ms = @floatFromInt(correction.retune_ms),
        .temperament = tuning.temperament,
        .throat = fraction_of(correction.throat_percent),
        .transpose = @floatFromInt(tuning.transpose_semitones),
        .vibrato = vibrato_settings_of(controls.vibrato),
    };

    assert(result.throat >= 0.5);
    assert(result.throat <= 1.8);

    return result;
}

fn harmony_settings_of(controls: *const Controls) Corrector.Harmony {
    assert(controls.valid());
    assert(Corrector.harmony_voices == 4);

    const harmony = controls.harmony;
    const voices = controls.voices;
    const character = controls.character;

    const result: Corrector.Harmony = .{
        .chord = harmony.chord,
        .chord_root = harmony.chord_root,
        .degree = harmony.degree,
        .intervals = .{
            harmony.interval_1,
            harmony.interval_2,
            harmony.interval_3,
            harmony.interval_4,
        },
        .inversion = harmony.inversion,
        .levels = .{
            fraction_of(voices.level_1),
            fraction_of(voices.level_2),
            fraction_of(voices.level_3),
            fraction_of(voices.level_4),
        },
        .mode = harmony.mode,
        .register = harmony.register,
        .spread = harmony.spread,
        .throats = .{
            fraction_of(character.throat_1),
            fraction_of(character.throat_2),
            fraction_of(character.throat_3),
            fraction_of(character.throat_4),
        },
    };

    for (result.throats) |throat| assert(throat >= 0.5);

    return result;
}

fn backing_settings_of(backing: Controls.Backing) Corrector.Backing {
    assert(backing.padding == 0);
    assert(backing.vibrato_rate_tenths >= 1);

    const swinging = backing.vibrato_pitch_cents > 0 or backing.vibrato_amplitude_percent > 0;

    return .{
        .glide_ms = @floatFromInt(backing.glide_ms),
        .naturalize = fraction_of(backing.naturalize_percent),
        .pitch_variation = fraction_of(backing.pitch_variation_percent),
        .timing_variation = fraction_of(backing.timing_variation_percent),
        .vibrato = .{
            .amplitude = fraction_of(backing.vibrato_amplitude_percent),
            .formant = 0,
            .onset_delay_ms = @as(f32, @floatFromInt(backing.vibrato_delay_tens)) * 10,
            .onset_rate_ms = backing_onset_rate_ms,
            .pitch_cents = @floatFromInt(backing.vibrato_pitch_cents),
            .rate_hz = @as(f32, @floatFromInt(backing.vibrato_rate_tenths)) / 10,
            .shape = if (swinging) .sine else .none,
            .variation = 0,
        },
    };
}

fn double_settings_of(double: Controls.Double) Corrector.Double {
    assert(double.padding == 0);
    assert(double.level <= 100);

    return .{
        .level = fraction_of(double.level),
        .pitch_variation = fraction_of(double.pitch_variation_percent),
        .timbre = fraction_of(double.timbre),
        .timing_variation = fraction_of(double.timing_variation_percent),
        .vibrato = fraction_of(double.vibrato),
    };
}

fn vibrato_settings_of(vibrato: Controls.Vibrato) Corrector.Vibrato {
    assert(vibrato.rate_tenths >= 1);
    assert(vibrato.padding == 0);

    return .{
        .amplitude = fraction_of(vibrato.amplitude_percent),
        .formant = fraction_of(vibrato.formant_percent),
        .onset_delay_ms = @as(f32, @floatFromInt(vibrato.onset_delay_tens)) * 10,
        .onset_rate_ms = @as(f32, @floatFromInt(vibrato.onset_rate_tens)) * 10,
        .pitch_cents = @floatFromInt(vibrato.pitch_cents),
        .rate_hz = @as(f32, @floatFromInt(vibrato.rate_tenths)) / 10,
        .shape = vibrato.shape,
        .variation = fraction_of(vibrato.variation_percent),
    };
}

fn pans_of(controls: *const Controls) [Track.voices_max]f32 {
    assert(controls.valid());
    assert(Corrector.double_voice == 5);

    const voices = controls.voices;
    const width = fraction_of(controls.master.width_percent);

    return .{
        fraction_of(controls.lead.pan),
        fraction_of(voices.pan_1) * width,
        fraction_of(voices.pan_2) * width,
        fraction_of(voices.pan_3) * width,
        fraction_of(voices.pan_4) * width,
        fraction_of(controls.double.pan),
    };
}

fn choir_settings_of(controls: *const Controls) Choir.Settings {
    assert(controls.valid());
    assert(Choir.voices_max == 5);

    const choir = controls.choir;
    const pans = pans_of(controls);

    return .{
        .flags = .{ choir.lead, choir.voice_1, choir.voice_2, choir.voice_3, choir.voice_4 },
        .level = fraction_of(choir.level_percent),
        .pans = pans[0..Choir.voices_max].*,
        .pitch = fraction_of(choir.pitch_percent),
        .singers = choir.singers.count(),
        .spread = fraction_of(choir.spread_percent),
        .timing = fraction_of(choir.timing_percent),
        .vibrato = fraction_of(choir.vibrato_percent),
    };
}

fn master_settings_of(master: Controls.Master) Master.Settings {
    assert(master.padding == 0);
    assert(master.gate_db <= 0);

    return .{
        .attack_ms = @floatFromInt(master.attack_ms),
        .gate_db = @floatFromInt(master.gate_db),
        .high_cut_hz = @as(f32, @floatFromInt(master.high_cut_hundreds)) * 100,
        .low_cut_hz = @floatFromInt(master.low_cut_hz),
        .release_ms = @floatFromInt(master.release_ms),
    };
}

fn mutator_settings_of(controls: *const Controls) Mutator.Settings {
    assert(controls.valid());
    assert(Mutator.segment_samples_min < Mutator.segment_samples_max);

    const mutator = controls.mutator;
    const minimum: f32 = @floatFromInt(Mutator.segment_samples_min);
    const maximum: f32 = @floatFromInt(Mutator.segment_samples_max);
    const samples_per_ms: f32 = @as(f32, @floatFromInt(sample_rate)) / 1000;
    const tempo_bpm: u32 = controls.motion.tempo_bpm;
    const dialect = fraction_of(mutator.dialect_percent);

    const samples: f32 = if (mutator.synchronize)
        mutator.division.duration_ms(tempo_bpm) * samples_per_ms
    else
        minimum * std.math.pow(f32, maximum / minimum, dialect);

    const segment: u32 = @intFromFloat(@round(std.math.clamp(samples, minimum, maximum)));

    assert(segment >= Mutator.segment_samples_min);
    assert(segment <= Mutator.segment_samples_max);

    return .{
        .alienize = mutator.alienize,
        .mix = fraction_of(mutator.mix_percent),
        .mutation = mutator.mutation,
        .segment_samples = segment,
    };
}

fn rack_settings_of(controls: *const Controls) Rack.Settings {
    assert(controls.valid());
    assert(Rack.slots_max == 4);

    const rack = controls.rack;
    const pads = controls.pads;

    return .{
        .gain_db = @floatFromInt(rack.gain_db),
        .slots = .{
            .{
                .kind = rack.effect_1,
                .horizontal = fraction_of(pads.x_1),
                .vertical = fraction_of(pads.y_1),
            },
            .{
                .kind = rack.effect_2,
                .horizontal = fraction_of(pads.x_2),
                .vertical = fraction_of(pads.y_2),
            },
            .{
                .kind = rack.effect_3,
                .horizontal = fraction_of(pads.x_3),
                .vertical = fraction_of(pads.y_3),
            },
            .{
                .kind = rack.effect_4,
                .horizontal = fraction_of(pads.x_4),
                .vertical = fraction_of(pads.y_4),
            },
        },
    };
}

fn synth_settings_of(synth: Controls.Synth) Synth.Settings {
    assert(synth.padding == 0);
    assert(synth.width_percent >= 5);

    return .{
        .detune_cents = @floatFromInt(synth.detune_cents),
        .glide_ms = @as(f32, @floatFromInt(synth.glide_tens)) * 10,
        .intervals = .{ synth.interval_1, synth.interval_2 },
        .mask = std.math.maxInt(scale.Mask),
        .mix = fraction_of(synth.mix_percent),
        .octaves = .{ synth.octave_1, synth.octave_2 },
        .waves = .{ synth.wave_1, synth.wave_2 },
        .width = fraction_of(synth.width_percent),
    };
}

fn vocoder_settings_of(controls: *const Controls) Vocoder.Settings {
    assert(controls.valid());
    assert(controls.vocoder.attack_ms >= 1);

    const vocoder = controls.vocoder;
    const synth = controls.synth;

    return .{
        .attack_ms = @floatFromInt(vocoder.attack_ms),
        .chorus = fraction_of(vocoder.chorus_percent),
        .emphasis = fraction_of(vocoder.emphasis_percent),
        .model = vocoder.model,
        .noise = fraction_of(synth.noise_percent),
        .noise_sensitivity = fraction_of(synth.noise_sensitivity_percent),
        .release_ms = @as(f32, @floatFromInt(vocoder.release_tens)) * 10,
        .slide_semitones = @floatFromInt(vocoder.slide_semitones),
        .smear = fraction_of(vocoder.smear_percent),
        .stretch = fraction_of(vocoder.stretch_percent),
    };
}

fn aspiration_settings_of(aspiration: Controls.Aspiration) Aspiration.Settings {
    assert(aspiration.padding == 0);
    assert(aspiration.eq_frequency_hz >= 50);

    return .{
        .eq_frequency_hz = @floatFromInt(aspiration.eq_frequency_hz),
        .eq_gain_db = @floatFromInt(aspiration.eq_gain_db),
        .eq_quality = @as(f32, @floatFromInt(aspiration.eq_quality_tenths)) / 10,
        .level_db = @floatFromInt(aspiration.level_db),
    };
}

fn tract_settings_of(controls: *const Controls) Tract.Settings {
    assert(controls.valid());
    assert(Tract.points_count == 5);

    const throat = controls.throat;
    const contour = controls.contour;

    var points = [_]Point{
        .{ .position = fraction_of(throat.position_2), .width = fraction_of(contour.width_2) },
        .{ .position = fraction_of(throat.position_3), .width = fraction_of(contour.width_3) },
        .{ .position = fraction_of(throat.position_4), .width = fraction_of(contour.width_4) },
        .{ .position = fraction_of(throat.position_5), .width = fraction_of(contour.width_5) },
    };

    points_order(&points);

    const result: Tract.Settings = .{
        .breath = fraction_of(throat.breath_percent),
        .breath_cut_hz = @as(f32, @floatFromInt(throat.breath_cut_hundreds)) * 100,
        .contour = .{
            fraction_of(contour.width_1),
            points[0].width,
            points[1].width,
            points[2].width,
            points[3].width,
        },
        .glottis = throat.glottis,
        .glottis_source = throat.glottis_source,
        .positions = .{
            points[0].position,
            points[1].position,
            points[2].position,
            points[3].position,
        },
        .pulse = fraction_of(throat.pulse_percent),
        .width = fraction_of(throat.width_percent),
    };

    assert(result.valid());

    return result;
}

fn points_order(points: *[Tract.points_count - 1]Point) void {
    assert(points.len == 4);
    assert(position_gap * points.len < 1);

    for (1..points.len) |sorted| {
        var index = sorted;

        while (index > 0) : (index -= 1) {
            if (points[index].position < points[index - 1].position) {
                std.mem.swap(Point, &points[index], &points[index - 1]);
            } else {
                break;
            }
        }
    }

    for (1..points.len) |index| {
        const lowest = points[index - 1].position + position_gap;

        points[index].position = @max(points[index].position, lowest);
    }

    points[points.len - 1].position = @min(points[points.len - 1].position, 1 - position_gap);

    for (0..points.len - 1) |offset| {
        const index = points.len - 2 - offset;
        const highest = points[index + 1].position - position_gap;

        points[index].position = @min(points[index].position, highest);
    }

    assert(points[0].position > 0);
    assert(points[points.len - 1].position < 1);
}

fn fraction_of(value: anytype) f32 {
    comptime assert(@typeInfo(@TypeOf(value)) == .int);

    const whole: f32 = @floatFromInt(value);

    assert(whole >= -100);
    assert(whole <= 180);

    return whole / 100;
}

const testing = std.testing;
const Singer = @import("testing/singer.zig");

test Tune {
    const tune = try testing.allocator.create(Tune);
    defer testing.allocator.destroy(tune);

    const controls = Tune.controls_of(.hard_tune, Tune.setup_of(&Tune.Controls.neutral));

    tune.init(&controls);

    const rate: f32 = @floatFromInt(Tune.sample_rate);
    const step: f32 = std.math.tau * 215 / rate;
    var phase: f32 = 0;
    var frame: [Tune.frame_samples]f32 = undefined;
    var output: Tune.Stereo = undefined;

    for (0..80) |_| {
        for (&frame) |*sample| {
            sample.* = 0.3 * @sin(phase);
            phase = @mod(phase + step, std.math.tau);
        }

        tune.process(&frame, &output);
    }

    const latency_ms = @divFloor(Tune.latency_of(.alto_tenor), 48);

    try testing.expect(tune.status.voiced);
    try testing.expectEqual(@as(u7, 57), tune.status.target);
    try testing.expect(tune.status.correction_cents > 30);
    try testing.expectEqual(latency_ms, tune.status.latency_ms);
    try testing.expectEqualSlices(f32, &output.left, &output.right);
}

test Controls {
    var controls = Tune.controls_of(.hard_tune, Tune.setup_of(&Tune.Controls.neutral));

    controls.correction.key = .d_natural;
    controls.correction.scale = .major;
    controls.set(.correction_retune_ms, 40);

    const range = Tune.range_of(.correction_retune_ms);

    try testing.expect(controls.valid());
    try testing.expect(controls.active());
    try testing.expectEqual(@as(i32, 40), controls.get(.correction_retune_ms));
    try testing.expectEqual(@as(i32, 0), range.minimum);
    try testing.expectEqual(@as(i32, 400), range.maximum);
    try testing.expectEqual(@as(?Preset, null), Tune.preset_of(&controls));
}

test configure {
    const tune = try testing.allocator.create(Tune);
    defer testing.allocator.destroy(tune);

    const rate: f32 = @floatFromInt(Tune.sample_rate);
    const setup = Tune.setup_of(&Tune.Controls.neutral);
    var tone: [Tune.frame_samples]f32 = undefined;
    var output: Tune.Stereo = undefined;

    for (&tone, 0..) |*sample, index| {
        const time = @as(f32, @floatFromInt(index)) / rate;

        sample.* = 0.3 * @sin(std.math.tau * 300 * time);
    }

    tune.init(&Tune.controls_of(.hard_tune, setup));

    for (0..20) |_| tune.process(&tone, &output);

    try testing.expect(!tune.idle());

    tune.configure(&Tune.controls_of(.none, setup));

    for (0..20) |_| tune.process(&tone, &output);

    tune.process(&tone, &output);

    try testing.expect(tune.idle());
    try testing.expectEqualSlices(f32, &tone, &output.left);
    try testing.expectEqualSlices(f32, &tone, &output.right);
}

test perform {
    const tune = try testing.allocator.create(Tune);
    defer testing.allocator.destroy(tune);

    var controls = Tune.controls_of(.hard_tune, Tune.setup_of(&Tune.Controls.neutral));

    controls.motion.pattern = .octave;
    controls.motion.trigger = .momentary;
    tune.init(&controls);
    tune.perform(.{ .freeze = true, .play = true });

    try testing.expect(tune.performance.freeze);
    try testing.expect(tune.performance.play);

    tune.perform(.rest);

    try testing.expect(!tune.performance.play);
}

const Session = struct {
    output: Stereo,
    singer: Singer,
    tune: Tune,

    fn open(session: *Session, controls: *const Controls) void {
        assert(controls.valid());
        assert(frame_samples == Stereo.frame_samples);

        session.singer.init(0xc0ffee);
        session.tune.init(controls);
    }

    fn step(session: *Session, phrase: Singer.Phrase, mono: *[frame_samples]f32) void {
        assert(phrase.frequency_start > 0);
        assert(mono.len == frame_samples);

        var input: [frame_samples]f32 = undefined;

        session.singer.sing(&phrase, &input);
        session.tune.process(&input, &session.output);

        for (mono, session.output.left, session.output.right) |*sample, left, right| {
            sample.* = (left + right) / 2.0;
        }
    }

    fn melody_levels(session: *Session) Levels {
        assert(session.tune.controls.valid());
        assert(melody_notes.len == 12);

        var levels: Levels = .zero;
        var input: [frame_samples]f32 = undefined;

        for (0..2) |pass| {
            for (melody_notes) |note| {
                for (0..12) |_| {
                    session.singer.sing(&phrase_at(note - 12), &input);
                    session.tune.process(&input, &session.output);

                    if (pass > 0) levels.add(.{ .dry = &input, .wet = &session.output });
                }
            }
        }

        assert(levels.dry_energy > 0);

        return levels;
    }

    fn sing(session: *Session, phrase: Singer.Phrase, frames: u32, output: []f32) void {
        assert(output.len == frames * frame_samples);
        assert(phrase.frequency_start > 0);

        for (0..frames) |index| {
            session.step(phrase, output[index * frame_samples ..][0..frame_samples]);
        }
    }

    fn sing_stereo(session: *Session, phrase: Singer.Phrase, channels: *const Channels) void {
        assert(channels.left.len == channels.right.len);
        assert(channels.left.len % frame_samples == 0);
        assert(phrase.frequency_start > 0);

        var mono: [frame_samples]f32 = undefined;
        const frames = @divExact(channels.left.len, frame_samples);

        for (0..frames) |index| {
            const start_index = index * frame_samples;

            session.step(phrase, &mono);
            @memcpy(channels.left[start_index..][0..frame_samples], &session.output.left);
            @memcpy(channels.right[start_index..][0..frame_samples], &session.output.right);
        }
    }
};

const Channels = struct {
    left: []f32,
    right: []f32,
};

fn measured_pitch(samples: []const f32) !f32 {
    assert(samples.len >= 8 * frame_samples);
    assert(samples.len % frame_samples == 0);

    const history = try testing.allocator.create(History);
    defer testing.allocator.destroy(history);

    var detector: Detector = undefined;
    var found = Detector.Estimate.silent;
    var index: usize = 0;

    history.init();
    detector.init();

    while (index + frame_samples <= samples.len) : (index += frame_samples) {
        const frame = samples[index..][0..frame_samples];

        history.append(frame);
        detector.push(frame);
        found = detector.estimate(history, .{ .input = .alto_tenor, .tracking_percent = 50 });
    }

    try testing.expect(found.voiced);

    return Corrector.pitch_of(frequency_of(found));
}

test "neutral controls keep the stage idle and the samples untouched" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    session.open(&Controls.neutral);

    var frame: [frame_samples]f32 = undefined;

    session.singer.sing(&.{ .frequency_end = 220, .frequency_start = 220 }, &frame);
    session.tune.process(&frame, &session.output);

    try testing.expectEqualSlices(f32, &frame, &session.output.left);
    try testing.expectEqualSlices(f32, &frame, &session.output.right);
    try testing.expect(session.tune.idle());
    try testing.expectEqual(Status.idle, session.tune.status);
}

test "a flat note in C major comes out on the scale note" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    var controls = Controls.neutral;

    controls.correction.enabled = true;
    controls.correction.scale = .major;
    controls.correction.retune_ms = 0;
    session.open(&controls);

    const frames: u32 = 80;
    const output = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(output);

    const flat = Corrector.frequency_of(63.6);

    session.sing(.{ .frequency_end = flat, .frequency_start = flat }, frames, output);

    const pitch = try measured_pitch(output[output.len - 30 * frame_samples ..]);
    const latency_ms: u8 = @intCast(@divFloor(latency_of(.alto_tenor), 48));

    try testing.expect(@abs(pitch - 64) < 0.03);
    try testing.expect(session.tune.status.voiced);
    try testing.expectEqual(@as(u7, 64), session.tune.status.target);
    try testing.expect(session.tune.status.correction_cents > 35);
    try testing.expectEqual(latency_ms, session.tune.status.latency_ms);
}

test "a harmony voice a fifth up sounds beside the lead" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    var controls = Controls.neutral;

    controls.harmony.mode = .fixed;
    controls.harmony.interval_1 = 7;
    controls.backing.pitch_variation_percent = 0;
    controls.backing.timing_variation_percent = 0;
    controls.voices.level_1 = 100;
    session.open(&controls);

    const frames: u32 = 70;
    const output = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(output);

    session.sing(.{ .frequency_end = 220, .frequency_start = 220, .vowel = .pure }, frames, output);

    const tail = output[output.len - 20 * frame_samples ..];
    const lead = goertzel(tail, 220);
    const fifth = goertzel(tail, 220 * std.math.exp2(7.0 / 12.0));

    try testing.expect(fifth > 0.5 * lead);
    try testing.expect(lead > 0.5 * fifth);
}

fn goertzel(samples: []const f32, frequency: f32) f32 {
    assert(samples.len > 0);
    assert(frequency > 0);

    const rate: f32 = @floatFromInt(sample_rate);
    const omega: f32 = std.math.tau * frequency / rate;
    const coefficient = 2 * @cos(omega);
    var previous: f32 = 0;
    var earlier: f32 = 0;

    for (samples) |sample| {
        const current = sample + coefficient * previous - earlier;

        earlier = previous;
        previous = current;
    }

    const power = previous * previous + earlier * earlier - coefficient * previous * earlier;
    const result = @sqrt(@max(power, 0));

    assert(std.math.isFinite(result));

    return result;
}

test "turning everything off fades back to the dry voice and goes idle" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    var controls = Controls.neutral;

    controls.correction.enabled = true;
    session.open(&controls);

    const output = try testing.allocator.alloc(f32, 30 * frame_samples);
    defer testing.allocator.free(output);

    session.sing(.{ .frequency_end = 247, .frequency_start = 247 }, 30, output);

    try testing.expect(session.tune.mix == 1);

    session.tune.configure(&Controls.neutral);
    session.sing(.{ .frequency_end = 247, .frequency_start = 247 }, 30, output);

    try testing.expect(session.tune.idle());

    var frame: [frame_samples]f32 = undefined;

    session.singer.sing(&.{ .frequency_end = 247, .frequency_start = 247 }, &frame);
    session.tune.process(&frame, &session.output);

    try testing.expectEqualSlices(f32, &frame, &session.output.left);
    try testing.expectEqualSlices(f32, &frame, &session.output.right);
}

test "low latency mode tunes the note with a delay of a few milliseconds" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    var controls = Controls.neutral;

    controls.correction.enabled = true;
    controls.correction.low_latency = true;
    controls.correction.scale = .major;
    controls.correction.retune_ms = 0;
    session.open(&controls);

    const frames: u32 = 60;
    const output = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(output);

    const flat = Corrector.frequency_of(63.6);

    session.sing(.{ .frequency_end = flat, .frequency_start = flat }, frames, output);

    const pitch = try measured_pitch(output[output.len - 30 * frame_samples ..]);

    try testing.expect(@abs(pitch - 64) < 0.04);
    try testing.expectEqual(@as(u8, 0), session.tune.status.latency_ms);

    for (session.tune.splicers[0].delays) |delay| try testing.expect(delay < 600);
}

test "key detection finds the key of a sung melody and reports it" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    var controls = Controls.neutral;

    controls.correction.enabled = true;
    controls.correction.key_detection = true;
    controls.correction.scale = .chromatic;
    session.open(&controls);

    var frame: [frame_samples]f32 = undefined;

    for (0..3) |_| {
        for (melody_notes) |note| {
            for (0..12) |_| session.step(phrase_at(note - 12), &frame);
        }
    }

    try testing.expect(session.tune.status.key_known);
    try testing.expectEqual(Key.d_natural, session.tune.status.key);
    try testing.expect(!session.tune.status.key_minor);
}

const melody_notes = [_]f32{ 62, 66, 69, 67, 66, 64, 62, 69, 71, 69, 73, 74 };

const Listener = struct {
    detector: Detector,
    history: History,

    fn init(listener: *Listener) void {
        assert(History.capacity > frame_samples);
        assert(Detector.frame_samples == frame_samples);

        listener.history.init();
        listener.detector.init();
    }

    fn pitch_of(listener: *Listener, frame: *const [frame_samples]f32) ?f32 {
        assert(frame.len == frame_samples);
        assert(listener.history.written >= History.start);

        listener.history.append(frame);
        listener.detector.push(frame);

        const options: Detector.Options = .{ .input = .alto_tenor, .tracking_percent = 50 };
        const found = listener.detector.estimate(&listener.history, options);

        if (!found.voiced) return null;

        const result = Corrector.pitch_of(frequency_of(found));

        assert(std.math.isFinite(result));

        return result;
    }
};

const Levels = struct {
    dry_energy: f64,
    dry_peak: f32,
    wet_energy: f64,
    wet_peak: f32,

    const zero: Levels = .{ .dry_energy = 0, .dry_peak = 0, .wet_energy = 0, .wet_peak = 0 };

    fn add(levels: *Levels, heard: Heard) void {
        assert(heard.dry.len == heard.wet.left.len);
        assert(levels.dry_energy >= 0);

        for (heard.dry, heard.wet.left, heard.wet.right) |before, left, right| {
            assert(std.math.isFinite(left));
            assert(std.math.isFinite(right));

            levels.dry_energy += before * before;
            levels.wet_energy += (left * left + right * right) / 2.0;
            levels.dry_peak = @max(levels.dry_peak, @abs(before));
            levels.wet_peak = @max(levels.wet_peak, @abs(left), @abs(right));
        }
    }

    fn ratio_db(levels: *const Levels) f64 {
        assert(levels.dry_energy > 0);
        assert(levels.wet_energy > 0);

        const ratio: f64 = levels.wet_energy / levels.dry_energy;
        const result = 10 * std.math.log10(ratio);

        assert(std.math.isFinite(result));

        return result;
    }
};

const Heard = struct {
    dry: *const [frame_samples]f32,
    wet: *const Stereo,
};

const Span = struct {
    maximum: f32,
    minimum: f32,

    const empty: Span = .{ .maximum = -std.math.inf(f32), .minimum = std.math.inf(f32) };

    fn add(span: *Span, value: f32) void {
        assert(std.math.isFinite(value));
        assert(@abs(value) < 10_000);

        span.maximum = @max(span.maximum, value);
        span.minimum = @min(span.minimum, value);
    }

    fn width(span: Span) f32 {
        assert(span.maximum >= span.minimum);
        assert(std.math.isFinite(span.maximum));

        return span.maximum - span.minimum;
    }
};

fn phrase_at(note: f32) Singer.Phrase {
    assert(note > 20);
    assert(note < 100);

    const frequency = Corrector.frequency_of(note);

    return .{ .frequency_end = frequency, .frequency_start = frequency };
}

test "every preset keeps a sung melody within 3 dB of the dry voice" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    for (std.enums.values(Preset)) |preset| {
        session.open(&controls_of(preset, setup_of(&Controls.neutral)));

        const levels = session.melody_levels();

        errdefer std.debug.print("preset {t}: {d:.2} dB\n", .{ preset, levels.ratio_db() });

        try testing.expect(@abs(levels.ratio_db()) < 3);
        try testing.expect(levels.wet_peak < 2.5 * levels.dry_peak);
        try testing.expectEqual(preset != .none, session.tune.status.active);
    }
}

test "Hard tune lands a flat note on its semitone, and Vocoder and Deep voice follow it" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    const frames: u32 = 80;
    const output = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(output);

    const cases = [_]struct { pitch: f32, preset: Preset, tolerance: f32 }{
        .{ .pitch = 57, .preset = .hard_tune, .tolerance = 0.03 },
        .{ .pitch = 57, .preset = .vocoder, .tolerance = 0.05 },
        .{ .pitch = 45, .preset = .deep_voice, .tolerance = 0.05 },
    };

    for (cases) |case| {
        session.open(&controls_of(case.preset, setup_of(&Controls.neutral)));
        session.sing(phrase_at(56.6), frames, output);

        const pitch = try measured_pitch(output[output.len - 30 * frame_samples ..]);

        try testing.expect(@abs(pitch - case.pitch) < case.tolerance);
    }
}

test "Arpeggio and Scale run step through the scale above one held note" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    const listener = try testing.allocator.create(Listener);
    defer testing.allocator.destroy(listener);

    const cases = [_]struct { notes: []const u7, preset: Preset }{
        .{ .notes = &.{ 55, 59, 62, 67 }, .preset = .arpeggio },
        .{ .notes = &.{ 55, 57, 59, 60, 62, 64, 65, 67 }, .preset = .scale_run },
    };

    var frame: [frame_samples]f32 = undefined;

    for (cases) |case| {
        var counts: [128]u32 = @splat(0);
        var voiced: u32 = 0;

        session.open(&controls_of(case.preset, setup_of(&Controls.neutral)));
        listener.init();

        for (0..240) |index| {
            session.step(phrase_at(55.1), &frame);

            const pitch = listener.pitch_of(&frame) orelse continue;
            const note = @round(pitch);

            if (index < 20) continue;

            voiced += 1;

            if (@abs(pitch - note) < 0.3) counts[@intFromFloat(note)] += 1;
        }

        var matched: u32 = 0;

        for (case.notes) |note| {
            const count = counts[note];

            try testing.expect(count * case.notes.len * 2 >= voiced);

            matched += count;
        }

        try testing.expect(voiced > 180);
        try testing.expect(matched * 10 >= voiced * 7);
    }
}

test "Opera swells a wide vibrato into a held note after its onset delay" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    const listener = try testing.allocator.create(Listener);
    defer testing.allocator.destroy(listener);

    session.open(&controls_of(.opera, setup_of(&Controls.neutral)));
    listener.init();

    var early: Span = .empty;
    var late: Span = .empty;
    var crossings: u32 = 0;
    var side: ?bool = null;
    var frame: [frame_samples]f32 = undefined;

    for (0..220) |index| {
        session.step(phrase_at(57), &frame);

        const pitch = listener.pitch_of(&frame) orelse continue;
        const cents = 100 * (pitch - 57);
        const above = cents > 0;

        if (index >= 12) {
            if (index < 24) early.add(cents);
        }

        if (index < 120) continue;

        late.add(cents);

        if (side) |previous| {
            if (previous != above) crossings += 1;
        }

        side = above;
    }

    try testing.expect(early.width() < 20);
    try testing.expect(late.width() > 90);
    try testing.expect(late.width() < 160);
    try testing.expect(crossings >= 9);
    try testing.expect(crossings <= 16);
}

test "Harmony waits for the key, then sings a third above and a fourth below" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    const output = try testing.allocator.alloc(f32, 60 * frame_samples);
    defer testing.allocator.free(output);

    var held = phrase_at(50);

    held.vowel = .pure;
    session.open(&controls_of(.harmony, setup_of(&Controls.neutral)));
    session.sing(held, 60, output);

    const root = held.frequency_start;
    const third = Corrector.frequency_of(54);
    const fourth = Corrector.frequency_of(45);
    const before = output[40 * frame_samples ..];

    try testing.expect(!session.tune.status.key_known);
    try testing.expect(goertzel(before, third) < 0.05 * goertzel(before, root));
    try testing.expect(goertzel(before, fourth) < 0.05 * goertzel(before, root));

    for (0..3) |_| {
        for (melody_notes) |note| {
            var phrase = phrase_at(note - 12);

            phrase.vowel = .pure;
            session.sing(phrase, 12, output[0 .. 12 * frame_samples]);
        }
    }

    try testing.expect(session.tune.status.key_known);
    try testing.expectEqual(Key.d_natural, session.tune.status.key);

    session.sing(held, 60, output);

    const after = output[40 * frame_samples ..];

    try testing.expect(goertzel(after, third) > 0.2 * goertzel(after, root));
    try testing.expect(goertzel(after, fourth) > 0.2 * goertzel(after, root));
}

test "Duet waits for the key, then sings a third above on the right while the lead leans left" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    const frames: u32 = 60;
    const left = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(left);

    const right = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(right);

    const channels: Channels = .{ .left = left, .right = right };
    var held = phrase_at(50);

    held.vowel = .pure;
    session.open(&controls_of(.duet, setup_of(&Controls.neutral)));
    session.sing_stereo(held, &channels);

    const tones: Tones = .{ .lead = held.frequency_start, .voice = Corrector.frequency_of(54) };
    const before = tones_heard(&channels, tones);

    try testing.expect(!session.tune.status.key_known);
    try testing.expect(before.voice_left < 0.05 * before.lead_left);
    try testing.expect(before.voice_right < 0.05 * before.lead_left);
    try testing.expect(before.lead_left > 1.5 * before.lead_right);

    for (0..3) |_| {
        for (melody_notes) |note| {
            var phrase = phrase_at(note - 12);

            phrase.vowel = .pure;
            session.sing(phrase, 12, left[0 .. 12 * frame_samples]);
        }
    }

    try testing.expect(session.tune.status.key_known);
    try testing.expectEqual(Key.d_natural, session.tune.status.key);

    session.sing_stereo(held, &channels);

    const after = tones_heard(&channels, tones);

    try testing.expect(after.voice_right > 0.5 * after.lead_left);
    try testing.expect(after.voice_right > 1.5 * after.voice_left);
    try testing.expect(after.lead_left > 1.5 * after.lead_right);
}

test "Synth chord turns one sung note into the notes of a C major chord" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    const output = try testing.allocator.alloc(f32, 80 * frame_samples);
    defer testing.allocator.free(output);

    const dry = try testing.allocator.alloc(f32, 40 * frame_samples);
    defer testing.allocator.free(dry);

    const sung: Singer.Phrase = .{ .frequency_end = 200, .frequency_start = 200 };
    var singer: Singer = undefined;

    singer.init(0xc0ffee);
    singer.sing(&sung, dry);
    session.open(&controls_of(.synth_chord, setup_of(&Controls.neutral)));
    session.sing(sung, 80, output);

    const wet = output[output.len - 40 * frame_samples ..];
    const lead = goertzel(wet, Corrector.frequency_of(55));

    for ([_]f32{ 52, 60, 64 }) |note| {
        const frequency = Corrector.frequency_of(note);
        const added = goertzel(wet, frequency);

        try testing.expect(added > 0.15 * lead);
        try testing.expect(added > 10 * goertzel(dry, frequency));
    }
}

test "Backwards turns a rising glide into falling steps" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    const listener = try testing.allocator.create(Listener);
    defer testing.allocator.destroy(listener);

    const setup = setup_of(&Controls.neutral);
    const dry = glide_heard(session, listener, &controls_of(.none, setup));
    const reversed = glide_heard(session, listener, &controls_of(.backwards, setup));

    try testing.expectEqual(@as(u32, 0), dry.falling);
    try testing.expect(dry.rising * 10 >= dry.count * 9);
    try testing.expect(reversed.falling * 4 >= reversed.count * 3);
    try testing.expect(reversed.rising * 10 < reversed.count);
}

fn glide_heard(session: *Session, listener: *Listener, controls: *const Controls) Steps {
    assert(controls.valid());
    assert(!controls.correction.enabled);

    const frames = 140;
    const frames_settling = 30;
    const note_step: f32 = 0.12;
    const step_threshold: f32 = 0.05;
    var frame: [frame_samples]f32 = undefined;
    var pitches: [frames]?f32 = undefined;

    session.open(controls);
    listener.init();

    for (&pitches, 0..) |*pitch, index| {
        const note = 48 + note_step * @as(f32, @floatFromInt(index));

        const phrase: Singer.Phrase = .{
            .frequency_end = Corrector.frequency_of(note + note_step),
            .frequency_start = Corrector.frequency_of(note),
        };

        session.step(phrase, &frame);
        pitch.* = listener.pitch_of(&frame);
    }

    var result: Steps = .{ .count = frames - frames_settling - 1, .falling = 0, .rising = 0 };

    for (pitches[frames_settling .. frames - 1], pitches[frames_settling + 1 ..]) |earlier, later| {
        const before = earlier orelse continue;
        const after = later orelse continue;

        if (after < before - step_threshold) result.falling += 1;
        if (after > before + step_threshold) result.rising += 1;
    }

    assert(result.falling + result.rising <= result.count);

    return result;
}

const Steps = struct {
    count: u32,
    falling: u32,
    rising: u32,
};

fn fifth_heard(session: *Session, controls: *const Controls) !Measured {
    assert(controls.valid());
    assert(controls.voices.level_1 > 0);

    const frames: u32 = 70;
    const left = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(left);

    const right = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(right);

    session.open(controls);

    session.sing_stereo(.{ .frequency_end = 220, .frequency_start = 220, .vowel = .pure }, &.{
        .left = left,
        .right = right,
    });

    const fifth: f32 = 220 * std.math.exp2(7.0 / 12.0);

    return tones_heard(&.{ .left = left, .right = right }, .{ .lead = 220, .voice = fifth });
}

fn tones_heard(channels: *const Channels, tones: Tones) Measured {
    assert(channels.left.len == channels.right.len);
    assert(channels.left.len >= 20 * frame_samples);
    assert(tones.lead != tones.voice);

    const tail = channels.left.len - 20 * frame_samples;

    return .{
        .lead_left = goertzel(channels.left[tail..], tones.lead),
        .lead_right = goertzel(channels.right[tail..], tones.lead),
        .voice_left = goertzel(channels.left[tail..], tones.voice),
        .voice_right = goertzel(channels.right[tail..], tones.voice),
    };
}

const Measured = struct {
    lead_left: f32,
    lead_right: f32,
    voice_left: f32,
    voice_right: f32,
};

const Tones = struct {
    lead: f32,
    voice: f32,
};

test "a backing voice panned hard left keeps its power on the left while the lead stays centred" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    var controls = Controls.neutral;

    controls.harmony.mode = .fixed;
    controls.harmony.interval_1 = 7;
    controls.backing.pitch_variation_percent = 0;
    controls.backing.timing_variation_percent = 0;
    controls.voices.level_1 = 100;

    const centred = try fifth_heard(session, &controls);

    controls.voices.pan_1 = -100;

    const panned = try fifth_heard(session, &controls);

    controls.master.width_percent = 0;

    const narrowed = try fifth_heard(session, &controls);

    try testing.expectApproxEqRel(centred.voice_left, centred.voice_right, 1e-4);
    try testing.expectApproxEqRel(std.math.sqrt2 * centred.voice_left, panned.voice_left, 0.02);
    try testing.expect(panned.voice_right < 0.01 * panned.voice_left);
    try testing.expectApproxEqRel(panned.lead_left, panned.lead_right, 0.03);
    try testing.expectApproxEqRel(centred.voice_left, narrowed.voice_left, 1e-4);
    try testing.expectApproxEqRel(centred.voice_right, narrowed.voice_right, 1e-4);
}

test "the double sings the lead's note at its own level on its own side" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    const frames: u32 = 70;
    const left = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(left);

    const right = try testing.allocator.alloc(f32, frames * frame_samples);
    defer testing.allocator.free(right);

    var controls = Controls.neutral;

    controls.correction.enabled = true;
    controls.correction.retune_ms = 0;
    controls.lead.pan = -100;
    controls.double.level = 50;
    controls.double.pan = 100;
    controls.double.pitch_variation_percent = 0;
    controls.double.timing_variation_percent = 0;
    session.open(&controls);
    session.sing_stereo(phrase_at(56.8), &.{ .left = left, .right = right });

    const tail = left.len - 30 * frame_samples;
    const lead_pitch = try measured_pitch(left[tail..]);
    const double_pitch = try measured_pitch(right[tail..]);
    var lead_energy: f64 = 0;
    var double_energy: f64 = 0;

    for (left[tail..], right[tail..]) |lead, double| {
        lead_energy += @as(f64, lead) * lead;
        double_energy += @as(f64, double) * double;
    }

    const ratio: f64 = @sqrt(double_energy / lead_energy);

    try testing.expect(@abs(lead_pitch - 57) < 0.03);
    try testing.expect(@abs(double_pitch - 57) < 0.03);
    try testing.expectApproxEqRel(@as(f64, 0.5), ratio, 0.05);
}

test "Freeze holds the backing voices on their notes while the lead moves on" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    const output = try testing.allocator.alloc(f32, 50 * frame_samples);
    defer testing.allocator.free(output);

    var controls = Controls.neutral;

    controls.correction.enabled = true;
    controls.correction.retune_ms = 0;
    controls.harmony.mode = .fixed;
    controls.harmony.interval_1 = 7;
    controls.backing.pitch_variation_percent = 0;
    controls.backing.timing_variation_percent = 0;
    controls.voices.level_1 = 100;
    session.open(&controls);

    var first = phrase_at(57);
    var second = phrase_at(59);

    first.vowel = .pure;
    second.vowel = .pure;
    session.sing(first, 50, output);
    session.tune.perform(.{ .freeze = true, .play = false });
    session.sing(second, 50, output);

    const tail = output[output.len - 20 * frame_samples ..];
    const held = goertzel(tail, Corrector.frequency_of(64));
    const moved = goertzel(tail, Corrector.frequency_of(66));
    const lead = goertzel(tail, Corrector.frequency_of(59));

    try testing.expect(session.tune.status.frozen);
    try testing.expect(held > 0.5 * lead);
    try testing.expect(moved < 0.1 * held);
}

test "Play starts a momentary pattern and releasing it returns to the sung note" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    const listener = try testing.allocator.create(Listener);
    defer testing.allocator.destroy(listener);

    var controls = Controls.neutral;

    controls.correction.enabled = true;
    controls.correction.retune_ms = 0;
    controls.correction.scale = .major;
    controls.motion.pattern = .octave;
    controls.motion.trigger = .momentary;
    controls.motion.tempo_bpm = 60;
    controls.motion.division = .eighth;
    session.open(&controls);
    listener.init();

    var frame: [frame_samples]f32 = undefined;
    var octaves: u32 = 0;

    for (0..250) |index| {
        if (index == 100) session.tune.perform(.{ .freeze = false, .play = true });
        if (index == 230) session.tune.perform(.rest);

        session.step(phrase_at(55.1), &frame);

        const pitch = listener.pitch_of(&frame) orelse continue;

        if (index > 20) {
            if (index < 100) try testing.expect(@abs(pitch - 55) < 0.3);
        }

        if (@abs(pitch - 67) < 0.3) octaves += 1;
        if (index > 245) try testing.expect(@abs(pitch - 55) < 0.3);
    }

    try testing.expect(octaves > 40);
}

test "Auto input finds the singer's range and lowers the latency to match it" {
    const session = try testing.allocator.create(Session);
    defer testing.allocator.destroy(session);

    var controls = Controls.neutral;

    controls.correction.enabled = true;
    controls.correction.input = .auto;
    session.open(&controls);

    var frame: [frame_samples]f32 = undefined;

    for (0..12) |_| session.step(phrase_at(55), &frame);

    try testing.expectEqual(Input.auto, session.tune.status.input);
    try testing.expectEqual(@divFloor(latency_of(.auto), 48), session.tune.status.latency_ms);

    for (0..3) |_| {
        for (melody_notes) |note| {
            for (0..12) |_| session.step(phrase_at(note - 12), &frame);
        }
    }

    try testing.expectEqual(Input.alto_tenor, session.tune.status.input);
    try testing.expectEqual(@divFloor(latency_of(.alto_tenor), 48), session.tune.status.latency_ms);
    try testing.expect(latency_of(.alto_tenor) < latency_of(.auto));
}
