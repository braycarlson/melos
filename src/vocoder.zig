const std = @import("std");

const Biquad = @import("biquad.zig");
const History = @import("history.zig");
const Stereo = @import("stereo.zig");

const assert = std.debug.assert;

const Vocoder = @This();

active: u1,
banks: [2]Bank,
chorus: Chorus,
detector_high: Biquad,
detector_low: Biquad,
emphasis_state: f32,
gain: f32,
level: f32,
noise_state: u32,
previous: Settings,
unvoiced: f32,

pub const Model = enum(u5) {
    compact_eight,
    ringing_eight,
    classic_ten,
    telephone_ten,
    formant_twelve,
    warm_twelve,
    studio_sixteen,
    smooth_sixteen,
    broadcast_twenty,
    resonant_twenty,
    whisper_twenty,
    phonetic_twenty_two,
    wide_twenty_four,
    bright_twenty_eight,
    wide_thirty_two,
    dense_forty,
};

pub const Settings = struct {
    attack_ms: f32,
    chorus: f32,
    emphasis: f32,
    model: Model,
    noise: f32,
    noise_sensitivity: f32,
    release_ms: f32,
    slide_semitones: f32,
    smear: f32,
    stretch: f32,

    pub const default: Settings = .{
        .attack_ms = 3,
        .chorus = 0,
        .emphasis = 0.5,
        .model = .studio_sixteen,
        .noise = 0.5,
        .noise_sensitivity = 0.5,
        .release_ms = 40,
        .slide_semitones = 0,
        .smear = 0,
        .stretch = 0,
    };
};

pub const Signals = struct {
    carrier: *const [frame_samples]f32,
    modulator: *const [frame_samples]f32,
    voiced: bool,
};

const Bank = struct {
    analysis: [bands_max][stages_max]Biquad,
    envelopes: [bands_max]f32,
    key: Key,
    noise_weights: [bands_max]f32,
    synthesis: [bands_max][stages_max]Biquad,
    weights: [bands_max]f32,
};

const Cascade = struct {
    feedback_first: [stages_max][bands_max]f32,
    feedback_second: [stages_max][bands_max]f32,
    forward_first: [stages_max][bands_max]f32,
    forward_second: [stages_max][bands_max]f32,
    forward_zero: [stages_max][bands_max]f32,
    state_first: [stages_max][bands_max]f32,
    state_second: [stages_max][bands_max]f32,
};

const Chorus = struct {
    line: [chorus_capacity]f32,
    phases: [chorus_voices]f32,
    written: u64,
};

const Detection = struct {
    ratio_db: f32,
    voiced: bool,
};

const Excitation = struct {
    carrier: f32,
    noise: f32,
};

const Frame = struct {
    attack: Ramp,
    carrier: *const [frame_samples]f32,
    modulator: *const [frame_samples]f32,
    noise: *const [frame_samples]f32,
    release: Ramp,
    smear: Ramp,
};

const Key = struct {
    model: Model,
    slide_semitones: f32,
    stretch: f32,
};

const Layout = struct {
    band_count: u32,
    frequency_hz_high: f32,
    frequency_hz_low: f32,
    noise_corner_hz: f32,
    noise_gain_db: f32,
    quality: f32,
    stage_count: u32,
    tilt_db: f32,
};

const Levels = struct {
    dry: f32,
    wet: f32,
};

const Placement = struct {
    fade: f32,
    frequency_hz: f32,
};

const Ramp = struct {
    end: f32,
    start: f32,

    fn at(ramp: Ramp, share: f32) f32 {
        assert(share > 0);
        assert(share <= 1);
        assert(std.math.isFinite(ramp.start));
        assert(std.math.isFinite(ramp.end));

        return ramp.start + (ramp.end - ramp.start) * share;
    }
};

const Lanes = @Vector(lane_count, f32);

const Padded = [bands_max + lane_count]f32;

const Seed = struct {
    source: *const Bank,
    target: *Bank,
};

const Speeds = struct {
    attack: f32,
    release: f32,
};

const Tap = struct {
    first: u64,
    voice: u32,
};

pub const attack_ms_max: f32 = 200;
pub const attack_ms_min: f32 = 0.5;
pub const bands_max: u32 = 40;
pub const frame_samples: u32 = 480;
pub const release_ms_max: f32 = 1000;
pub const release_ms_min: f32 = 5;
pub const sample_rate: u32 = 48000;
pub const slide_semitones_max: f32 = 24;
const bands_min: u32 = 8;
const chorus_capacity: u32 = 2048;
const chorus_depth_ms: f32 = 2.5;
const chorus_voices: u32 = 2;
const chorus_wet_share: f32 = 0.5;
const detector_high_hz: f32 = 6000;
const detector_low_hz: f32 = 500;
const detector_quality: f32 = 0.7;
const emphasis_corner_hz: f32 = 2000;
const emphasis_db_max: f32 = 12;
const gain_max: f32 = 60;
const gain_rate: f32 = 0.25;
const noise_reference_hz: f32 = 200;
const noise_seed: u32 = 0x6d2b79f5;
const silence_rms: f32 = 1e-5;
const stages_max: u32 = 3;
const lane_count: u32 = 8;
const synthesis_hz_max: f32 = 18000;
const synthesis_hz_min: f32 = 30;
const tilt_reference_hz: f32 = 1000;
const unvoiced_rate: f32 = 0.5;
const unvoiced_shift_db: f32 = 18;
const unvoiced_threshold_db_max: f32 = 12;
const unvoiced_threshold_db_min: f32 = -24;
const unvoiced_transition_db: f32 = 12;
const chorus_capacity_ms: f32 = 1000 * @as(f32, chorus_capacity) / @as(f32, sample_rate);
const chorus_delays_ms = [chorus_voices]f32{ 11, 17 };
const chorus_mask: u64 = chorus_capacity - 1;
const chorus_pans = [chorus_voices]f32{ -0.8, 0.8 };
const chorus_rates_hz = [chorus_voices]f32{ 0.43, 0.61 };
const decibels_per_octave: f32 = 20 * std.math.log10(2.0);
const emphasis_coefficient: f32 = 1 - @exp(-emphasis_omega);
const emphasis_omega: f32 = std.math.tau * emphasis_corner_hz / @as(f32, sample_rate);
const energy_floor: f32 = @as(f32, frame_samples) * silence_rms * silence_rms;
const frame_ms: f32 = 1000 * @as(f32, frame_samples) / @as(f32, sample_rate);
const noise_scale: f32 = @sqrt(3 * @as(f32, sample_rate) * noise_reference_hz) / std.math.pi;
const unvoiced_threshold_db_span: f32 = unvoiced_threshold_db_max - unvoiced_threshold_db_min;

const biquad_idle: Biquad = .{
    .feedback_first = 0,
    .feedback_second = 0,
    .forward_first = 0,
    .forward_second = 0,
    .forward_zero = 0,
    .state_first = 0,
    .state_second = 0,
};

const stage_shares = shares: {
    var result: [stages_max]f32 = undefined;

    for (&result, 1..) |*share, count| {
        const exponent: f64 = 1.0 / @as(f64, @floatFromInt(count));

        share.* = @floatCast(@sqrt(std.math.pow(f64, 2, exponent) - 1));
    }

    break :shares result;
};

const layouts = std.EnumArray(Model, Layout).init(.{
    .compact_eight = .{
        .band_count = 8,
        .frequency_hz_high = 5000,
        .frequency_hz_low = 200,
        .noise_corner_hz = 2500,
        .noise_gain_db = 0,
        .quality = 1,
        .stage_count = 2,
        .tilt_db = 0.5,
    },
    .ringing_eight = .{
        .band_count = 8,
        .frequency_hz_high = 4000,
        .frequency_hz_low = 250,
        .noise_corner_hz = 2500,
        .noise_gain_db = -6,
        .quality = 2,
        .stage_count = 3,
        .tilt_db = 0,
    },
    .classic_ten = .{
        .band_count = 10,
        .frequency_hz_high = 6400,
        .frequency_hz_low = 160,
        .noise_corner_hz = 3000,
        .noise_gain_db = 0,
        .quality = 1,
        .stage_count = 2,
        .tilt_db = 1,
    },
    .telephone_ten = .{
        .band_count = 10,
        .frequency_hz_high = 3400,
        .frequency_hz_low = 300,
        .noise_corner_hz = 2000,
        .noise_gain_db = -6,
        .quality = 1.2,
        .stage_count = 3,
        .tilt_db = 0,
    },
    .formant_twelve = .{
        .band_count = 12,
        .frequency_hz_high = 4000,
        .frequency_hz_low = 250,
        .noise_corner_hz = 2500,
        .noise_gain_db = -3,
        .quality = 1.5,
        .stage_count = 3,
        .tilt_db = 1,
    },
    .warm_twelve = .{
        .band_count = 12,
        .frequency_hz_high = 5000,
        .frequency_hz_low = 120,
        .noise_corner_hz = 3000,
        .noise_gain_db = -6,
        .quality = 0.8,
        .stage_count = 1,
        .tilt_db = -0.5,
    },
    .studio_sixteen = .{
        .band_count = 16,
        .frequency_hz_high = 8000,
        .frequency_hz_low = 100,
        .noise_corner_hz = 3000,
        .noise_gain_db = 0,
        .quality = 1,
        .stage_count = 3,
        .tilt_db = 1,
    },
    .smooth_sixteen = .{
        .band_count = 16,
        .frequency_hz_high = 7000,
        .frequency_hz_low = 120,
        .noise_corner_hz = 2500,
        .noise_gain_db = -3,
        .quality = 0.7,
        .stage_count = 1,
        .tilt_db = 0.5,
    },
    .broadcast_twenty = .{
        .band_count = 20,
        .frequency_hz_high = 9000,
        .frequency_hz_low = 100,
        .noise_corner_hz = 3500,
        .noise_gain_db = 0,
        .quality = 1,
        .stage_count = 2,
        .tilt_db = 1.5,
    },
    .resonant_twenty = .{
        .band_count = 20,
        .frequency_hz_high = 8000,
        .frequency_hz_low = 150,
        .noise_corner_hz = 3000,
        .noise_gain_db = -3,
        .quality = 2,
        .stage_count = 3,
        .tilt_db = 0.5,
    },
    .whisper_twenty = .{
        .band_count = 20,
        .frequency_hz_high = 10000,
        .frequency_hz_low = 150,
        .noise_corner_hz = 400,
        .noise_gain_db = 3,
        .quality = 0.9,
        .stage_count = 2,
        .tilt_db = 1,
    },
    .phonetic_twenty_two = .{
        .band_count = 22,
        .frequency_hz_high = 10000,
        .frequency_hz_low = 120,
        .noise_corner_hz = 3000,
        .noise_gain_db = 0,
        .quality = 1.2,
        .stage_count = 3,
        .tilt_db = 1.5,
    },
    .wide_twenty_four = .{
        .band_count = 24,
        .frequency_hz_high = 11000,
        .frequency_hz_low = 80,
        .noise_corner_hz = 3000,
        .noise_gain_db = 0,
        .quality = 1,
        .stage_count = 2,
        .tilt_db = 1,
    },
    .bright_twenty_eight = .{
        .band_count = 28,
        .frequency_hz_high = 12000,
        .frequency_hz_low = 100,
        .noise_corner_hz = 4000,
        .noise_gain_db = 3,
        .quality = 1,
        .stage_count = 2,
        .tilt_db = 2.5,
    },
    .wide_thirty_two = .{
        .band_count = 32,
        .frequency_hz_high = 12000,
        .frequency_hz_low = 70,
        .noise_corner_hz = 3000,
        .noise_gain_db = 0,
        .quality = 1,
        .stage_count = 2,
        .tilt_db = 1,
    },
    .dense_forty = .{
        .band_count = 40,
        .frequency_hz_high = 12000,
        .frequency_hz_low = 60,
        .noise_corner_hz = 3000,
        .noise_gain_db = 0,
        .quality = 1,
        .stage_count = 3,
        .tilt_db = 1,
    },
});

