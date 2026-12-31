const std = @import("std");

const Corrector = @import("corrector.zig");
const Detector = @import("detector.zig");
const scale = @import("scale.zig");

const Effect = @import("rack.zig").Kind;
const Glottis = @import("tract.zig").Glottis;
const Model = @import("vocoder.zig").Model;
const Wave = @import("synth.zig").Wave;

const assert = std.debug.assert;

const Chord = scale.Chord;
const HarmonyMode = Corrector.HarmonyMode;
const Input = Detector.Input;
const Inversion = Corrector.Inversion;
const Key = scale.Key;
const Pattern = Corrector.Pattern;
const Scale = scale.Scale;
const Shape = Corrector.Shape;
const Style = Corrector.Style;
const Temperament = scale.Temperament;
const Trigger = Corrector.Trigger;

pub const Controls = packed struct(u1280) {
    correction: Correction,
    tuning: Tuning,
    vibrato: Vibrato,
    harmony: Harmony,
    voices: Voices,
    character: Character,
    backing: Backing,
    master: Master,
    lead: Lead,
    double: Double,
    choir: Choir,
    motion: Motion,
    vocoder: Vocoder,
    synth: Synth,
    rack: Rack,
    pads: Pads,
    throat: Throat,
    contour: Contour,
    aspiration: Aspiration,
    mutator: Mutator,

    pub const Correction = packed struct(u64) {
        enabled: bool,
        key: Key,
        key_detection: bool,
        scale: Scale,
        retune_ms: u9,
        humanize_percent: u7,
        flex_percent: u7,
        tracking_percent: u7,
        input: Input,
        classic: bool,
        formant: bool,
        throat_percent: u8,
        natural_vibrato_db: i5,
        low_latency: bool,
        padding: u4 = 0,
    };

    pub const Tuning = packed struct(u64) {
        transpose_semitones: i6,
        detune_cents: i8,
        temperament: Temperament,
        removed: u12,
        bypassed: u12,
        padding: u24 = 0,
    };

    pub const Vibrato = packed struct(u64) {
        shape: Shape,
        rate_tenths: u7,
        onset_delay_tens: u7,
        onset_rate_tens: u7,
        variation_percent: u7,
        pitch_cents: u7,
        amplitude_percent: u7,
        formant_percent: u7,
        padding: u13 = 0,
    };

    pub const Harmony = packed struct(u64) {
        mode: HarmonyMode,
        chord_root: Key,
        chord: Chord,
        degree: u3,
        inversion: Inversion,
        spread: u2,
        register: u3,
        interval_1: i6,
        interval_2: i6,
        interval_3: i6,
        interval_4: i6,
        padding: u20 = 0,
    };

    pub const Voices = packed struct(u64) {
        level_1: u7,
        level_2: u7,
        level_3: u7,
        level_4: u7,
        pan_1: i8,
        pan_2: i8,
        pan_3: i8,
        pan_4: i8,
        padding: u4 = 0,

        pub fn active(voices: Voices) bool {
            assert(voices.padding == 0);
            assert(Corrector.harmony_voices == 4);

            if (voices.level_1 > 0) return true;
            if (voices.level_2 > 0) return true;
            if (voices.level_3 > 0) return true;

            return voices.level_4 > 0;
        }
    };

    pub const Character = packed struct(u64) {
        throat_1: u8,
        throat_2: u8,
        throat_3: u8,
        throat_4: u8,
        padding: u32 = 0,
    };

    pub const Backing = packed struct(u64) {
        naturalize_percent: u7,
        pitch_variation_percent: u7,
        timing_variation_percent: u7,
        glide_ms: u9,
        vibrato_rate_tenths: u7,
        vibrato_delay_tens: u7,
        vibrato_pitch_cents: u7,
        vibrato_amplitude_percent: u7,
        padding: u6 = 0,
    };

    pub const Master = packed struct(u64) {
        width_percent: u7,
        gate_db: i8,
        attack_ms: u7,
        release_ms: u9,
        low_cut_hz: u9,
        high_cut_hundreds: u8,
        padding: u16 = 0,
    };

    pub const Lead = packed struct(u64) {
        level: u7,
        pan: i8,
        padding: u49 = 0,

        pub fn active(lead: Lead) bool {
            assert(lead.padding == 0);
            assert(lead.level <= 100);

            if (lead.level != 100) return true;

            return lead.pan != 0;
        }
    };

    pub const Double = packed struct(u64) {
        level: u7,
        pan: i8,
        pitch_variation_percent: u7,
        timing_variation_percent: u7,
        timbre: i8,
        vibrato: i8,
        padding: u19 = 0,
    };

    pub const Choir = packed struct(u64) {
        singers: Singers,
        lead: bool,
        voice_1: bool,
        voice_2: bool,
        voice_3: bool,
        voice_4: bool,
        level_percent: u7,
        vibrato_percent: u7,
        pitch_percent: u7,
        timing_percent: u7,
        spread_percent: u7,
        padding: u21 = 0,

        pub fn active(choir: Choir) bool {
            assert(choir.padding == 0);
            assert(choir.level_percent <= 100);

            if (choir.level_percent == 0) return false;
            if (choir.lead) return true;
            if (choir.voice_1) return true;
            if (choir.voice_2) return true;
            if (choir.voice_3) return true;

            return choir.voice_4;
        }
    };

    pub const Motion = packed struct(u64) {
        pattern: Pattern,
        tempo_bpm: u8,
        division: Division,
        style: Style,
        trigger: Trigger,
        padding: u43 = 0,
    };

    pub const Vocoder = packed struct(u64) {
        model: Model,
        level_percent: u7,
        slide_semitones: i6,
        stretch_percent: i8,
        attack_ms: u8,
        release_tens: u7,
        smear_percent: u7,
        emphasis_percent: u7,
        chorus_percent: u7,
        padding: u2 = 0,
    };

    pub const Synth = packed struct(u64) {
        notes: Notes,
        wave_1: Wave,
        wave_2: Wave,
        width_percent: u7,
        octave_1: i3,
        octave_2: i3,
        interval_1: i5,
        interval_2: i5,
        detune_cents: u7,
        mix_percent: u7,
        glide_tens: u7,
        noise_percent: u7,
        noise_sensitivity_percent: u7,
        padding: u2 = 0,
    };

    pub const Rack = packed struct(u64) {
        effect_1: Effect,
        effect_2: Effect,
        effect_3: Effect,
        effect_4: Effect,
        gain_db: i5,
        padding: u51 = 0,

        pub fn active(rack: Rack) bool {
            assert(rack.padding == 0);
            assert(@abs(rack.gain_db) <= 12);

            if (rack.gain_db != 0) return true;
            if (rack.effect_1 != .off) return true;
            if (rack.effect_2 != .off) return true;
            if (rack.effect_3 != .off) return true;

            return rack.effect_4 != .off;
        }
    };

    pub const Pads = packed struct(u64) {
        x_1: u7,
        x_2: u7,
        x_3: u7,
        x_4: u7,
        y_1: u7,
        y_2: u7,
        y_3: u7,
        y_4: u7,
        padding: u8 = 0,
    };

    pub const Throat = packed struct(u64) {
        width_percent: u8,
        glottis_source: Glottis,
        glottis: Glottis,
        pulse_percent: u7,
        breath_percent: u7,
        breath_cut_hundreds: u7,
        position_2: u7,
        position_3: u7,
        position_4: u7,
        position_5: u7,
        padding: u3 = 0,

        pub fn active(throat: Throat) bool {
            assert(throat.padding == 0);
            assert(throat.width_percent >= 50);

            if (throat.width_percent != 100) return true;
            if (throat.glottis != throat.glottis_source) return true;
            if (throat.pulse_percent != 50) return true;

            return throat.breath_percent > 0;
        }
    };

    pub const Contour = packed struct(u64) {
        width_1: u8,
        width_2: u8,
        width_3: u8,
        width_4: u8,
        width_5: u8,
        padding: u24 = 0,

        pub fn active(contour: Contour) bool {
            assert(contour.padding == 0);
            assert(contour.width_1 >= 50);

            if (contour.width_1 != 100) return true;
            if (contour.width_2 != 100) return true;
            if (contour.width_3 != 100) return true;
            if (contour.width_4 != 100) return true;

            return contour.width_5 != 100;
        }
    };

    pub const Aspiration = packed struct(u64) {
        level_db: i5,
        eq_frequency_hz: u12,
        eq_gain_db: i5,
        eq_quality_tenths: u7,
        padding: u35 = 0,

        pub fn active(aspiration: Aspiration) bool {
            assert(aspiration.padding == 0);
            assert(aspiration.eq_quality_tenths >= 1);

            if (aspiration.level_db != 0) return true;

            return aspiration.eq_gain_db != 0;
        }
    };

    pub const Mutator = packed struct(u64) {
        mutation: u5,
        mix_percent: u7,
        alienize: bool,
        synchronize: bool,
        dialect_percent: u7,
        division: Division,
        padding: u39 = 0,

        pub fn active(mutator: Mutator) bool {
            assert(mutator.padding == 0);
            assert(mutator.mutation <= mutation_max);

            if (mutator.alienize) return true;
            if (mutator.mutation == 0) return false;

            return mutator.mix_percent > 0;
        }
    };

    pub const neutral: Controls = .{
        .correction = .{
            .enabled = false,
            .key = .c_natural,
            .key_detection = false,
            .scale = .chromatic,
            .retune_ms = 20,
            .humanize_percent = 0,
            .flex_percent = 0,
            .tracking_percent = 50,
            .input = .alto_tenor,
            .classic = false,
            .formant = true,
            .throat_percent = 100,
            .natural_vibrato_db = 0,
            .low_latency = false,
        },
        .tuning = .{
            .transpose_semitones = 0,
            .detune_cents = 0,
            .temperament = .equal,
            .removed = 0,
            .bypassed = 0,
        },
        .vibrato = .{
            .shape = .none,
            .rate_tenths = 55,
            .onset_delay_tens = 30,
            .onset_rate_tens = 30,
            .variation_percent = 0,
            .pitch_cents = 30,
            .amplitude_percent = 10,
            .formant_percent = 0,
        },
        .harmony = .{
            .mode = .scale,
            .chord_root = .c_natural,
            .chord = .major,
            .degree = 0,
            .inversion = .root,
            .spread = 0,
            .register = 3,
            .interval_1 = 2,
            .interval_2 = 4,
            .interval_3 = -3,
            .interval_4 = 7,
        },
        .voices = .{
            .level_1 = 0,
            .level_2 = 0,
            .level_3 = 0,
            .level_4 = 0,
            .pan_1 = 0,
            .pan_2 = 0,
            .pan_3 = 0,
            .pan_4 = 0,
        },
        .character = .{
            .throat_1 = 100,
            .throat_2 = 100,
            .throat_3 = 100,
            .throat_4 = 100,
        },
        .backing = .{
            .naturalize_percent = 100,
            .pitch_variation_percent = 30,
            .timing_variation_percent = 30,
            .glide_ms = 0,
            .vibrato_rate_tenths = 55,
            .vibrato_delay_tens = 30,
            .vibrato_pitch_cents = 0,
            .vibrato_amplitude_percent = 0,
        },
        .master = .{
            .width_percent = 100,
            .gate_db = gate_db_min,
            .attack_ms = 5,
            .release_ms = 150,
            .low_cut_hz = low_cut_hz_min,
            .high_cut_hundreds = high_cut_hundreds_max,
        },
        .lead = .{
            .level = 100,
            .pan = 0,
        },
        .double = .{
            .level = 0,
            .pan = 0,
            .pitch_variation_percent = 50,
            .timing_variation_percent = 50,
            .timbre = 0,
            .vibrato = 0,
        },
        .choir = .{
            .singers = .eight,
            .lead = false,
            .voice_1 = false,
            .voice_2 = false,
            .voice_3 = false,
            .voice_4 = false,
            .level_percent = 50,
            .vibrato_percent = 30,
            .pitch_percent = 50,
            .timing_percent = 50,
            .spread_percent = 50,
        },
        .motion = .{
            .pattern = .off,
            .tempo_bpm = 120,
            .division = .sixteenth,
            .style = .hard,
            .trigger = .auto,
        },
        .vocoder = .{
            .model = .studio_sixteen,
            .level_percent = 0,
            .slide_semitones = 0,
            .stretch_percent = 0,
            .attack_ms = 5,
            .release_tens = 5,
            .smear_percent = 0,
            .emphasis_percent = 50,
            .chorus_percent = 0,
        },
        .synth = .{
            .notes = .lead,
            .wave_1 = .saw,
            .wave_2 = .saw,
            .width_percent = 50,
            .octave_1 = 0,
            .octave_2 = 0,
            .interval_1 = 0,
            .interval_2 = 0,
            .detune_cents = 10,
            .mix_percent = 0,
            .glide_tens = 0,
            .noise_percent = 30,
            .noise_sensitivity_percent = 50,
        },
        .rack = .{
            .effect_1 = .off,
            .effect_2 = .off,
            .effect_3 = .off,
            .effect_4 = .off,
            .gain_db = 0,
        },
        .pads = .{
            .x_1 = 50,
            .x_2 = 50,
            .x_3 = 50,
            .x_4 = 50,
            .y_1 = 50,
            .y_2 = 50,
            .y_3 = 50,
            .y_4 = 50,
        },
        .throat = .{
            .width_percent = 100,
            .glottis_source = .medium,
            .glottis = .medium,
            .pulse_percent = 50,
            .breath_percent = 0,
            .breath_cut_hundreds = 30,
            .position_2 = 20,
            .position_3 = 40,
            .position_4 = 60,
            .position_5 = 80,
        },
        .contour = .{
            .width_1 = 100,
            .width_2 = 100,
            .width_3 = 100,
            .width_4 = 100,
            .width_5 = 100,
        },
        .aspiration = .{
            .level_db = 0,
            .eq_frequency_hz = 1000,
            .eq_gain_db = 0,
            .eq_quality_tenths = 10,
        },
        .mutator = .{
            .mutation = 0,
            .mix_percent = 100,
            .alienize = false,
            .synchronize = false,
            .dialect_percent = 50,
            .division = .eighth,
        },
    };

    pub fn valid(controls: *const Controls) bool {
        assert(@bitSizeOf(Controls) == groups_count * 64);
        assert(std.enums.values(Control).len == control_count);

        inline for (@typeInfo(Controls).@"struct".field_names) |name| {
            if (@field(controls, name).padding != 0) return false;
        }

        for (std.enums.values(Control)) |control| {
            const value = controls.raw(control);
            const range = range_of(control);

            if (value < range.minimum) return false;
            if (value > range.maximum) return false;
        }

        return true;
    }

    pub fn get(controls: *const Controls, control: Control) i32 {
        assert(controls.valid());

        const result = controls.raw(control);

        assert(result >= range_of(control).minimum);
        assert(result <= range_of(control).maximum);

        return result;
    }

    fn raw(controls: *const Controls, control: Control) i32 {
        assert(@backingInt(control) < control_count);
        assert(@bitSizeOf(@TypeOf(controls.*)) == groups_count * 64);

        @setEvalBranchQuota(20_000);

        switch (control) {
            inline else => |tag| {
                const path = comptime path_of(tag);
                const value = @field(@field(controls, path.group), path.field);

                return integer_of(value);
            },
        }
    }

    pub fn set(controls: *Controls, control: Control, value: i32) void {
        assert(controls.valid());
        assert(value >= range_of(control).minimum);
        assert(value <= range_of(control).maximum);

        @setEvalBranchQuota(20_000);

        switch (control) {
            inline else => |tag| {
                const path = comptime path_of(tag);
                const target = &@field(@field(controls, path.group), path.field);

                target.* = value_of(@TypeOf(target.*), value);
            },
        }

        assert(controls.get(control) == value);
    }

    pub fn active(controls: *const Controls) bool {
        assert(controls.valid());
        assert(Corrector.harmony_voices == 4);

        if (controls.correction.enabled) return true;
        if (controls.voices.active()) return true;
        if (controls.lead.active()) return true;
        if (controls.double.level > 0) return true;
        if (controls.vocoder.level_percent > 0) return true;
        if (controls.choir.active()) return true;
        if (controls.mutator.active()) return true;
        if (controls.rack.active()) return true;
        if (controls.aspiration.active()) return true;
        if (controls.throat.active()) return true;

        return controls.contour.active();
    }
};