comptime {
    assert(Biquad.sample_rate == sample_rate);
    assert(Stereo.frame_samples == frame_samples);
    assert(std.math.isPowerOfTwo(chorus_capacity));
    assert(chorus_delays_ms[1] + chorus_depth_ms + frame_ms < chorus_capacity_ms);
    assert(chorus_delays_ms[0] > chorus_depth_ms + 1);
    assert(@typeInfo(Model).@"enum".field_names.len >= 12);
    assert(unvoiced_threshold_db_min < unvoiced_threshold_db_max);

    for (std.enums.values(Model)) |model| {
        const layout = layouts.get(model);

        assert(layout.band_count >= bands_min);
        assert(layout.band_count <= bands_max);
        assert(layout.stage_count >= 1);
        assert(layout.stage_count <= stages_max);
        assert(layout.frequency_hz_low > synthesis_hz_min);
        assert(layout.frequency_hz_low < layout.frequency_hz_high);
        assert(layout.frequency_hz_high < synthesis_hz_max);
        assert(layout.quality > 0);
        assert(layout.noise_corner_hz > 0);
    }
}

pub fn init(vocoder: *Vocoder) void {
    const key = key_of(&Settings.default);

    bank_design(&vocoder.banks[0], key);
    bank_design(&vocoder.banks[1], key);
    chorus_reset(&vocoder.chorus);

    vocoder.active = 0;
    vocoder.detector_high = detector_of(detector_high_hz);
    vocoder.detector_low = detector_of(detector_low_hz);
    vocoder.emphasis_state = 0;
    vocoder.gain = 1;
    vocoder.level = 0;
    vocoder.noise_state = noise_seed;
    vocoder.previous = Settings.default;
    vocoder.unvoiced = 0;

    assert(std.meta.eql(vocoder.banks[0].key, key));
    assert(std.meta.eql(vocoder.banks[1].key, key));
}

pub fn process(
    vocoder: *Vocoder,
    settings: *const Settings,
    signals: *const Signals,
    output: *Stereo,
) void {
    settings_check(settings);
    signals_check(signals);

    const previous = vocoder.previous;
    const unvoiced = vocoder.unvoiced_measure(settings, signals);
    const chorus: Ramp = .{ .end = settings.chorus, .start = previous.chorus };
    const emphasis: Ramp = .{ .end = settings.emphasis, .start = previous.emphasis };

    const noise_amount: Ramp = .{
        .end = settings.noise * unvoiced,
        .start = previous.noise * vocoder.unvoiced,
    };

    var emphasized: [frame_samples]f32 = undefined;
    var noise: [frame_samples]f32 = undefined;
    var mono: [frame_samples]f32 = undefined;

    vocoder.emphasis_apply(emphasis, signals.modulator, &emphasized);
    vocoder.noise_fill(noise_amount, &noise);

    const attack: Ramp = .{
        .end = speed_of(settings.attack_ms),
        .start = speed_of(previous.attack_ms),
    };

    const release: Ramp = .{
        .end = speed_of(settings.release_ms),
        .start = speed_of(previous.release_ms),
    };

    const frame: Frame = .{
        .attack = attack,
        .carrier = signals.carrier,
        .modulator = &emphasized,
        .noise = &noise,
        .release = release,
        .smear = .{ .end = settings.smear, .start = previous.smear },
    };

    vocoder.render(key_of(settings), &frame, &mono);
    vocoder.level_match(settings, signals.modulator, &mono);
    chorus_process(&vocoder.chorus, chorus, &mono, output);

    vocoder.previous = settings.*;
    vocoder.unvoiced = unvoiced;

    assert(output.finite());
    assert(vocoder.gain <= gain_max);
}

fn settings_check(settings: *const Settings) void {
    assert(settings.attack_ms >= attack_ms_min);
    assert(settings.attack_ms <= attack_ms_max);
    assert(settings.chorus >= 0);
    assert(settings.chorus <= 1);
    assert(settings.emphasis >= 0);
    assert(settings.emphasis <= 1);
    assert(settings.noise >= 0);
    assert(settings.noise <= 1);
    assert(settings.noise_sensitivity >= 0);
    assert(settings.noise_sensitivity <= 1);
    assert(settings.release_ms >= release_ms_min);
    assert(settings.release_ms <= release_ms_max);
    assert(@abs(settings.slide_semitones) <= slide_semitones_max);
    assert(settings.smear >= 0);
    assert(settings.smear <= 1);
    assert(@abs(settings.stretch) <= 1);
}

fn signals_check(signals: *const Signals) void {
    assert(signals.carrier.len == frame_samples);
    assert(signals.modulator.len == frame_samples);

    for (signals.carrier, signals.modulator) |carrier, modulator| {
        assert(std.math.isFinite(carrier));
        assert(std.math.isFinite(modulator));
    }
}

fn key_of(settings: *const Settings) Key {
    assert(@abs(settings.slide_semitones) <= slide_semitones_max);
    assert(@abs(settings.stretch) <= 1);

    return .{
        .model = settings.model,
        .slide_semitones = settings.slide_semitones,
        .stretch = settings.stretch,
    };
}

fn detector_of(frequency_hz: f32) Biquad {
    assert(frequency_hz > 0);
    assert(frequency_hz < synthesis_hz_max);

    const result = Biquad.design(.{
        .frequency = frequency_hz,
        .kind = .band_pass,
        .quality = detector_quality,
    });

    assert(result.residue() == 0);

    return result;
}

fn unvoiced_measure(vocoder: *Vocoder, settings: *const Settings, signals: *const Signals) f32 {
    assert(vocoder.unvoiced >= 0);
    assert(vocoder.unvoiced <= 1);

    const detection: Detection = .{
        .ratio_db = vocoder.detector_ratio_db(signals.modulator),
        .voiced = signals.voiced,
    };

    const measured = unvoiced_of(settings.noise_sensitivity, detection);
    const smoothed = vocoder.unvoiced + (measured - vocoder.unvoiced) * unvoiced_rate;
    const result = if (smoothed < Biquad.flush_level) 0 else smoothed;

    assert(result >= 0);
    assert(result <= 1);

    return result;
}

fn detector_ratio_db(vocoder: *Vocoder, modulator: *const [frame_samples]f32) f32 {
    assert(modulator.len == frame_samples);
    assert(std.math.isFinite(vocoder.detector_high.residue()));

    var high: f32 = 0;
    var low: f32 = 0;

    for (modulator) |sample| {
        const upper = vocoder.detector_high.process(sample);
        const lower = vocoder.detector_low.process(sample);

        high += upper * upper;
        low += lower * lower;
    }

    vocoder.detector_high.flush();
    vocoder.detector_low.flush();

    const high_energy: f32 = high + energy_floor;
    const low_energy: f32 = low + energy_floor;
    const result: f32 = 10 * @log10(high_energy / low_energy);

    assert(std.math.isFinite(result));

    return result;
}

fn unvoiced_of(sensitivity: f32, detection: Detection) f32 {
    assert(sensitivity >= 0);
    assert(sensitivity <= 1);
    assert(std.math.isFinite(detection.ratio_db));

    const shift_db: f32 = if (detection.voiced) 0 else unvoiced_shift_db;
    const lowered_db: f32 = sensitivity * unvoiced_threshold_db_span + shift_db;
    const threshold_db: f32 = unvoiced_threshold_db_max - lowered_db;
    const above_db: f32 = detection.ratio_db - threshold_db;
    const position: f32 = above_db / unvoiced_transition_db + 0.5;
    const result = std.math.clamp(position, 0, 1);

    assert(result >= 0);
    assert(result <= 1);

    return result;
}