pub const Division = enum(u4) {
    whole,
    half_dotted,
    half,
    quarter_dotted,
    quarter,
    quarter_triplet,
    eighth_dotted,
    eighth,
    eighth_triplet,
    sixteenth_dotted,
    sixteenth,
    sixteenth_triplet,
    thirty_second_dotted,
    thirty_second,
    thirty_second_triplet,

    pub fn duration_ms(division: Division, tempo_bpm: u32) f32 {
        assert(tempo_bpm >= tempo_bpm_min);
        assert(tempo_bpm <= tempo_bpm_max);

        const beat_ms: f32 = 60_000 / @as(f32, @floatFromInt(tempo_bpm));
        const result: f32 = beat_ms * division_beats.get(division);

        assert(result > 0);
        assert(std.math.isFinite(result));

        return result;
    }
};

pub const Notes = enum(u2) {
    lead,
    harmony,
    chord,
};

pub const Singers = enum(u3) {
    two,
    four,
    eight,
    sixteen,
    thirty_two,

    pub fn count(singers: Singers) u32 {
        assert(@backingInt(singers) <= 4);

        const result = @as(u32, 2) << @backingInt(singers);

        assert(result >= 2);
        assert(result <= 32);

        return result;
    }
};

pub const Preset = enum(u8) {
    alien,
    arpeggio,
    backwards,
    breathy,
    choir,
    chords,
    deep_voice,
    double,
    duet,
    hard_tune,
    harmony,
    natural,
    none,
    opera,
    overdrive,
    pop_star,
    scale_run,
    synth_chord,
    vocoder,
};