fn emphasis_apply(
    vocoder: *Vocoder,
    emphasis: Ramp,
    modulator: *const [frame_samples]f32,
    output: *[frame_samples]f32,
) void {
    assert(emphasis.start >= 0);
    assert(emphasis.end >= 0);

    const start = emphasis_gain_of(emphasis.start);
    const end = emphasis_gain_of(emphasis.end);

    for (output, modulator, 0..) |*result, sample, index| {
        const gain = std.math.lerp(start, end, share_of(@intCast(index)));

        vocoder.emphasis_state += (sample - vocoder.emphasis_state) * emphasis_coefficient;
        result.* = gain * sample - (gain - 1) * vocoder.emphasis_state;
    }

    if (@abs(vocoder.emphasis_state) < Biquad.flush_level) vocoder.emphasis_state = 0;

    assert(std.math.isFinite(vocoder.emphasis_state));
}

fn emphasis_gain_of(emphasis: f32) f32 {
    assert(emphasis >= 0);
    assert(emphasis <= 1);

    const result = std.math.pow(f32, 10, emphasis * emphasis_db_max / 20.0);

    assert(result >= 1);
    assert(std.math.isFinite(result));

    return result;
}

fn noise_fill(vocoder: *Vocoder, amount: Ramp, output: *[frame_samples]f32) void {
    assert(amount.start >= 0);
    assert(amount.end >= 0);

    for (output, 0..) |*sample, index| {
        sample.* = vocoder.noise_next() * amount.at(share_of(@intCast(index)));
    }
}

fn noise_next(vocoder: *Vocoder) f32 {
    assert(vocoder.noise_state != 0);

    var state = vocoder.noise_state;

    state ^= state << 13;
    state ^= state >> 17;
    state ^= state << 5;
    vocoder.noise_state = state;

    const unit: f32 = @floatFromInt(state >> 8);
    const result = unit / @as(f32, 1 << 24) * 2 - 1;

    assert(@abs(result) <= 1);

    return result;
}

fn speed_of(time_ms: f32) f32 {
    assert(time_ms >= attack_ms_min);
    assert(time_ms <= release_ms_max);

    const samples: f32 = time_ms * @as(f32, sample_rate) / 1000;
    const result: f32 = 1 - @exp(-1.0 / samples);

    assert(result > 0);
    assert(result < 1);

    return result;
}

fn render(vocoder: *Vocoder, key: Key, frame: *const Frame, mono: *[frame_samples]f32) void {
    assert(@abs(key.stretch) <= 1);
    assert(@abs(key.slide_semitones) <= slide_semitones_max);

    const active = &vocoder.banks[vocoder.active];

    if (std.meta.eql(active.key, key)) {
        bank_render(active, frame, mono);

        return;
    }

    vocoder.standby_prepare(key);

    var previous: [frame_samples]f32 = undefined;

    bank_render(active, frame, &previous);
    bank_render(&vocoder.banks[vocoder.active ^ 1], frame, mono);
    crossfade(&previous, mono);

    vocoder.active ^= 1;

    assert(std.meta.eql(vocoder.banks[vocoder.active].key, key));
}

fn standby_prepare(vocoder: *Vocoder, key: Key) void {
    const active = &vocoder.banks[vocoder.active];
    const standby = &vocoder.banks[vocoder.active ^ 1];

    assert(!std.meta.eql(active.key, key));

    if (active.key.model == key.model) {
        standby.* = active.*;
        bank_tune(standby, key);
    } else {
        bank_design(standby, key);
        bank_seed(.{ .source = active, .target = standby });
    }

    assert(std.meta.eql(standby.key, key));
}

fn crossfade(previous: *const [frame_samples]f32, mono: *[frame_samples]f32) void {
    assert(previous.len == frame_samples);
    assert(mono.len == frame_samples);

    for (mono, previous, 0..) |*sample, earlier, index| {
        sample.* = std.math.lerp(earlier, sample.*, share_of(@intCast(index)));
    }
}

fn bank_design(bank: *Bank, key: Key) void {
    assert(@abs(key.stretch) <= 1);
    assert(@abs(key.slide_semitones) <= slide_semitones_max);

    const layout = layouts.getPtrConst(key.model);
    const quality = quality_of(layout, spacing_octaves_of(layout));

    assert(layout.band_count <= bands_max);
    assert(quality > 0);

    bank.analysis = @splat(@splat(biquad_idle));
    bank.envelopes = @splat(0);
    bank.noise_weights = @splat(0);
    bank.synthesis = @splat(@splat(biquad_idle));
    bank.weights = @splat(0);

    for (0..layout.band_count) |band| {
        const designed = Biquad.design(.{
            .frequency = analysis_hz_of(layout, @intCast(band)),
            .kind = .band_pass,
            .quality = quality,
        });

        bank.analysis[band] = @splat(designed);
    }

    bank_tune(bank, key);

    assert(std.meta.eql(bank.key, key));
}

fn bank_tune(bank: *Bank, key: Key) void {
    assert(@abs(key.stretch) <= 1);
    assert(@abs(key.slide_semitones) <= slide_semitones_max);

    const layout = layouts.getPtrConst(key.model);
    const spacing_octaves = spacing_octaves_of(layout) * @exp2(key.stretch);
    const quality = quality_of(layout, spacing_octaves);

    assert(spacing_octaves > 0);
    assert(quality > 0);

    for (0..layout.band_count) |band| {
        const placement = placement_of(layout, key, @intCast(band));

        const designed = Biquad.design(.{
            .frequency = placement.frequency_hz,
            .kind = .band_pass,
            .quality = quality,
        });

        for (bank.synthesis[band][0..layout.stage_count]) |*stage| retune(stage, designed);

        bank.noise_weights[band] = noise_weight_of(layout, placement.frequency_hz);
        bank.weights[band] = placement.fade * weight_of(layout, placement.frequency_hz);
    }

    bank.key = key;
}

fn retune(stage: *Biquad, designed: Biquad) void {
    assert(designed.residue() == 0);
    assert(std.math.isFinite(stage.residue()));

    const state_first = stage.state_first;
    const state_second = stage.state_second;

    stage.* = designed;
    stage.state_first = state_first;
    stage.state_second = state_second;
}

fn bank_seed(seed: Seed) void {
    const source = layouts.getPtrConst(seed.source.key.model);
    const target = layouts.getPtrConst(seed.target.key.model);
    const spacing_octaves = spacing_octaves_of(source);
    const last: f32 = @floatFromInt(source.band_count - 1);
    const bandwidth_source: f32 = bandwidth_of(source);
    const bandwidth_target: f32 = bandwidth_of(target);
    const factor: f32 = @sqrt(bandwidth_target / bandwidth_source);

    assert(seed.source != seed.target);
    assert(factor > 0);

    for (seed.target.envelopes[0..target.band_count], 0..) |*envelope, band| {
        const centre_hz = analysis_hz_of(target, @intCast(band));
        const octaves: f32 = @log2(centre_hz / source.frequency_hz_low);
        const position: f32 = std.math.clamp(octaves / spacing_octaves, 0, last);
        const below: u32 = @intFromFloat(@floor(position));
        const above: u32 = @min(below + 1, source.band_count - 1);
        const fraction: f32 = position - @floor(position);
        const envelope_below = seed.source.envelopes[below];
        const envelope_above = seed.source.envelopes[above];

        envelope.* = factor * std.math.lerp(envelope_below, envelope_above, fraction);
    }
}

fn bank_render(bank: *Bank, frame: *const Frame, output: *[frame_samples]f32) void {
    const layout = layouts.getPtrConst(bank.key.model);
    const count = layout.band_count;

    assert(count >= bands_min);
    assert(count <= bands_max);

    var analysis: Cascade = undefined;
    var synthesis: Cascade = undefined;
    var envelopes: Padded = @splat(0);
    var smeared: [bands_max]f32 = undefined;

    cascade_gather(&analysis, &bank.analysis, layout);
    cascade_gather(&synthesis, &bank.synthesis, layout);
    @memcpy(envelopes[1..][0..count], bank.envelopes[0..count]);

    for (output, 0..) |*result, index| {
        const share = share_of(@intCast(index));

        const speeds: Speeds = .{
            .attack = frame.attack.at(share),
            .release = frame.release.at(share),
        };

        const excitation: Excitation = .{
            .carrier = frame.carrier[index],
            .noise = frame.noise[index],
        };

        envelopes_update(&analysis, layout, frame.modulator[index], speeds, &envelopes);
        smear_fill(&envelopes, count, frame.smear.at(share), &smeared);

        result.* = synthesis_sum(&synthesis, bank, layout, &smeared, excitation);
    }

    cascade_scatter(&analysis, &bank.analysis, layout);
    cascade_scatter(&synthesis, &bank.synthesis, layout);
    @memcpy(bank.envelopes[0..count], envelopes[1..][0..count]);
    bank_flush(bank, layout);

    for (output) |sample| assert(std.math.isFinite(sample));
}

fn cascade_gather(
    cascade: *Cascade,
    filters: *const [bands_max][stages_max]Biquad,
    layout: *const Layout,
) void {
    assert(layout.band_count <= bands_max);
    assert(layout.stage_count <= stages_max);

    for (filters, 0..) |*stages, band| {
        for (stages, 0..) |stage_filter, stage| {
            const used = band < layout.band_count and stage < layout.stage_count;
            const filter = if (used) stage_filter else biquad_idle;

            cascade.feedback_first[stage][band] = filter.feedback_first;
            cascade.feedback_second[stage][band] = filter.feedback_second;
            cascade.forward_first[stage][band] = filter.forward_first;
            cascade.forward_second[stage][band] = filter.forward_second;
            cascade.forward_zero[stage][band] = filter.forward_zero;
            cascade.state_first[stage][band] = filter.state_first;
            cascade.state_second[stage][band] = filter.state_second;
        }
    }
}

fn cascade_scatter(
    cascade: *const Cascade,
    filters: *[bands_max][stages_max]Biquad,
    layout: *const Layout,
) void {
    assert(layout.band_count <= bands_max);
    assert(layout.stage_count <= stages_max);

    for (filters[0..layout.band_count], 0..) |*stages, band| {
        for (stages[0..layout.stage_count], 0..) |*filter, stage| {
            filter.state_first = cascade.state_first[stage][band];
            filter.state_second = cascade.state_second[stage][band];
        }
    }
}

fn cascade_step(cascade: *Cascade, stage_count: u32, first: usize, input: *const Lanes) Lanes {
    assert(stage_count >= 1);
    assert(stage_count <= stages_max);
    assert(first % lane_count == 0);
    assert(@reduce(.And, input.* == input.*));

    var result = input.*;

    for (0..stage_count) |stage| {
        const state_first = cascade.state_first[stage][first..][0..lane_count];
        const state_second = cascade.state_second[stage][first..][0..lane_count];
        const feedback_first: Lanes = cascade.feedback_first[stage][first..][0..lane_count].*;
        const feedback_second: Lanes = cascade.feedback_second[stage][first..][0..lane_count].*;
        const forward_first: Lanes = cascade.forward_first[stage][first..][0..lane_count].*;
        const forward_second: Lanes = cascade.forward_second[stage][first..][0..lane_count].*;
        const forward_zero: Lanes = cascade.forward_zero[stage][first..][0..lane_count].*;
        const carried: Lanes = state_second.*;
        const output = forward_zero * result + @as(Lanes, state_first.*);

        state_first.* = forward_first * result - feedback_first * output + carried;
        state_second.* = forward_second * result - feedback_second * output;
        result = output;
    }

    return result;
}

fn envelopes_update(
    analysis: *Cascade,
    layout: *const Layout,
    sample: f32,
    speeds: Speeds,
    envelopes: *Padded,
) void {
    assert(std.math.isFinite(sample));
    assert(speeds.attack > 0);
    assert(speeds.release > 0);

    const count = layout.band_count;
    const attack: Lanes = @splat(speeds.attack);
    const release: Lanes = @splat(speeds.release);

    for (0..chunk_count_of(count)) |chunk| {
        const first = chunk * lane_count;
        const analysed = @abs(cascade_step(analysis, layout.stage_count, first, &@splat(sample)));
        const envelope = envelopes[1 + first ..][0..lane_count];
        const before: Lanes = envelope.*;
        const speed = @select(f32, analysed > before, attack, release);

        envelope.* = before + (analysed - before) * speed;
    }

    envelopes[0] = envelopes[1];
    envelopes[count + 1] = envelopes[count];
}

fn chunk_count_of(count: u32) u32 {
    assert(count >= 1);
    assert(count <= bands_max);

    const result: u32 = @divCeil(count, lane_count);

    assert(result * lane_count <= bands_max);

    return result;
}

fn smear_of(envelopes: []const f32, amount: f32) [bands_max]f32 {
    assert(envelopes.len >= bands_min);
    assert(envelopes.len <= bands_max);
    assert(amount >= 0);
    assert(amount <= 1);

    const count: u32 = @intCast(envelopes.len);
    var padded: Padded = @splat(0);
    var result: [bands_max]f32 = undefined;

    @memcpy(padded[1..][0..count], envelopes);
    padded[0] = padded[1];
    padded[count + 1] = padded[count];
    smear_fill(&padded, count, amount, &result);

    return result;
}

fn smear_fill(envelopes: *const Padded, count: u32, amount: f32, smeared: *[bands_max]f32) void {
    assert(amount >= 0);
    assert(amount <= 1);
    assert(envelopes[0] == envelopes[1]);
    assert(envelopes[count + 1] == envelopes[count]);

    const side: Lanes = @splat(amount / 3.0);
    const centre: Lanes = @splat(1 - 2 * (amount / 3.0));
    const chunk_count = chunk_count_of(count);

    for (0..chunk_count) |chunk| {
        const first = chunk * lane_count;
        const below: Lanes = envelopes[first..][0..lane_count].*;
        const middle: Lanes = envelopes[1 + first ..][0..lane_count].*;
        const above: Lanes = envelopes[2 + first ..][0..lane_count].*;

        smeared[first..][0..lane_count].* = centre * middle + side * (below + above);
    }

    @memset(smeared[count..], 0);
}

fn synthesis_sum(
    synthesis: *Cascade,
    bank: *const Bank,
    layout: *const Layout,
    smeared: *const [bands_max]f32,
    excitation: Excitation,
) f32 {
    assert(std.math.isFinite(excitation.carrier));
    assert(std.math.isFinite(excitation.noise));

    const carrier: Lanes = @splat(excitation.carrier);
    const noise: Lanes = @splat(excitation.noise);
    var total: Lanes = @splat(0);

    for (0..chunk_count_of(layout.band_count)) |chunk| {
        const first = chunk * lane_count;
        const noise_weight: Lanes = bank.noise_weights[first..][0..lane_count].*;
        const envelope: Lanes = smeared[first..][0..lane_count].*;
        const weight: Lanes = bank.weights[first..][0..lane_count].*;
        const input = carrier + noise * noise_weight;
        const filtered = cascade_step(synthesis, layout.stage_count, first, &input);

        total += filtered * envelope * weight;
    }

    const result = @reduce(.Add, total);

    assert(std.math.isFinite(result));

    return result;
}

fn bank_flush(bank: *Bank, layout: *const Layout) void {
    const count = layout.band_count;
    const stages = layout.stage_count;

    assert(count <= bands_max);
    assert(stages <= stages_max);

    for (bank.analysis[0..count], bank.synthesis[0..count]) |*analysis, *synthesis| {
        for (analysis[0..stages]) |*filter| filter.flush();
        for (synthesis[0..stages]) |*filter| filter.flush();
    }

    for (bank.envelopes[0..count]) |*envelope| {
        if (envelope.* < Biquad.flush_level) envelope.* = 0;
    }
}

fn level_match(
    vocoder: *Vocoder,
    settings: *const Settings,
    modulator: *const [frame_samples]f32,
    output: *[frame_samples]f32,
) void {
    assert(vocoder.gain >= 0);
    assert(vocoder.gain <= gain_max);

    const wanted = rms_of(modulator);
    const time_ms: f32 = if (wanted > vocoder.level) settings.attack_ms else settings.release_ms;
    const speed: f32 = 1 - @exp(-frame_ms / time_ms);

    vocoder.level += (wanted - vocoder.level) * speed;

    if (vocoder.level < Biquad.flush_level) vocoder.level = 0;

    const produced = rms_of(output);
    const produced_floored: f32 = @max(produced, silence_rms);
    const matched: f32 = @min(gain_max, vocoder.level / produced_floored);
    const target = if (produced > silence_rms) matched else vocoder.gain;
    const start = vocoder.gain;
    const end = start + (target - start) * gain_rate;

    for (output, 0..) |*sample, index| {
        sample.* *= std.math.lerp(start, end, share_of(@intCast(index)));
    }

    vocoder.gain = end;

    assert(vocoder.gain >= 0);
    assert(vocoder.gain <= gain_max);
}

fn rms_of(samples: *const [frame_samples]f32) f32 {
    assert(samples.len == frame_samples);

    var total: f32 = 0;

    for (samples) |sample| total += sample * sample;

    const result = @sqrt(total / @as(f32, frame_samples));

    assert(result >= 0);
    assert(std.math.isFinite(result));

    return result;
}

fn chorus_reset(chorus: *Chorus) void {
    chorus.line = @splat(0);
    chorus.phases = .{ 0, 0.5 };
    chorus.written = chorus_capacity;

    assert(chorus.written >= chorus_capacity);
    assert(chorus.phases[0] < 1);
}

fn chorus_process(
    chorus: *Chorus,
    amount: Ramp,
    mono: *const [frame_samples]f32,
    output: *Stereo,
) void {
    assert(amount.start >= 0);
    assert(amount.end <= 1);

    const first = chorus.written;

    for (mono) |sample| {
        chorus.line[chorus.written & chorus_mask] = sample;
        chorus.written += 1;
    }

    if (amount.start + amount.end == 0) {
        output.fill(mono);
        chorus_advance(chorus);

        return;
    }

    const start = chorus_levels_of(amount.start);
    const end = chorus_levels_of(amount.end);
    const dry: Ramp = .{ .end = end.dry, .start = start.dry };
    const wet: Ramp = .{ .end = end.wet, .start = start.wet };
    var faded: [frame_samples]f32 = undefined;

    for (&faded, mono, 0..) |*sample, source, index| {
        sample.* = source * dry.at(share_of(@intCast(index)));
    }

    output.fill(&faded);

    for (0..chorus_voices) |voice| {
        var delayed: [frame_samples]f32 = undefined;

        chorus_voice_render(chorus, .{ .first = first, .voice = @intCast(voice) }, wet, &delayed);
        output.add(&delayed, Stereo.gains_of(chorus_pans[voice]));
    }

    chorus_advance(chorus);
}

fn chorus_levels_of(amount: f32) Levels {
    assert(amount >= 0);
    assert(amount <= 1);

    const wet_power: f32 = amount * chorus_wet_share;
    const voices: f32 = @floatFromInt(chorus_voices);

    const result: Levels = .{
        .dry = @sqrt(1 - wet_power),
        .wet = @sqrt(wet_power / voices),
    };

    assert(result.dry * result.dry + voices * result.wet * result.wet <= 1.0001);
    assert(result.dry > 0);

    return result;
}

fn chorus_voice_render(
    chorus: *const Chorus,
    tap: Tap,
    wet: Ramp,
    output: *[frame_samples]f32,
) void {
    assert(tap.voice < chorus_voices);
    assert(tap.first + frame_samples == chorus.written);
    assert(wet.start >= 0);
    assert(wet.end >= 0);

    const rate: f32 = @floatFromInt(sample_rate);
    const phase = chorus.phases[tap.voice];
    const advance: f32 = chorus_rates_hz[tap.voice] * frame_ms / 1000.0;
    const swing_start: f32 = chorus_depth_ms * @sin(std.math.tau * phase);
    const swing_end: f32 = chorus_depth_ms * @sin(std.math.tau * (phase + advance));
    const origin: f64 = @floatFromInt(tap.first);

    for (output, 0..) |*sample, offset| {
        const share = share_of(@intCast(offset));
        const swing = std.math.lerp(swing_start, swing_end, share);
        const delay: f64 = (chorus_delays_ms[tap.voice] + swing) * rate / 1000;
        const position = origin + @as(f64, @floatFromInt(offset)) - delay;

        sample.* = wet.at(share) * chorus_read(chorus, position);
    }
}