pub const Control = enum(u8) {
    correction_enabled,
    correction_key,
    correction_key_detection,
    correction_scale,
    correction_retune_ms,
    correction_humanize_percent,
    correction_flex_percent,
    correction_tracking_percent,
    correction_input,
    correction_classic,
    correction_formant,
    correction_throat_percent,
    correction_natural_vibrato_db,
    correction_low_latency,
    tuning_transpose_semitones,
    tuning_detune_cents,
    tuning_temperament,
    tuning_removed,
    tuning_bypassed,
    vibrato_shape,
    vibrato_rate_tenths,
    vibrato_onset_delay_tens,
    vibrato_onset_rate_tens,
    vibrato_variation_percent,
    vibrato_pitch_cents,
    vibrato_amplitude_percent,
    vibrato_formant_percent,
    harmony_mode,
    harmony_chord_root,
    harmony_chord,
    harmony_degree,
    harmony_inversion,
    harmony_spread,
    harmony_register,
    harmony_interval_1,
    harmony_interval_2,
    harmony_interval_3,
    harmony_interval_4,
    voices_level_1,
    voices_level_2,
    voices_level_3,
    voices_level_4,
    voices_pan_1,
    voices_pan_2,
    voices_pan_3,
    voices_pan_4,
    character_throat_1,
    character_throat_2,
    character_throat_3,
    character_throat_4,
    backing_naturalize_percent,
    backing_pitch_variation_percent,
    backing_timing_variation_percent,
    backing_glide_ms,
    backing_vibrato_rate_tenths,
    backing_vibrato_delay_tens,
    backing_vibrato_pitch_cents,
    backing_vibrato_amplitude_percent,
    master_width_percent,
    master_gate_db,
    master_attack_ms,
    master_release_ms,
    master_low_cut_hz,
    master_high_cut_hundreds,
    lead_level,
    lead_pan,
    double_level,
    double_pan,
    double_pitch_variation_percent,
    double_timing_variation_percent,
    double_timbre,
    double_vibrato,
    choir_singers,
    choir_lead,
    choir_voice_1,
    choir_voice_2,
    choir_voice_3,
    choir_voice_4,
    choir_level_percent,
    choir_vibrato_percent,
    choir_pitch_percent,
    choir_timing_percent,
    choir_spread_percent,
    motion_pattern,
    motion_tempo_bpm,
    motion_division,
    motion_style,
    motion_trigger,
    vocoder_model,
    vocoder_level_percent,
    vocoder_slide_semitones,
    vocoder_stretch_percent,
    vocoder_attack_ms,
    vocoder_release_tens,
    vocoder_smear_percent,
    vocoder_emphasis_percent,
    vocoder_chorus_percent,
    synth_notes,
    synth_wave_1,
    synth_wave_2,
    synth_width_percent,
    synth_octave_1,
    synth_octave_2,
    synth_interval_1,
    synth_interval_2,
    synth_detune_cents,
    synth_mix_percent,
    synth_glide_tens,
    synth_noise_percent,
    synth_noise_sensitivity_percent,
    rack_effect_1,
    rack_effect_2,
    rack_effect_3,
    rack_effect_4,
    rack_gain_db,
    pads_x_1,
    pads_x_2,
    pads_x_3,
    pads_x_4,
    pads_y_1,
    pads_y_2,
    pads_y_3,
    pads_y_4,
    throat_width_percent,
    throat_glottis_source,
    throat_glottis,
    throat_pulse_percent,
    throat_breath_percent,
    throat_breath_cut_hundreds,
    throat_position_2,
    throat_position_3,
    throat_position_4,
    throat_position_5,
    contour_width_1,
    contour_width_2,
    contour_width_3,
    contour_width_4,
    contour_width_5,
    aspiration_level_db,
    aspiration_eq_frequency_hz,
    aspiration_eq_gain_db,
    aspiration_eq_quality_tenths,
    mutator_mutation,
    mutator_mix_percent,
    mutator_alienize,
    mutator_synchronize,
    mutator_dialect_percent,
    mutator_division,
};