fn chorus_read(chorus: *const Chorus, position: f64) f32 {
    assert(position + 2 < @as(f64, @floatFromInt(chorus.written)));
    assert(position > @as(f64, @floatFromInt(chorus.written - chorus_capacity + 1)));

    const place = History.place_of(position);
    const index = place.index;

    const points = [4]f32{
        chorus.line[(index - 1) & chorus_mask],
        chorus.line[index & chorus_mask],
        chorus.line[(index + 1) & chorus_mask],
        chorus.line[(index + 2) & chorus_mask],
    };

    return History.hermite(points, place.fraction);
}

fn chorus_advance(chorus: *Chorus) void {
    for (&chorus.phases, chorus_rates_hz) |*phase, rate_hz| {
        phase.* += rate_hz * frame_ms / 1000.0;
        phase.* -= @floor(phase.*);

        assert(phase.* >= 0);
        assert(phase.* < 1);
    }
}

fn analysis_hz_of(layout: *const Layout, band: u32) f32 {
    assert(band < layout.band_count);
    assert(layout.band_count >= bands_min);

    const steps: f32 = @floatFromInt(layout.band_count - 1);
    const share: f32 = @as(f32, @floatFromInt(band)) / steps;
    const span: f32 = layout.frequency_hz_high / layout.frequency_hz_low;
    const result: f32 = layout.frequency_hz_low * std.math.pow(f32, span, share);

    assert(result >= layout.frequency_hz_low * 0.999);
    assert(result <= layout.frequency_hz_high * 1.001);

    return result;
}

fn spacing_octaves_of(layout: *const Layout) f32 {
    assert(layout.band_count >= bands_min);
    assert(layout.frequency_hz_low < layout.frequency_hz_high);

    const steps: f32 = @floatFromInt(layout.band_count - 1);
    const result: f32 = @log2(layout.frequency_hz_high / layout.frequency_hz_low) / steps;

    assert(result > 0);
    assert(result < 1);

    return result;
}

fn width_of(spacing_octaves: f32) f32 {
    assert(spacing_octaves > 0);
    assert(spacing_octaves < 2);

    const root: f32 = @exp2(spacing_octaves / 2.0);
    const result: f32 = root - 1.0 / root;

    assert(result > 0);
    assert(std.math.isFinite(result));

    return result;
}

fn quality_of(layout: *const Layout, spacing_octaves: f32) f32 {
    assert(layout.stage_count >= 1);
    assert(layout.stage_count <= stages_max);
    assert(spacing_octaves > 0);

    const share: f32 = stage_shares[layout.stage_count - 1];
    const width: f32 = width_of(spacing_octaves);
    const result: f32 = layout.quality * share / width;

    assert(result > 0.1);
    assert(std.math.isFinite(result));

    return result;
}

fn bandwidth_of(layout: *const Layout) f32 {
    assert(layout.quality > 0);
    assert(layout.band_count >= bands_min);

    const result: f32 = width_of(spacing_octaves_of(layout)) / layout.quality;

    assert(result > 0);
    assert(std.math.isFinite(result));

    return result;
}

fn placement_of(layout: *const Layout, key: Key, band: u32) Placement {
    assert(band < layout.band_count);
    assert(@abs(key.stretch) <= 1);

    const pivot_hz: f32 = @sqrt(layout.frequency_hz_low * layout.frequency_hz_high);
    const octaves: f32 = @log2(analysis_hz_of(layout, band) / pivot_hz);
    const moved: f32 = octaves * @exp2(key.stretch) + key.slide_semitones / 12.0;
    const unclamped: f32 = pivot_hz * @exp2(moved);
    const frequency_hz: f32 = std.math.clamp(unclamped, synthesis_hz_min, synthesis_hz_max);
    const outside: f32 = @abs(@log2(unclamped / frequency_hz));

    const result: Placement = .{
        .fade = std.math.clamp(1 - 2 * outside, 0, 1),
        .frequency_hz = frequency_hz,
    };

    assert(result.frequency_hz >= synthesis_hz_min);
    assert(result.frequency_hz <= synthesis_hz_max);

    return result;
}

fn weight_of(layout: *const Layout, frequency_hz: f32) f32 {
    assert(frequency_hz >= synthesis_hz_min);
    assert(frequency_hz <= synthesis_hz_max);

    const exponent: f32 = 0.5 + layout.tilt_db / decibels_per_octave;
    const result: f32 = std.math.pow(f32, frequency_hz / tilt_reference_hz, exponent);

    assert(result > 0);
    assert(std.math.isFinite(result));

    return result;
}

fn noise_weight_of(layout: *const Layout, frequency_hz: f32) f32 {
    assert(frequency_hz >= synthesis_hz_min);
    assert(layout.noise_corner_hz > 0);

    const ratio: f32 = frequency_hz / layout.noise_corner_hz;
    const squared: f32 = ratio * ratio;
    const character: f32 = squared / (1 + squared);
    const level: f32 = std.math.pow(f32, 10, layout.noise_gain_db / 20.0);
    const result: f32 = noise_scale / frequency_hz * character * level;

    assert(result >= 0);
    assert(std.math.isFinite(result));

    return result;
}

fn share_of(index: u32) f32 {
    assert(index < frame_samples);

    const position: f32 = @floatFromInt(index + 1);
    const result: f32 = position / @as(f32, frame_samples);

    assert(result > 0);
    assert(result <= 1);

    return result;
}

const testing = std.testing;

const Singer = @import("testing/singer.zig");
const Synth = @import("synth.zig");

const Channels = struct {
    left: []const f32,
    right: []const f32,
};

const Polynomial = struct {
    first: f64,
    omega: f64,
    second: f64,
    zero: f64,
};

const Studio = struct {
    carrier: []f32,
    left: []f32,
    modulator: []f32,
    right: []f32,
    storage: []f32,

    fn create(frames: u32) !Studio {
        assert(frames > 0);
        assert(frames <= studio_frames_max);

        const samples: usize = frames * frame_samples;
        const storage = try testing.allocator.alloc(f32, 4 * samples);

        return .{
            .carrier = storage[0..samples],
            .left = storage[samples..][0..samples],
            .modulator = storage[2 * samples ..][0..samples],
            .right = storage[3 * samples ..][0..samples],
            .storage = storage,
        };
    }

    fn destroy(studio: *const Studio) void {
        assert(studio.storage.len == 4 * studio.left.len);
        assert(studio.left.len % frame_samples == 0);

        testing.allocator.free(studio.storage);
    }

    fn record(
        studio: *const Studio,
        vocoder: *Vocoder,
        settings: *const Settings,
        voiced: bool,
    ) void {
        assert(studio.carrier.len == studio.modulator.len);
        assert(studio.left.len % frame_samples == 0);

        var output: Stereo = undefined;

        for (0..@divExact(studio.left.len, frame_samples)) |frame| {
            const offset = frame * frame_samples;

            const signals: Signals = .{
                .carrier = studio.carrier[offset..][0..frame_samples],
                .modulator = studio.modulator[offset..][0..frame_samples],
                .voiced = voiced,
            };

            vocoder.process(settings, &signals, &output);
            @memcpy(studio.left[offset..][0..frame_samples], &output.left);
            @memcpy(studio.right[offset..][0..frame_samples], &output.right);
        }
    }
};

const Tone = struct {
    amplitude: f32,
    frequency_hz: f64,
};

const Window = struct {
    centre_hz: f64,
    ratio: f64,
};

const detector_frames: u32 = 320;
const detector_settle_frames: u32 = 20;
const harmonics_count: u32 = 200;
const integration_steps: u32 = 4800;
const singer_seed: u32 = 0x2545f491;
const studio_frames_max: u32 = 400;
const impulse_hz: f64 = @as(f64, sample_rate) / @as(f64, frame_samples);
const nyquist_hz: f64 = @as(f64, sample_rate) / 2.0;

fn centre_hz_of(model: Model, band: u32) f64 {
    const layout = layouts.getPtrConst(model);

    assert(band < layout.band_count);

    const steps: f64 = @floatFromInt(layout.band_count - 1);
    const place: f64 = @floatFromInt(band);
    const span: f64 = layout.frequency_hz_high / layout.frequency_hz_low;
    const result: f64 = layout.frequency_hz_low * std.math.pow(f64, span, place / steps);

    assert(result > 0);

    return result;
}

fn magnitude_of(biquad: *const Biquad, frequency_hz: f64) f64 {
    assert(frequency_hz > 0);
    assert(frequency_hz < nyquist_hz);

    const omega: f64 = std.math.tau * frequency_hz / @as(f64, sample_rate);

    const numerator: f64 = polynomial_magnitude(&.{
        .first = biquad.forward_first,
        .omega = omega,
        .second = biquad.forward_second,
        .zero = biquad.forward_zero,
    });

    const denominator: f64 = polynomial_magnitude(&.{
        .first = biquad.feedback_first,
        .omega = omega,
        .second = biquad.feedback_second,
        .zero = 1,
    });

    const result: f64 = numerator / denominator;

    assert(result >= 0);

    return result;
}

fn polynomial_magnitude(polynomial: *const Polynomial) f64 {
    assert(polynomial.omega > 0);
    assert(polynomial.omega < std.math.pi);

    const cosine: f64 = @cos(polynomial.omega);
    const cosine_double: f64 = @cos(2 * polynomial.omega);
    const sine: f64 = @sin(polynomial.omega);
    const sine_double: f64 = @sin(2 * polynomial.omega);
    const real = polynomial.zero + polynomial.first * cosine + polynomial.second * cosine_double;
    const imaginary = polynomial.first * sine + polynomial.second * sine_double;
    const result = @sqrt(real * real + imaginary * imaginary);

    assert(result >= 0);

    return result;
}

fn cascade_magnitude(filters: []const Biquad, frequency_hz: f64) f64 {
    assert(filters.len >= 1);
    assert(frequency_hz > 0);

    var result: f64 = 1;

    for (filters) |*filter| result *= magnitude_of(filter, frequency_hz);

    assert(result >= 0);

    return result;
}