pub const Range = struct {
    maximum: i32,
    minimum: i32,
};

pub const Setup = struct {
    input: Input,
    low_latency: bool,
    tracking_percent: u7,
};

const Path = struct {
    field: []const u8,
    group: []const u8,
};

const Bounds = struct {
    control: Control,
    range: Range,
};

pub const gate_db_min: i8 = -80;
pub const high_cut_hundreds_max: u8 = 200;
pub const low_cut_hz_min: u9 = 20;
pub const mutation_max: u5 = 24;
pub const tempo_bpm_max: u32 = 240;
pub const tempo_bpm_min: u32 = 40;
const control_bits_max: u32 = 12;
const control_count: u32 = 148;
const groups_count: u32 = 20;

const division_beats = std.EnumArray(Division, f32).init(.{
    .whole = 4,
    .half_dotted = 3,
    .half = 2,
    .quarter_dotted = 1.5,
    .quarter = 1,
    .quarter_triplet = 2.0 / 3.0,
    .eighth_dotted = 0.75,
    .eighth = 0.5,
    .eighth_triplet = 1.0 / 3.0,
    .sixteenth_dotted = 0.375,
    .sixteenth = 0.25,
    .sixteenth_triplet = 1.0 / 6.0,
    .thirty_second_dotted = 0.1875,
    .thirty_second = 0.125,
    .thirty_second_triplet = 1.0 / 12.0,
});