fn peak_hz_of(filters: []const Biquad, window: Window) f64 {
    assert(filters.len >= 1);
    assert(window.ratio > 1);
    assert(window.centre_hz > 0);

    var best_hz: f64 = window.centre_hz;
    var best: f64 = 0;

    for (0..401) |step| {
        const offset: f64 = (@as(f64, @floatFromInt(step)) - 200) / 200.0;
        const frequency_hz: f64 = window.centre_hz * std.math.pow(f64, window.ratio, offset);
        const magnitude = cascade_magnitude(filters, frequency_hz);

        if (magnitude > best) {
            best = magnitude;
            best_hz = frequency_hz;
        }
    }

    return best_hz;
}

fn noise_bandwidth_of(biquad: *const Biquad) f64 {
    assert(biquad.forward_zero > 0);
    assert(biquad.residue() == 0);

    const step_hz: f64 = nyquist_hz / @as(f64, integration_steps);
    var result: f64 = 0;

    for (0..integration_steps) |step| {
        const frequency_hz: f64 = (@as(f64, @floatFromInt(step)) + 0.5) * step_hz;
        const magnitude = magnitude_of(biquad, frequency_hz);

        result += magnitude * magnitude * step_hz;
    }

    assert(result > 0);

    return result;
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
    const result: f64 = 2 * @sqrt(@max(power, 0)) / count;

    assert(result >= 0);

    return result;
}

fn sine_fill(samples: []f32, tone: Tone) void {
    assert(samples.len > 0);
    assert(tone.frequency_hz > 0);
    assert(tone.amplitude > 0);

    const rate: f64 = @floatFromInt(sample_rate);

    for (samples, 0..) |*sample, index| {
        const time: f64 = @as(f64, @floatFromInt(index)) / rate;
        const value: f32 = @floatCast(@sin(std.math.tau * tone.frequency_hz * time));

        sample.* = tone.amplitude * value;
    }
}

fn carrier_fill(carrier: []f32, frequency_hz: f32) void {
    assert(carrier.len % frame_samples == 0);
    assert(frequency_hz > 0);

    var synth: Synth = undefined;
    var notes: Synth.Notes = .{ .frequencies = @splat(0), .voiced = true };

    notes.frequencies[0] = frequency_hz;
    synth.init();

    for (0..@divExact(carrier.len, frame_samples)) |frame| {
        const output = carrier[frame * frame_samples ..][0..frame_samples];

        synth.process(&Synth.Settings.default, &notes, output);
    }
}

fn vowel_fill(modulator: []f32, phrase: Singer.Phrase) !void {
    assert(modulator.len > 0);
    assert(phrase.frequency_start > 0);

    const singer = try testing.allocator.create(Singer);
    defer testing.allocator.destroy(singer);

    singer.init(singer_seed);
    singer.sing(&phrase, modulator);
}

fn whisper_fill(modulator: []f32, amplitude: f32) !void {
    assert(modulator.len > 0);
    assert(amplitude > 0);

    const singer = try testing.allocator.create(Singer);
    defer testing.allocator.destroy(singer);

    singer.init(singer_seed);
    singer.noise(amplitude, modulator);
}

fn root_mean_square(samples: []const f32) f64 {
    assert(samples.len > 0);

    var total: f64 = 0;

    for (samples) |sample| total += @as(f64, sample) * sample;

    const count: f64 = @floatFromInt(samples.len);
    const result: f64 = @sqrt(total / count);

    assert(result >= 0);

    return result;
}

fn side_rms(channels: *const Channels) f64 {
    assert(channels.left.len == channels.right.len);
    assert(channels.left.len > 0);

    var total: f64 = 0;

    for (channels.left, channels.right) |left, right| {
        const side: f64 = @as(f64, left) - right;

        total += side * side;
    }

    const count: f64 = @floatFromInt(channels.left.len);
    const result: f64 = @sqrt(total / count);

    assert(result >= 0);

    return result;
}

fn decibels_of(ratio: f64) f64 {
    assert(ratio > 0);
    assert(std.math.isFinite(ratio));

    return 20 * @log10(ratio);
}

fn step_max(samples: []const f32) f32 {
    assert(samples.len > 1);

    var result: f32 = 0;

    for (samples[1..], samples[0 .. samples.len - 1]) |sample, previous| {
        result = @max(result, @abs(sample - previous));
    }

    assert(result >= 0);

    return result;
}

fn band_powers(settings: *const Settings, tone: Tone, powers: *[harmonics_count]f64) !void {
    assert(tone.amplitude > 0);
    assert(tone.frequency_hz > 0);

    const vocoder = try testing.allocator.create(Vocoder);
    defer testing.allocator.destroy(vocoder);

    const studio = try Studio.create(80);
    defer studio.destroy();

    @memset(studio.carrier, 0);

    for (0..80) |frame| studio.carrier[frame * frame_samples] = 1;

    sine_fill(studio.modulator, tone);
    vocoder.init();
    studio.record(vocoder, settings, true);

    const measured = studio.left[40 * frame_samples ..];

    for (powers, 1..) |*power, harmonic| {
        const amplitude = amplitude_at(measured, impulse_hz * @as(f64, @floatFromInt(harmonic)));

        power.* = amplitude * amplitude;
    }
}

fn share_near(powers: *const [harmonics_count]f64, centre_hz: f64) f64 {
    assert(centre_hz > 0);
    assert(powers.len == harmonics_count);

    var near: f64 = 0;
    var total: f64 = 0;

    for (powers, 1..) |power, harmonic| {
        const frequency_hz: f64 = impulse_hz * @as(f64, @floatFromInt(harmonic));

        total += power;

        if (@abs(@log2(frequency_hz / centre_hz)) <= 0.25) near += power;
    }

    assert(total > 0);

    return near / total;
}

fn shelf_magnitude_of(frequency_hz: f64) f64 {
    assert(frequency_hz > 0);
    assert(frequency_hz < nyquist_hz);

    const Complex = std.math.Complex(f64);
    const gain: f64 = std.math.pow(f64, 10, @as(f64, emphasis_db_max) / 20.0);
    const corner: f64 = std.math.tau * @as(f64, emphasis_corner_hz) / @as(f64, sample_rate);
    const smoothing: f64 = 1 - @exp(-corner);
    const keep: f64 = 1 - smoothing;
    const omega: f64 = std.math.tau * frequency_hz / @as(f64, sample_rate);
    const pole = Complex.init(1 - keep * @cos(omega), keep * @sin(omega));
    const lowpass = Complex.init(smoothing, 0).div(pole);
    const shelf = Complex.init(gain, 0).sub(lowpass.mul(Complex.init(gain - 1, 0)));
    const result: f64 = shelf.magnitude();

    assert(result > 0.99);

    return result;
}

fn quiet_settings(model: Model) Settings {
    var result = Settings.default;

    result.emphasis = 0;
    result.model = model;
    result.noise = 0;

    assert(result.emphasis == 0);
    assert(result.noise == 0);

    return result;
}

test "analysis bands peak at their design frequencies and cross at the level their quality sets" {
    const bank = try testing.allocator.create(Bank);
    defer testing.allocator.destroy(bank);

    for (std.enums.values(Model)) |model| {
        const layout = layouts.getPtrConst(model);
        const stages: f64 = @floatFromInt(layout.stage_count);
        const steps: f64 = @floatFromInt(layout.band_count - 1);
        const span: f64 = layout.frequency_hz_high / layout.frequency_hz_low;
        const ratio: f64 = std.math.pow(f64, span, 1.0 / steps);
        const share_squared: f64 = std.math.pow(f64, 2, 1.0 / stages) - 1;
        const quality: f64 = layout.quality;
        const crossing: f64 = std.math.pow(f64, 1 + quality * quality * share_squared, -stages / 2);

        bank_design(bank, .{ .model = model, .slide_semitones = 0, .stretch = 0 });

        for (0..layout.band_count) |band| {
            const centre_hz = centre_hz_of(model, @intCast(band));
            const filters = bank.analysis[band][0..layout.stage_count];
            const peak_hz = peak_hz_of(filters, .{ .centre_hz = centre_hz, .ratio = ratio });

            try testing.expectApproxEqAbs(1.0, cascade_magnitude(filters, centre_hz), 1e-3);
            try testing.expectApproxEqRel(centre_hz, peak_hz, 2e-3);

            if (centre_hz * ratio > 2000) continue;

            const measured = cascade_magnitude(filters, centre_hz * @sqrt(ratio));

            try testing.expectApproxEqRel(crossing, measured, 0.03);
        }
    }
}

test "a sine on one band lands in that band, and a slide of twelve semitones lifts it an octave" {
    const centre_hz = centre_hz_of(.studio_sixteen, 7);
    const tone: Tone = .{ .amplitude = 0.3, .frequency_hz = centre_hz };
    var settings = quiet_settings(.studio_sixteen);
    var powers: [harmonics_count]f64 = undefined;

    try band_powers(&settings, tone, &powers);
    try testing.expect(share_near(&powers, centre_hz) > 0.6);
    try testing.expect(share_near(&powers, 2 * centre_hz) < 0.05);

    settings.slide_semitones = 12;

    try band_powers(&settings, tone, &powers);
    try testing.expect(share_near(&powers, 2 * centre_hz) > 0.6);
    try testing.expect(share_near(&powers, centre_hz) < 0.05);
}

test "stretch scales each band's distance in octaves from the middle of the range" {
    const layout = layouts.getPtrConst(.studio_sixteen);
    const pivot_hz: f64 = @sqrt(layout.frequency_hz_low * layout.frequency_hz_high);
    const centre_hz = centre_hz_of(.studio_sixteen, 12);
    const tone: Tone = .{ .amplitude = 0.3, .frequency_hz = centre_hz };
    var settings = quiet_settings(.studio_sixteen);
    var powers: [harmonics_count]f64 = undefined;

    for ([_]f32{ 1, -1 }) |stretch| {
        const factor: f64 = std.math.exp2(@as(f64, stretch));
        const moved_hz: f64 = pivot_hz * std.math.pow(f64, centre_hz / pivot_hz, factor);

        settings.stretch = stretch;

        try band_powers(&settings, tone, &powers);
        try testing.expect(share_near(&powers, moved_hz) > 0.6);
        try testing.expect(share_near(&powers, centre_hz) < 0.05);
    }
}