const bounds = [_]Bounds{
    .{ .control = .correction_retune_ms, .range = .{ .maximum = 400, .minimum = 0 } },
    .{ .control = .correction_throat_percent, .range = .{ .maximum = 180, .minimum = 50 } },
    .{ .control = .correction_natural_vibrato_db, .range = .{ .maximum = 12, .minimum = -12 } },
    .{ .control = .tuning_transpose_semitones, .range = .{ .maximum = 24, .minimum = -24 } },
    .{ .control = .tuning_detune_cents, .range = .{ .maximum = 100, .minimum = -100 } },
    .{ .control = .tuning_removed, .range = .{ .maximum = 0xfff, .minimum = 0 } },
    .{ .control = .tuning_bypassed, .range = .{ .maximum = 0xfff, .minimum = 0 } },
    .{ .control = .vibrato_rate_tenths, .range = .{ .maximum = 100, .minimum = 1 } },
    .{ .control = .harmony_degree, .range = .{ .maximum = 7, .minimum = 0 } },
    .{ .control = .harmony_spread, .range = .{ .maximum = 3, .minimum = 0 } },
    .{ .control = .harmony_register, .range = .{ .maximum = 5, .minimum = 1 } },
    .{ .control = .harmony_interval_1, .range = .{ .maximum = 24, .minimum = -24 } },
    .{ .control = .harmony_interval_2, .range = .{ .maximum = 24, .minimum = -24 } },
    .{ .control = .harmony_interval_3, .range = .{ .maximum = 24, .minimum = -24 } },
    .{ .control = .harmony_interval_4, .range = .{ .maximum = 24, .minimum = -24 } },
    .{ .control = .voices_pan_1, .range = .{ .maximum = 100, .minimum = -100 } },
    .{ .control = .voices_pan_2, .range = .{ .maximum = 100, .minimum = -100 } },
    .{ .control = .voices_pan_3, .range = .{ .maximum = 100, .minimum = -100 } },
    .{ .control = .voices_pan_4, .range = .{ .maximum = 100, .minimum = -100 } },
    .{ .control = .character_throat_1, .range = .{ .maximum = 180, .minimum = 50 } },
    .{ .control = .character_throat_2, .range = .{ .maximum = 180, .minimum = 50 } },
    .{ .control = .character_throat_3, .range = .{ .maximum = 180, .minimum = 50 } },
    .{ .control = .character_throat_4, .range = .{ .maximum = 180, .minimum = 50 } },
    .{ .control = .backing_glide_ms, .range = .{ .maximum = 400, .minimum = 0 } },
    .{ .control = .backing_vibrato_rate_tenths, .range = .{ .maximum = 100, .minimum = 1 } },
    .{ .control = .master_gate_db, .range = .{ .maximum = 0, .minimum = gate_db_min } },
    .{ .control = .master_release_ms, .range = .{ .maximum = 500, .minimum = 0 } },
    .{ .control = .master_low_cut_hz, .range = .{ .maximum = 500, .minimum = low_cut_hz_min } },
    .{
        .control = .master_high_cut_hundreds,
        .range = .{ .maximum = high_cut_hundreds_max, .minimum = 10 },
    },
    .{ .control = .lead_pan, .range = .{ .maximum = 100, .minimum = -100 } },
    .{ .control = .double_pan, .range = .{ .maximum = 100, .minimum = -100 } },
    .{ .control = .double_timbre, .range = .{ .maximum = 100, .minimum = -100 } },
    .{ .control = .double_vibrato, .range = .{ .maximum = 100, .minimum = -100 } },
    .{
        .control = .motion_tempo_bpm,
        .range = .{ .maximum = tempo_bpm_max, .minimum = tempo_bpm_min },
    },
    .{ .control = .vocoder_slide_semitones, .range = .{ .maximum = 24, .minimum = -24 } },
    .{ .control = .vocoder_stretch_percent, .range = .{ .maximum = 100, .minimum = -100 } },
    .{ .control = .vocoder_attack_ms, .range = .{ .maximum = 200, .minimum = 1 } },
    .{ .control = .vocoder_release_tens, .range = .{ .maximum = 100, .minimum = 1 } },
    .{ .control = .synth_width_percent, .range = .{ .maximum = 95, .minimum = 5 } },
    .{ .control = .synth_octave_1, .range = .{ .maximum = 2, .minimum = -2 } },
    .{ .control = .synth_octave_2, .range = .{ .maximum = 2, .minimum = -2 } },
    .{ .control = .synth_interval_1, .range = .{ .maximum = 12, .minimum = -12 } },
    .{ .control = .synth_interval_2, .range = .{ .maximum = 12, .minimum = -12 } },
    .{ .control = .rack_gain_db, .range = .{ .maximum = 12, .minimum = -12 } },
    .{ .control = .throat_width_percent, .range = .{ .maximum = 150, .minimum = 50 } },
    .{ .control = .throat_breath_cut_hundreds, .range = .{ .maximum = 100, .minimum = 5 } },
    .{ .control = .throat_position_2, .range = .{ .maximum = 99, .minimum = 1 } },
    .{ .control = .throat_position_3, .range = .{ .maximum = 99, .minimum = 1 } },
    .{ .control = .throat_position_4, .range = .{ .maximum = 99, .minimum = 1 } },
    .{ .control = .throat_position_5, .range = .{ .maximum = 99, .minimum = 1 } },
    .{ .control = .contour_width_1, .range = .{ .maximum = 150, .minimum = 50 } },
    .{ .control = .contour_width_2, .range = .{ .maximum = 150, .minimum = 50 } },
    .{ .control = .contour_width_3, .range = .{ .maximum = 150, .minimum = 50 } },
    .{ .control = .contour_width_4, .range = .{ .maximum = 150, .minimum = 50 } },
    .{ .control = .contour_width_5, .range = .{ .maximum = 150, .minimum = 50 } },
    .{ .control = .aspiration_level_db, .range = .{ .maximum = 12, .minimum = -12 } },
    .{ .control = .aspiration_eq_frequency_hz, .range = .{ .maximum = 4000, .minimum = 50 } },
    .{ .control = .aspiration_eq_gain_db, .range = .{ .maximum = 12, .minimum = -12 } },
    .{ .control = .aspiration_eq_quality_tenths, .range = .{ .maximum = 100, .minimum = 1 } },
    .{ .control = .mutator_mutation, .range = .{ .maximum = mutation_max, .minimum = 0 } },
};