test "every model brings a sung vowel out within 2 dB of the singer's level" {
    const vocoder = try testing.allocator.create(Vocoder);
    defer testing.allocator.destroy(vocoder);

    const studio = try Studio.create(150);
    defer studio.destroy();

    carrier_fill(studio.carrier, 220);

    try vowel_fill(studio.modulator, .{
        .frequency_end = 220,
        .frequency_start = 220,
        .vibrato_cents = 40,
    });

    const settled = 50 * frame_samples;
    const singer_rms: f64 = root_mean_square(studio.modulator[settled..]);

    for (std.enums.values(Model)) |model| {
        var settings = Settings.default;

        settings.model = model;
        vocoder.init();
        studio.record(vocoder, &settings, true);

        const output_rms: f64 = root_mean_square(studio.left[settled..]);

        try testing.expect(@abs(decibels_of(output_rms / singer_rms)) < 2);
    }
}

test "chorus at zero leaves the channels identical, and more chorus keeps each within 1 dB" {
    const vocoder = try testing.allocator.create(Vocoder);
    defer testing.allocator.destroy(vocoder);

    const studio = try Studio.create(300);
    defer studio.destroy();

    carrier_fill(studio.carrier, 196);

    try vowel_fill(studio.modulator, .{
        .frequency_end = 196,
        .frequency_start = 196,
        .vibrato_cents = 40,
    });

    var settings = Settings.default;

    vocoder.init();
    studio.record(vocoder, &settings, true);

    try testing.expectEqualSlices(f32, studio.left, studio.right);

    const settled = 60 * frame_samples;
    const dry_rms: f64 = root_mean_square(studio.left[settled..]);

    for ([_]f32{ 0.5, 1 }) |chorus| {
        settings.chorus = chorus;
        vocoder.init();
        studio.record(vocoder, &settings, true);

        const left_rms: f64 = root_mean_square(studio.left[settled..]);
        const right_rms: f64 = root_mean_square(studio.right[settled..]);

        const spread_rms = side_rms(&.{
            .left = studio.left[settled..],
            .right = studio.right[settled..],
        });

        try testing.expect(@abs(decibels_of(left_rms / dry_rms)) < 1);
        try testing.expect(@abs(decibels_of(right_rms / dry_rms)) < 1);
        try testing.expect(spread_rms > 0.1 * dry_rms);
    }
}

test "the detector reads white noise at the ratio of its filters' noise bandwidths" {
    const vocoder = try testing.allocator.create(Vocoder);
    defer testing.allocator.destroy(vocoder);

    const singer = try testing.allocator.create(Singer);
    defer testing.allocator.destroy(singer);

    vocoder.init();
    singer.init(singer_seed);

    var noise: [frame_samples]f32 = undefined;
    var ratio_db_total: f64 = 0;

    for (0..detector_frames) |frame| {
        singer.noise(0.5, &noise);

        const ratio_db: f64 = vocoder.detector_ratio_db(&noise);

        if (frame >= detector_settle_frames) ratio_db_total += ratio_db;
    }

    const counted: f64 = @floatFromInt(detector_frames - detector_settle_frames);
    const measured_db: f64 = ratio_db_total / counted;
    const high: f64 = noise_bandwidth_of(&detector_of(detector_high_hz));
    const low: f64 = noise_bandwidth_of(&detector_of(detector_low_hz));
    const expected_db: f64 = 10 * @log10(high / low);

    try testing.expectApproxEqAbs(expected_db, measured_db, 0.5);
}

test "the unvoiced share rises with the ratio and the sensitivity, and more so when unvoiced" {
    var middle_previous: f32 = 0;

    for (0..61) |ratio_step| {
        const ratio_db: f32 = @as(f32, @floatFromInt(ratio_step)) - 40;
        var voiced_previous: f32 = 0;

        for (0..11) |sensitivity_step| {
            const sensitivity: f32 = @as(f32, @floatFromInt(sensitivity_step)) / 10.0;
            const voiced = unvoiced_of(sensitivity, .{ .ratio_db = ratio_db, .voiced = true });
            const unvoiced = unvoiced_of(sensitivity, .{ .ratio_db = ratio_db, .voiced = false });

            try testing.expect(voiced >= voiced_previous);
            try testing.expect(unvoiced >= voiced);

            voiced_previous = voiced;
        }

        const middle = unvoiced_of(0.5, .{ .ratio_db = ratio_db, .voiced = true });

        try testing.expect(middle >= middle_previous);

        middle_previous = middle;
    }

    try testing.expectEqual(@as(f32, 0), unvoiced_of(1, .{ .ratio_db = -40, .voiced = true }));
    try testing.expectEqual(@as(f32, 1), unvoiced_of(0, .{ .ratio_db = 20, .voiced = false }));
}

test "a whisper over a silent carrier comes out at its level, and not at all without noise" {
    const vocoder = try testing.allocator.create(Vocoder);
    defer testing.allocator.destroy(vocoder);

    const studio = try Studio.create(100);
    defer studio.destroy();

    @memset(studio.carrier, 0);

    try whisper_fill(studio.modulator, 0.1);

    var settings = Settings.default;

    settings.noise = 1;
    vocoder.init();
    studio.record(vocoder, &settings, false);

    const settled = 30 * frame_samples;
    const whisper_rms: f64 = root_mean_square(studio.modulator[settled..]);
    const output_rms: f64 = root_mean_square(studio.left[settled..]);

    try testing.expect(@abs(decibels_of(output_rms / whisper_rms)) < 2);

    settings.noise = 0;
    vocoder.init();
    studio.record(vocoder, &settings, false);

    for (studio.left) |sample| try testing.expectEqual(@as(f32, 0), sample);
}

test "a sung vowel takes no noise, so the noise amount leaves its output unchanged" {
    const vocoder = try testing.allocator.create(Vocoder);
    defer testing.allocator.destroy(vocoder);

    const studio = try Studio.create(60);
    defer studio.destroy();

    const quiet = try testing.allocator.alloc(f32, studio.left.len);
    defer testing.allocator.free(quiet);

    carrier_fill(studio.carrier, 220);

    try vowel_fill(studio.modulator, .{ .frequency_end = 247, .frequency_start = 220 });

    var settings = Settings.default;

    settings.noise = 0;
    vocoder.init();
    studio.record(vocoder, &settings, true);
    @memcpy(quiet, studio.left);

    settings.noise = 1;
    vocoder.init();
    studio.record(vocoder, &settings, true);

    try testing.expectEqualSlices(f32, quiet, studio.left);
}

test "smear keeps the sum of the envelopes and gives each neighbour a third at full amount" {
    var prng = std.Random.DefaultPrng.init(0x5eed_cafe);
    const random = prng.random();
    var envelopes: [bands_max]f32 = undefined;

    for (0..200) |_| {
        const count = random.intRangeAtMost(u32, bands_min, bands_max);
        const amount = random.float(f32);
        var total: f32 = 0;

        for (envelopes[0..count]) |*envelope| {
            envelope.* = random.float(f32);
            total += envelope.*;
        }

        const smeared = smear_of(envelopes[0..count], amount);
        var smeared_total: f32 = 0;

        for (smeared[0..count]) |envelope| smeared_total += envelope;

        try testing.expectApproxEqRel(total, smeared_total, 1e-5);

        for (smeared[count..]) |envelope| try testing.expectEqual(@as(f32, 0), envelope);

        const unchanged = smear_of(envelopes[0..count], 0);

        try testing.expectEqualSlices(f32, envelopes[0..count], unchanged[0..count]);
    }

    var single: [bands_max]f32 = @splat(0);

    single[5] = 1;

    const spread = smear_of(single[0..16], 1);

    try testing.expectEqual(@as(f32, 0), spread[3]);
    try testing.expectApproxEqAbs(@as(f32, 1.0 / 3.0), spread[4], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1.0 / 3.0), spread[5], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1.0 / 3.0), spread[6], 1e-6);
    try testing.expectEqual(@as(f32, 0), spread[7]);
}

test "the vector bank renders what the scalar filters render band by band" {
    const banks = try testing.allocator.alloc(Bank, 2);
    defer testing.allocator.free(banks);

    const key: Key = .{ .model = .phonetic_twenty_two, .slide_semitones = 0, .stretch = 0 };
    const layout = layouts.getPtrConst(key.model);
    var prng = std.Random.DefaultPrng.init(0x7ec0de);
    const random = prng.random();
    var carrier: [frame_samples]f32 = undefined;
    var modulator: [frame_samples]f32 = undefined;
    var noise: [frame_samples]f32 = undefined;
    var vector_output: [frame_samples]f32 = undefined;
    var scalar_output: [frame_samples]f32 = undefined;

    try testing.expect(layout.band_count % lane_count != 0);

    const frame: Frame = .{
        .attack = .{ .end = 0.02, .start = 0.05 },
        .carrier = &carrier,
        .modulator = &modulator,
        .noise = &noise,
        .release = .{ .end = 0.002, .start = 0.004 },
        .smear = .{ .end = 0.6, .start = 0.2 },
    };

    bank_design(&banks[0], key);
    banks[1] = banks[0];

    for (0..4) |_| {
        for (&carrier, &modulator, &noise) |*tone, *voice, *hiss| {
            tone.* = random.float(f32) * 2 - 1;
            voice.* = random.float(f32) * 2 - 1;
            hiss.* = (random.float(f32) * 2 - 1) * 0.1;
        }

        bank_render(&banks[0], &frame, &vector_output);
        scalar_render(&banks[1], &frame, &scalar_output);

        for (vector_output, scalar_output) |vector, scalar| {
            try testing.expectApproxEqAbs(scalar, vector, 1e-5 * @max(1, @abs(scalar)));
        }
    }

    const analysis_vector = std.mem.asBytes(&banks[0].analysis);
    const analysis_scalar = std.mem.asBytes(&banks[1].analysis);
    const synthesis_vector = std.mem.asBytes(&banks[0].synthesis);
    const synthesis_scalar = std.mem.asBytes(&banks[1].synthesis);

    try testing.expect(banks[0].envelopes[0] > 0);
    try testing.expectEqualSlices(f32, &banks[1].envelopes, &banks[0].envelopes);
    try testing.expectEqualSlices(u8, analysis_scalar, analysis_vector);
    try testing.expectEqualSlices(u8, synthesis_scalar, synthesis_vector);
}

fn scalar_render(bank: *Bank, frame: *const Frame, output: *[frame_samples]f32) void {
    const layout = layouts.getPtrConst(bank.key.model);
    const count = layout.band_count;
    const stages = layout.stage_count;

    assert(count >= bands_min);
    assert(stages >= 1);

    for (output, 0..) |*result, index| {
        const share = share_of(@intCast(index));
        const attack = frame.attack.at(share);
        const release = frame.release.at(share);
        const side = frame.smear.at(share) / 3.0;
        const centre = 1 - 2 * side;
        var total: f32 = 0;

        for (bank.analysis[0..count], bank.envelopes[0..count]) |*filters, *envelope| {
            var analysed = frame.modulator[index];

            for (filters[0..stages]) |*filter| analysed = filter.process(analysed);

            const level = @abs(analysed);
            const speed = if (level > envelope.*) attack else release;

            envelope.* += (level - envelope.*) * speed;
        }

        for (0..count) |band| {
            const below = bank.envelopes[band -| 1];
            const above = bank.envelopes[@min(band + 1, count - 1)];
            const smeared = centre * bank.envelopes[band] + side * (below + above);
            const hiss = frame.noise[index] * bank.noise_weights[band];
            var filtered = frame.carrier[index] + hiss;

            for (bank.synthesis[band][0..stages]) |*filter| filtered = filter.process(filtered);

            total += filtered * smeared * bank.weights[band];
        }

        result.* = total;
    }

    bank_flush(bank, layout);
}

test "the banks change only with the model, slide, or stretch, and a retune leaves analysis alone" {
    const steady = try testing.allocator.create(Vocoder);
    defer testing.allocator.destroy(steady);

    const moving = try testing.allocator.create(Vocoder);
    defer testing.allocator.destroy(moving);

    const studio = try Studio.create(60);
    defer studio.destroy();

    carrier_fill(studio.carrier, 220);

    try vowel_fill(studio.modulator, .{ .frequency_end = 330, .frequency_start = 220 });

    steady.init();
    moving.init();

    var output: Stereo = undefined;
    var flips: u32 = 0;

    for (0..60) |frame| {
        const share: f32 = @as(f32, @floatFromInt(frame)) / 60.0;
        var settings = Settings.default;

        settings.attack_ms = 1 + 20 * share;
        settings.chorus = share;
        settings.emphasis = 1 - share;
        settings.release_ms = 10 + 100 * share;
        settings.smear = share;

        var moved = settings;

        moved.slide_semitones = if (frame >= 20) 5 else 0;
        moved.stretch = if (frame >= 40) -0.5 else 0;

        const offset = frame * frame_samples;

        const signals: Signals = .{
            .carrier = studio.carrier[offset..][0..frame_samples],
            .modulator = studio.modulator[offset..][0..frame_samples],
            .voiced = true,
        };

        const active = moving.active;

        steady.process(&settings, &signals, &output);
        moving.process(&moved, &signals, &output);

        if (moving.active != active) flips += 1;

        const steady_bank = &steady.banks[steady.active];
        const moving_bank = &moving.banks[moving.active];
        const steady_analysis = std.mem.asBytes(&steady_bank.analysis);
        const moving_analysis = std.mem.asBytes(&moving_bank.analysis);

        try testing.expectEqual(@as(u1, 0), steady.active);
        try testing.expectEqualSlices(u8, steady_analysis, moving_analysis);
        try testing.expectEqualSlices(f32, &steady_bank.envelopes, &moving_bank.envelopes);
    }

    try testing.expectEqual(@as(u32, 2), flips);
}

test "a change of model, slide, stretch, or chorus mid phrase moves the output without a click" {
    const vocoder = try testing.allocator.create(Vocoder);
    defer testing.allocator.destroy(vocoder);

    const studio = try Studio.create(140);
    defer studio.destroy();

    sine_fill(studio.carrier, .{ .amplitude = 0.5, .frequency_hz = 300 });

    try vowel_fill(studio.modulator, .{
        .frequency_end = 220,
        .frequency_start = 220,
        .vibrato_cents = 30,
    });

    const changes = [_]u32{ 40, 60, 80, 100, 120 };
    var settings = Settings.default;
    var output: Stereo = undefined;

    vocoder.init();

    for (0..140) |frame| {
        const offset = frame * frame_samples;

        if (frame == changes[0]) settings.model = .dense_forty;
        if (frame == changes[1]) settings.slide_semitones = 7;
        if (frame == changes[2]) settings.stretch = 0.6;
        if (frame == changes[3]) settings.chorus = 1;
        if (frame == changes[4]) settings.model = .ringing_eight;

        const signals: Signals = .{
            .carrier = studio.carrier[offset..][0..frame_samples],
            .modulator = studio.modulator[offset..][0..frame_samples],
            .voiced = true,
        };

        vocoder.process(&settings, &signals, &output);
        @memcpy(studio.left[offset..][0..frame_samples], &output.left);
        @memcpy(studio.right[offset..][0..frame_samples], &output.right);
    }

    for (changes) |change| {
        for ([_][]const f32{ studio.left, studio.right }) |channel| {
            const start = change * frame_samples;
            const transition = step_max(channel[start - 1 .. start + frame_samples]);
            const before = step_max(channel[start - 8 * frame_samples .. start]);
            const after = step_max(channel[start + frame_samples .. start + 9 * frame_samples]);

            try testing.expect(transition <= 1.25 * @max(before, after));
        }
    }
}

test "the unvoiced level after a whisper falls to exact zero and never holds a subnormal" {
    const vocoder = try testing.allocator.create(Vocoder);
    defer testing.allocator.destroy(vocoder);

    const frames = 240;
    const studio = try Studio.create(frames);
    defer studio.destroy();

    const whispered = 20 * frame_samples;
    const vowel: Singer.Phrase = .{ .frequency_end = 220, .frequency_start = 220 };

    carrier_fill(studio.carrier, 220);
    try whisper_fill(studio.modulator[0..whispered], 0.1);
    try vowel_fill(studio.modulator[whispered..], vowel);

    var settings = Settings.default;
    var output: Stereo = undefined;
    var peak: f32 = 0;

    settings.noise = 1;
    vocoder.init();

    for (0..frames) |frame| {
        const offset = frame * frame_samples;

        const signals: Signals = .{
            .carrier = studio.carrier[offset..][0..frame_samples],
            .modulator = studio.modulator[offset..][0..frame_samples],
            .voiced = offset >= whispered,
        };

        vocoder.process(&settings, &signals, &output);
        peak = @max(peak, vocoder.unvoiced);

        if (vocoder.unvoiced != 0) try testing.expect(std.math.isNormal(vocoder.unvoiced));
    }

    try testing.expect(peak > 0.5);
    try testing.expectEqual(@as(f32, 0), vocoder.unvoiced);
}

test "silence after a phrase settles to exact zeros with no denormal tail" {
    const vocoder = try testing.allocator.create(Vocoder);
    defer testing.allocator.destroy(vocoder);

    const studio = try Studio.create(400);
    defer studio.destroy();

    const sung = 100 * frame_samples;

    carrier_fill(studio.carrier, 220);
    @memset(studio.modulator, 0);

    try vowel_fill(studio.modulator[0..sung], .{ .frequency_end = 220, .frequency_start = 220 });

    var settings = Settings.default;

    settings.model = .dense_forty;
    vocoder.init();
    studio.record(vocoder, &settings, false);

    const bank = &vocoder.banks[vocoder.active];

    try testing.expect(root_mean_square(studio.left[0..sung]) > 0.01);

    for (studio.left[300 * frame_samples ..]) |sample| try testing.expectEqual(@as(f32, 0), sample);
    for (bank.envelopes) |envelope| try testing.expectEqual(@as(f32, 0), envelope);

    for (bank.analysis) |filters| {
        for (filters) |filter| try testing.expectEqual(@as(f32, 0), filter.residue());
    }

    try testing.expectEqual(@as(f32, 0), vocoder.level);
    try testing.expectEqual(@as(f32, 0), vocoder.emphasis_state);
}

test "emphasis lifts the top by its shelf gain and leaves the bottom alone" {
    const vocoder = try testing.allocator.create(Vocoder);
    defer testing.allocator.destroy(vocoder);

    var input: [10 * frame_samples]f32 = undefined;
    var output: [10 * frame_samples]f32 = undefined;

    for ([_]f64{ 100, 1000, 2000, 5000, 12000 }) |frequency_hz| {
        vocoder.init();
        sine_fill(&input, .{ .amplitude = 0.25, .frequency_hz = frequency_hz });

        for (0..10) |frame| {
            const range = frame * frame_samples;
            const source = input[range..][0..frame_samples];
            const target = output[range..][0..frame_samples];

            vocoder.emphasis_apply(.{ .end = 1, .start = 1 }, source, target);
        }

        const amplitude: f64 = amplitude_at(output[5 * frame_samples ..], frequency_hz);
        const measured: f64 = amplitude / 0.25;

        try testing.expectApproxEqRel(shelf_magnitude_of(frequency_hz), measured, 2e-3);
    }

    try testing.expect(decibels_of(shelf_magnitude_of(100)) < 0.02 * emphasis_db_max);
    try testing.expect(decibels_of(shelf_magnitude_of(12000)) > 9);
}