const ranges = ranges: {
    @setEvalBranchQuota(100_000);

    var result = std.EnumArray(Control, Range).initUndefined();

    for (std.enums.values(Control)) |control| {
        const path = path_of(control);
        const Group = @FieldType(Controls, path.group);
        const Field = @FieldType(Group, path.field);

        result.set(control, default_range_of(Field));
    }

    for (bounds) |entry| result.set(entry.control, entry.range);

    break :ranges result;
};

comptime {
    @setEvalBranchQuota(400_000);

    assert(std.enums.values(Control).len == control_count);
    assert(@typeInfo(Controls).@"struct".field_names.len == groups_count);
    assert(Corrector.degree_max == 7);
    assert(Corrector.spread_max == 3);
    assert(Corrector.register_min == 1);
    assert(Corrector.register_max == 5);

    var fields: u32 = 0;

    for (@typeInfo(Controls).@"struct".field_types) |Group| {
        assert(@bitSizeOf(Group) == 64);

        fields += @typeInfo(Group).@"struct".field_names.len - 1;
    }

    assert(fields == control_count);
    assert(Controls.neutral.valid());
    assert(!Controls.neutral.active());
}

fn path_of(comptime control: Control) Path {
    const name = @tagName(control);
    const split = std.mem.findScalar(u8, name, '_').?;
    const result: Path = .{ .field = name[split + 1 ..], .group = name[0..split] };

    assert(@hasField(Controls, result.group));
    assert(@hasField(@FieldType(Controls, result.group), result.field));

    return result;
}

fn default_range_of(comptime Field: type) Range {
    return switch (@typeInfo(Field)) {
        .bool => .{ .maximum = 1, .minimum = 0 },
        .@"enum" => |enumeration| .{ .maximum = enumeration.field_names.len - 1, .minimum = 0 },
        .int => |integer| if (integer.signedness == .unsigned)
            .{ .maximum = 100, .minimum = 0 }
        else
            .{ .maximum = std.math.maxInt(Field), .minimum = std.math.minInt(Field) },
        else => @compileError("controls: a control must be a bool, an enum, or an integer"),
    };
}

fn integer_of(value: anytype) i32 {
    assert(@bitSizeOf(@TypeOf(value)) <= control_bits_max);

    const result: i32 = switch (@typeInfo(@TypeOf(value))) {
        .bool => @intFromBool(value),
        .@"enum" => @backingInt(value),
        .int => value,
        else => @compileError("controls: a control must be a bool, an enum, or an integer"),
    };

    assert(@abs(result) < 1 << control_bits_max);

    return result;
}

fn value_of(comptime Field: type, value: i32) Field {
    assert(@abs(value) < 1 << control_bits_max);
    assert(@bitSizeOf(Field) <= control_bits_max);

    return switch (@typeInfo(Field)) {
        .bool => value != 0,
        .@"enum" => |enumeration| @fromBackingInt(@as(enumeration.tag_type, @intCast(value))),
        .int => @intCast(value),
        else => @compileError("controls: a control must be a bool, an enum, or an integer"),
    };
}

pub fn range_of(control: Control) Range {
    const result = ranges.get(control);

    assert(result.minimum <= result.maximum);
    assert(result.minimum >= -100);

    return result;
}

pub fn setup_of(controls: *const Controls) Setup {
    assert(controls.valid());
    assert(controls.correction.tracking_percent <= 100);

    const result: Setup = .{
        .input = controls.correction.input,
        .low_latency = controls.correction.low_latency,
        .tracking_percent = controls.correction.tracking_percent,
    };

    assert(result.input == controls.correction.input);

    return result;
}

pub fn controls_of(preset: Preset, setup: Setup) Controls {
    assert(setup.tracking_percent <= 100);
    assert(@backingInt(preset) < std.enums.values(Preset).len);

    var result = preset_controls.get(preset);

    result.correction.input = setup.input;
    result.correction.low_latency = setup.low_latency;
    result.correction.tracking_percent = setup.tracking_percent;

    assert(result.valid());
    assert(std.meta.eql(setup_of(&result), setup));

    return result;
}

pub fn preset_of(controls: *const Controls) ?Preset {
    assert(controls.valid());
    assert(preset_controls.get(.none) == Controls.neutral);

    const setup = setup_of(controls);

    for (std.enums.values(Preset)) |preset| {
        if (controls_of(preset, setup) == controls.*) return preset;
    }

    return null;
}

const gentle: Controls = gentle: {
    var controls = Controls.neutral;

    controls.correction.enabled = true;
    controls.correction.key_detection = true;
    controls.correction.retune_ms = 40;
    controls.correction.humanize_percent = 40;

    break :gentle controls;
};

const snapped: Controls = snapped: {
    var controls = Controls.neutral;

    controls.correction.enabled = true;
    controls.correction.retune_ms = 0;

    break :snapped controls;
};

const chord_tones_removed: scale.Mask = ~scale.chord_mask_of(.major, .c_natural);

const preset_controls = std.EnumArray(Preset, Controls).init(.{
    .alien = alien: {
        var controls = gentle;

        controls.mutator.mutation = 7;
        controls.mutator.mix_percent = 60;
        controls.throat.width_percent = 85;

        break :alien controls;
    },
    .arpeggio = arpeggio: {
        var controls = snapped;

        controls.correction.scale = .major;
        controls.motion.pattern = .arpeggio_up;
        controls.motion.tempo_bpm = 125;
        controls.motion.division = .sixteenth;

        break :arpeggio controls;
    },
    .backwards = backwards: {
        var controls = Controls.neutral;

        controls.mutator.alienize = true;

        break :backwards controls;
    },
    .breathy = breathy: {
        var controls = gentle;

        controls.aspiration.level_db = 9;
        controls.throat.breath_percent = 25;
        controls.throat.breath_cut_hundreds = 40;

        break :breathy controls;
    },
    .choir = choir: {
        var controls = Controls.neutral;

        controls.correction.enabled = true;
        controls.correction.retune_ms = 30;
        controls.correction.humanize_percent = 30;
        controls.harmony.mode = .fixed;
        controls.harmony.interval_1 = -12;
        controls.harmony.interval_2 = 12;
        controls.voices.level_1 = 30;
        controls.voices.level_2 = 20;
        controls.voices.pan_1 = -40;
        controls.voices.pan_2 = 40;
        controls.choir.singers = .thirty_two;
        controls.choir.lead = true;
        controls.choir.voice_1 = true;
        controls.choir.voice_2 = true;
        controls.choir.level_percent = 60;
        controls.choir.pitch_percent = 70;
        controls.choir.timing_percent = 70;
        controls.choir.vibrato_percent = 60;
        controls.choir.spread_percent = 70;

        break :choir controls;
    },
    .chords = chords: {
        var controls = Controls.neutral;

        controls.correction.enabled = true;
        controls.correction.key_detection = true;
        controls.correction.retune_ms = 10;
        controls.harmony.mode = .voicing;
        controls.harmony.degree = 1;
        controls.voices.level_1 = 35;
        controls.voices.level_2 = 35;
        controls.voices.level_3 = 35;
        controls.voices.level_4 = 35;
        controls.voices.pan_1 = -60;
        controls.voices.pan_2 = -20;
        controls.voices.pan_3 = 20;
        controls.voices.pan_4 = 60;
        controls.backing.glide_ms = 60;

        break :chords controls;
    },
    .deep_voice = deep_voice: {
        var controls = gentle;

        controls.correction.throat_percent = 115;
        controls.tuning.transpose_semitones = -12;

        break :deep_voice controls;
    },
    .double = double: {
        var controls = gentle;

        controls.lead.pan = -30;
        controls.double.level = 70;
        controls.double.pan = 30;
        controls.double.pitch_variation_percent = 60;
        controls.double.timing_variation_percent = 60;

        break :double controls;
    },
    .duet = duet: {
        var controls = gentle;

        controls.voices.level_1 = 70;
        controls.voices.pan_1 = 40;
        controls.character.throat_1 = 85;
        controls.lead.pan = -40;

        break :duet controls;
    },
    .hard_tune = snapped,
    .harmony = harmony: {
        var controls = Controls.neutral;

        controls.correction.enabled = true;
        controls.correction.key_detection = true;
        controls.correction.humanize_percent = 20;
        controls.harmony.interval_1 = 2;
        controls.harmony.interval_2 = -3;
        controls.voices.level_1 = 55;
        controls.voices.level_2 = 45;
        controls.voices.pan_1 = -50;
        controls.voices.pan_2 = 50;
        controls.backing.pitch_variation_percent = 40;
        controls.backing.timing_variation_percent = 40;

        break :harmony controls;
    },
    .natural = gentle,
    .none = Controls.neutral,
    .opera = opera: {
        var controls = Controls.neutral;

        controls.correction.enabled = true;
        controls.correction.retune_ms = 30;
        controls.correction.humanize_percent = 50;
        controls.vibrato.shape = .sine;
        controls.vibrato.rate_tenths = 60;
        controls.vibrato.pitch_cents = 60;
        controls.vibrato.amplitude_percent = 25;
        controls.vibrato.onset_delay_tens = 25;
        controls.vibrato.onset_rate_tens = 40;
        controls.vibrato.variation_percent = 30;

        break :opera controls;
    },
    .overdrive = overdrive: {
        var controls = gentle;

        controls.rack.effect_1 = .tube;
        controls.pads.x_1 = 40;
        controls.pads.y_1 = 60;

        break :overdrive controls;
    },
    .pop_star = pop_star: {
        var controls = snapped;

        controls.harmony.mode = .fixed;
        controls.harmony.interval_1 = -12;
        controls.voices.level_1 = 35;
        controls.double.level = 50;
        controls.double.pitch_variation_percent = 40;
        controls.double.timing_variation_percent = 40;

        break :pop_star controls;
    },
    .scale_run = scale_run: {
        var controls = snapped;

        controls.correction.scale = .major;
        controls.motion.pattern = .run;
        controls.motion.tempo_bpm = 125;
        controls.motion.division = .sixteenth;

        break :scale_run controls;
    },
    .synth_chord = synth_chord: {
        var controls = snapped;

        controls.tuning.removed = chord_tones_removed;
        controls.vocoder.model = .wide_twenty_four;
        controls.vocoder.level_percent = 100;
        controls.synth.notes = .chord;

        break :synth_chord controls;
    },
    .vocoder = vocoder: {
        var controls = snapped;

        controls.vocoder.model = .wide_twenty_four;
        controls.vocoder.level_percent = 100;

        break :vocoder controls;
    },
});

comptime {
    @setEvalBranchQuota(2_000_000);

    const setup = setup_of(&Controls.neutral);

    assert(preset_controls.get(.none) == Controls.neutral);
    assert(@popCount(chord_tones_removed) == scale.pitch_classes - 3);

    for (std.enums.values(Preset)) |preset| {
        const controls = preset_controls.get(preset);

        assert(controls.valid());
        assert(std.meta.eql(setup_of(&controls), setup));
        assert(controls.active() == (preset != .none));

        for (std.enums.values(Preset)) |other| {
            if (other != preset) assert(preset_controls.get(other) != controls);
        }
    }
}

const testing = std.testing;

test "every control reads back what was set, and a value out of range is not valid" {
    var prng = std.Random.DefaultPrng.init(0xab);
    const random = prng.random();

    for (0..500) |_| {
        var controls = Controls.neutral;

        for (std.enums.values(Control)) |control| {
            const range = range_of(control);
            const value = random.intRangeAtMost(i32, range.minimum, range.maximum);

            controls.set(control, value);

            try testing.expectEqual(value, controls.get(control));
        }

        try testing.expect(controls.valid());
    }

    var broken = Controls.neutral;

    broken.correction.retune_ms = 401;

    try testing.expect(!broken.valid());

    broken = Controls.neutral;
    broken.correction.throat_percent = 49;

    try testing.expect(!broken.valid());

    broken = Controls.neutral;
    broken.vibrato.rate_tenths = 0;

    try testing.expect(!broken.valid());

    broken = Controls.neutral;
    broken.harmony.register = 6;

    try testing.expect(!broken.valid());

    broken = Controls.neutral;
    broken.mutator.mutation = 25;

    try testing.expect(!broken.valid());

    broken = Controls.neutral;
    broken.synth.octave_1 = -3;

    try testing.expect(!broken.valid());
}

test "each preset is found again from its own controls and keeps the input setup" {
    const setup: Setup = .{ .input = .low_male, .low_latency = true, .tracking_percent = 70 };

    for (std.enums.values(Preset)) |preset| {
        const controls = controls_of(preset, setup);

        try testing.expect(controls.valid());
        try testing.expectEqual(setup, setup_of(&controls));
        try testing.expectEqual(@as(?Preset, preset), preset_of(&controls));
        try testing.expectEqual(preset != .none, controls.active());
    }

    var custom = controls_of(.choir, setup);

    custom.choir.level_percent += 5;

    try testing.expectEqual(@as(?Preset, null), preset_of(&custom));
    try testing.expectEqual(@as(?Preset, .none), preset_of(&Controls.neutral));
}

test "a whole note fills a bar of four beats, and dotted and triplet notes scale the plain one" {
    try testing.expectApproxEqAbs(@as(f32, 2000), Division.whole.duration_ms(120), 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 120), Division.sixteenth.duration_ms(125), 1e-3);

    const plain = [_]Division{ .quarter, .eighth, .sixteenth, .thirty_second };

    const dotted = [_]Division{
        .quarter_dotted,
        .eighth_dotted,
        .sixteenth_dotted,
        .thirty_second_dotted,
    };

    const triplet = [_]Division{
        .quarter_triplet,
        .eighth_triplet,
        .sixteenth_triplet,
        .thirty_second_triplet,
    };

    for (plain, dotted, triplet, 0..) |note, longer, shorter, index| {
        const length = note.duration_ms(90);
        const halvings: f32 = @floatFromInt(index);
        const quarter_ms: f32 = Division.quarter.duration_ms(90);
        const expected = quarter_ms / std.math.exp2(halvings);

        try testing.expectApproxEqRel(expected, length, 1e-6);
        try testing.expectApproxEqRel(1.5 * length, longer.duration_ms(90), 1e-6);
        try testing.expectApproxEqRel(2.0 / 3.0 * length, shorter.duration_ms(90), 1e-6);
    }

    const half = Division.half.duration_ms(60);

    try testing.expectApproxEqRel(1.5 * half, Division.half_dotted.duration_ms(60), 1e-6);
}

test "the singer counts double from two to thirty-two" {
    var expected: u32 = 2;

    for (std.enums.values(Singers)) |singers| {
        try testing.expectEqual(expected, singers.count());

        expected *= 2;
    }

    try testing.expectEqual(@as(u32, 64), expected);
}
