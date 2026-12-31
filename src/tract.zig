const std = @import("std");

const assert = std.debug.assert;

const Tract = @This();

analysis_state: [order]f32,
bandwidth_hz: f32,
breath_sections: [breath_sections_count]Section,
emphasis_input: f32,
emphasis_output: f32,
envelope_power: f32,
glottis_input: f32,
glottis_output: f32,
history: [window_samples]f32,
noise_state: u32,
plan: Plan,
running: bool,
synthesis_state: [order]f32,

pub const Glottis = enum(u2) {
    soft,
    medium,
    loud,
    intense,
};

pub const Settings = struct {
    breath: f32,
    breath_cut_hz: f32,
    contour: [points_count]f32,
    glottis: Glottis,
    glottis_source: Glottis,
    positions: [points_count - 1]f32,
    pulse: f32,
    width: f32,

    pub const neutral: Settings = .{
        .breath = 0,
        .breath_cut_hz = 2000,
        .contour = @splat(1),
        .glottis = .medium,
        .glottis_source = .medium,
        .positions = .{ 0.25, 0.5, 0.75, 0.95 },
        .pulse = pulse_default,
        .width = 1,
    };

    pub fn active(settings: *const Settings) bool {
        assert(settings.valid());
        assert(settings.positions[0] > 0);

        if (settings.breath > 0) return true;
        if (settings.glottis != settings.glottis_source) return true;
        if (settings.pulse != pulse_default) return true;
        if (settings.width != 1) return true;

        for (settings.contour) |factor| {
            if (factor != 1) return true;
        }

        return false;
    }

    pub fn valid(settings: *const Settings) bool {
        assert(unit_range.minimum < unit_range.maximum);
        assert(factor_range.minimum < factor_range.maximum);

        if (!unit_range.holds(settings.breath)) return false;
        if (!breath_cut_range.holds(settings.breath_cut_hz)) return false;
        if (!unit_range.holds(settings.pulse)) return false;
        if (!factor_range.holds(settings.width)) return false;

        for (settings.contour) |factor| {
            if (!factor_range.holds(factor)) return false;
        }

        var previous: f32 = 0;

        for (settings.positions) |position| {
            if (!(position > previous)) return false;

            previous = position;
        }

        return previous < 1;
    }
};

const Block = struct {
    inputs: []const f32,
    outputs: []f32,
    tunings: []const f32,
};

const Line = struct {
    delta: f32,
    start: f32,

    fn at(line: Line, share: f32) f32 {
        assert(std.math.isFinite(line.start));
        assert(std.math.isFinite(line.delta));
        assert(share > 0);
        assert(share <= 1);

        return line.start + line.delta * share;
    }
};

const Pair = struct {
    analysis: *const [order]f32,
    synthesis: *const [order]f32,
};

const Plan = struct {
    analysis: [order]f32,
    breath: f32,
    depth: f32,
    gain: f32,
    shelf: Shelf,
    synthesis: [order]f32,
    tuning: f32,
};

const Ramp = struct {
    delta: @Vector(order, f32),
    start: @Vector(order, f32),

    fn at(ramp: *const Ramp, share: f32) [order]f32 {
        assert(share > 0);
        assert(share <= 1);

        const scale: @Vector(order, f32) = @splat(share);

        return ramp.start + ramp.delta * scale;
    }
};

const Ramps = struct {
    analysis: Ramp,
    breath: Line,
    gain: Line,
    synthesis: Ramp,
    tilt_gain: Line,
    tilt_pole: Line,
    tilt_zero: Line,
    tuning: Line,
};

const Range = struct {
    maximum: f32,
    minimum: f32,

    fn holds(range: Range, value: f32) bool {
        assert(range.minimum < range.maximum);
        assert(std.math.isFinite(range.maximum));

        if (!(value >= range.minimum)) return false;
        return value <= range.maximum;
    }
};

const Section = struct {
    band: f32,
    low: f32,
};

const Shelf = struct {
    gain: f32,
    pole: f32,
    zero: f32,
};

const Transition = struct {
    end: *const Plan,
    start: *const Plan,
};

pub const breath_cut_hz_max: f32 = 10000;
pub const breath_cut_hz_min: f32 = 500;
pub const factor_max: f32 = 1.5;
pub const factor_min: f32 = 0.5;
pub const frame_samples: u32 = 480;
pub const period_max: f32 = 1300;
pub const period_min: f32 = 20;
pub const points_count: u32 = 5;
pub const sample_rate: u32 = 48000;
const areas_count: u32 = order + 1;
const breath_sections_count: u32 = 6;
const correlation_floor: f64 = 1e-9;
const depth_step: f32 = 1.0 / 3.0;
const emphasis: f32 = 0.97;
const envelope_ms: f32 = 1;
const gain_max: f32 = 16;
const gain_min: f32 = 1.0 / 16.0;
const lag_bandwidth_hz_max: f32 = 400;
const lag_bandwidth_hz_min: f32 = 40;
const lag_bandwidth_hz_default: f32 = 120;
const lag_bandwidth_share: f32 = 0.45;
const lanes_count: u32 = 8;
const noise_seed: u32 = 0x2545f491;
const order: u32 = 48;
const pivot_hz: f32 = 1000;
const pulse_default: f32 = 0.5;
const pulse_shape_max: f32 = 2.7;
const pulse_shape_min: f32 = 0.3;
const reflection_max: f64 = 0.9999;
const tilt_reference_hz: f32 = 200;
const whitening: f64 = 1.0001;
const width_taper_start: f64 = 0.5;
const width_taper_span: f64 = 1 - width_taper_start;
const window_fall: u32 = 240;
const window_rise: u32 = 1200;
const window_samples: u32 = window_rise + window_fall;
const breath_cut_range: Range = .{ .maximum = breath_cut_hz_max, .minimum = breath_cut_hz_min };
const breath_dampings: [breath_sections_count]f32 = breath_dampings_of();
const section_idle: u32 = 1 << 31;
const chunk_count: u32 = @divExact(frame_samples, lanes_count);
const envelope_rate: f32 = 1 - @exp(-1000 / (envelope_ms * @as(f32, sample_rate)));
const factor_range: Range = .{ .maximum = factor_max, .minimum = factor_min };
const unit_range: Range = .{ .maximum = 1, .minimum = 0 };
const window: [window_samples]f64 = window_of();

const section_dampings: [lanes_count]f32 = dampings: {
    var result: [lanes_count]f32 = @splat(1);

    for (breath_dampings, 0..) |damping, index| result[index] = damping;

    break :dampings result;
};

const section_delays: [lanes_count]u32 = delays: {
    var result: [lanes_count]u32 = @splat(section_idle);

    for (0..breath_sections_count) |index| result[index] = index;

    break :delays result;
};

const shares = shares: {
    const count: f32 = @floatFromInt(frame_samples);
    var result: [frame_samples]f32 = undefined;

    for (&result, 1..) |*share, position| share.* = @as(f32, @floatFromInt(position)) / count;

    break :shares result;
};

const pulse_shape_by_glottis = std.EnumArray(Glottis, f32).init(.{
    .soft = 2,
    .medium = 1.2,
    .loud = 0.8,
    .intense = 0.45,
});

comptime {
    assert(window_samples > frame_samples + order);
    assert(breath_sections_count < lanes_count);
    assert(section_idle > frame_samples + breath_sections_count);
    assert(window_samples % lanes_count == 0);
    assert(window_rise > window_fall);
    assert(lag_bandwidth_hz_min < lag_bandwidth_hz_default);
    assert(lag_bandwidth_hz_default < lag_bandwidth_hz_max);
    assert(reflection_max < 1);
    assert(envelope_rate > 0);
    assert(envelope_rate < 1);
    assert(gain_min < 1);
    assert(gain_max > 1);
    assert(pulse_default > 0);
    assert(pulse_default < 1);
    assert(breath_cut_hz_max < @as(f32, @floatFromInt(sample_rate)) / 4);
    assert(tilt_hz_of(pulse_shape_min) < @as(f32, @floatFromInt(sample_rate)) / 4);

    for (std.enums.values(Glottis)) |glottis| {
        assert(pulse_shape_by_glottis.get(glottis) >= pulse_shape_min);
        assert(pulse_shape_by_glottis.get(glottis) <= pulse_shape_max);
    }
}

pub fn init(tract: *Tract) void {
    const silence: [order]f32 = @splat(0);

    tract.plan = plan_of(&Settings.neutral, &silence, 0);
    tract.analysis_state = @splat(0);
    tract.bandwidth_hz = lag_bandwidth_hz_default;
    tract.breath_sections = @splat(.{ .band = 0, .low = 0 });
    tract.emphasis_input = 0;
    tract.emphasis_output = 0;
    tract.envelope_power = 0;
    tract.glottis_input = 0;
    tract.glottis_output = 0;
    tract.history = @splat(0);
    tract.noise_state = noise_seed;
    tract.running = false;
    tract.synthesis_state = @splat(0);

    assert(tract.plan.gain == 1);
    assert(tract.plan.depth == 0);
}

pub fn process(
    tract: *Tract,
    settings: *const Settings,
    period: f32,
    frame: *[frame_samples]f32,
) void {
    assert(settings.valid());
    assert(period >= 0);
    assert(period <= period_max);

    if (period > 0) {
        assert(period >= period_min);

        tract.bandwidth_hz = bandwidth_of(period);
    }

    const engaged = period > 0 and settings.active();

    tract.shape(settings, engaged, frame);

    for (frame) |sample| assert(std.math.isFinite(sample));
}

fn shape(
    tract: *Tract,
    settings: *const Settings,
    engaged: bool,
    frame: *[frame_samples]f32,
) void {
    assert(tract.plan.depth >= 0);
    assert(tract.plan.depth <= 1);

    tract.history_push(frame);

    const idle = !tract.running;
    const bypass = idle and !engaged;

    if (bypass) return;

    const analysis = analysis_of(&tract.history, tract.bandwidth_hz);

    if (idle) tract.start(settings, &analysis);

    tract.render(settings, &analysis, engaged, frame);
}

fn history_push(tract: *Tract, frame: *const [frame_samples]f32) void {
    const kept = window_samples - frame_samples;

    assert(kept >= frame_samples);
    assert(std.math.isFinite(frame[frame_samples - 1]));

    std.mem.copyForwards(f32, tract.history[0..kept], tract.history[frame_samples..]);
    @memcpy(tract.history[kept..], frame);

    assert(tract.history[window_samples - 1] == frame[frame_samples - 1]);
}

fn analysis_of(history: *const [window_samples]f32, bandwidth_hz: f32) [order]f32 {
    assert(std.math.isFinite(history[0]));
    assert(std.math.isFinite(history[window_samples - 1]));
    assert(bandwidth_hz >= lag_bandwidth_hz_min);
    assert(bandwidth_hz <= lag_bandwidth_hz_max);

    var weighted: [window_samples]f64 = undefined;
    var previous: f32 = history[0];

    for (&weighted, history, window) |*value, sample, weight| {
        value.* = weight * (sample - emphasis * previous);
        previous = sample;
    }

    const lag_window = lag_window_of(bandwidth_hz);
    const correlation = correlation_of(&weighted, &lag_window);
    const result = levinson_of(&correlation);

    for (result) |reflection| assert(@abs(reflection) < 1);

    return result;
}

fn bandwidth_of(period: f32) f32 {
    assert(period >= period_min);
    assert(period <= period_max);

    const rate: f32 = @floatFromInt(sample_rate);
    const bandwidth_hz = lag_bandwidth_share * rate / period;
    const result = std.math.clamp(bandwidth_hz, lag_bandwidth_hz_min, lag_bandwidth_hz_max);

    assert(result >= lag_bandwidth_hz_min);
    assert(result <= lag_bandwidth_hz_max);

    return result;
}

fn correlation_of(
    weighted: *const [window_samples]f64,
    lag_window: *const [order + 1]f64,
) [order + 1]f64 {
    const Lanes = @Vector(lanes_count, f64);

    assert(lag_window[0] == 1);
    assert(lag_window[order] > 0);

    var result: [order + 1]f64 = undefined;

    for (&result, lag_window, 0..) |*value, lag_weight, lag| {
        const length = window_samples - lag;
        var lanes: Lanes = @splat(0);
        var index: usize = 0;

        while (index + lanes_count <= length) : (index += lanes_count) {
            const later: Lanes = weighted[lag + index ..][0..lanes_count].*;
            const earlier: Lanes = weighted[index..][0..lanes_count].*;

            lanes += later * earlier;
        }

        var total = @reduce(.Add, lanes);

        while (index < length) : (index += 1) total += weighted[lag + index] * weighted[index];

        value.* = total * lag_weight;
    }

    result[0] = result[0] * whitening + correlation_floor;

    assert(result[0] > 0);
    assert(@abs(result[1]) < result[0]);

    return result;
}

fn levinson_of(correlation: *const [order + 1]f64) [order]f32 {
    assert(correlation[0] > 0);
    assert(std.math.isFinite(correlation[0]));

    var predictor: [order]f64 = @splat(0);
    var result: [order]f32 = undefined;
    var power: f64 = correlation[0];

    for (&result, 0..) |*reflection, stage| {
        var total: f64 = correlation[stage + 1];

        for (predictor[0..stage], 0..) |coefficient, index| {
            total += coefficient * correlation[stage - index];
        }

        const ratio: f64 = total / power;
        const value = std.math.clamp(-ratio, -reflection_max, reflection_max);

        predictor_extend(&predictor, stage, value);
        power *= 1 - value * value;
        reflection.* = @floatCast(value);
    }

    assert(power > 0);

    return result;
}

fn predictor_extend(predictor: *[order]f64, stage: usize, reflection: f64) void {
    assert(stage < order);
    assert(@abs(reflection) < 1);

    var index: usize = 0;

    while (2 * index < stage) : (index += 1) {
        const mirror = stage - 1 - index;
        const first = predictor[index];
        const second = predictor[mirror];

        predictor[index] = first + reflection * second;
        predictor[mirror] = second + reflection * first;
    }

    predictor[stage] = reflection;
}

fn start(tract: *Tract, settings: *const Settings, analysis: *const [order]f32) void {
    assert(!tract.running);
    assert(tract.plan.depth == 0);

    const first = window_samples - frame_samples - order;
    var previous = tract.history[first - 1];

    tract.analysis_state = @splat(0);

    for (tract.history[first .. window_samples - frame_samples]) |sample| {
        _ = analyze_sample(&tract.analysis_state, analysis, sample - emphasis * previous);
        previous = sample;
    }

    tract.breath_sections = @splat(.{ .band = 0, .low = 0 });
    tract.emphasis_input = previous;
    tract.emphasis_output = previous;
    tract.envelope_power = 0;
    tract.glottis_input = 0;
    tract.glottis_output = 0;
    tract.plan = plan_of(settings, analysis, 0);
    tract.running = true;
    tract.synthesis_state = tract.analysis_state;

    assert(tract.plan.breath == 0);
    assert(tract.emphasis_output == tract.emphasis_input);
}

fn render(
    tract: *Tract,
    settings: *const Settings,
    analysis: *const [order]f32,
    engaged: bool,
    frame: *[frame_samples]f32,
) void {
    assert(tract.running);
    assert(tract.plan.depth >= 0);

    const settled = tract.plan.depth == 0;
    const release = settled and !engaged;
    const next = plan_of(settings, analysis, depth_next(tract.plan.depth, engaged));
    const ramps = ramps_of(.{ .end = &next, .start = &tract.plan });
    var residuals: [frame_samples]f32 = undefined;
    var excitations: [frame_samples]f32 = undefined;

    tract.residuals_fill(&ramps.analysis, frame, &residuals);
    tract.excitations_fill(&ramps, &residuals, &excitations);

    for (frame, excitations, 0..) |*sample, excitation, index| {
        const position: u32 = @intCast(index);
        const output = tract.step(&ramps.synthesis, position, excitation);
        const share = share_of(position);

        sample.* = if (release) output * (1 - share) + sample.* * share else output;
    }

    tract.plan = next;
    tract.running = !release;

    assert(tract.plan.depth <= 1);
}

fn depth_next(depth: f32, engaged: bool) f32 {
    assert(depth >= 0);
    assert(depth <= 1);

    const result = if (engaged) @min(1, depth + depth_step) else @max(0, depth - depth_step);

    assert(result >= 0);
    assert(result <= 1);

    return result;
}

fn ramps_of(transition: Transition) Ramps {
    const start_plan = transition.start;
    const end_plan = transition.end;

    assert(start_plan.depth >= 0);
    assert(end_plan.depth >= 0);

    const analysis_start: @Vector(order, f32) = start_plan.analysis;
    const analysis_end: @Vector(order, f32) = end_plan.analysis;
    const synthesis_start: @Vector(order, f32) = start_plan.synthesis;
    const synthesis_end: @Vector(order, f32) = end_plan.synthesis;
    const shelf_start = start_plan.shelf;
    const shelf_end = end_plan.shelf;

    return .{
        .analysis = .{ .delta = analysis_end - analysis_start, .start = analysis_start },
        .breath = .{ .delta = end_plan.breath - start_plan.breath, .start = start_plan.breath },
        .gain = .{ .delta = end_plan.gain - start_plan.gain, .start = start_plan.gain },
        .synthesis = .{ .delta = synthesis_end - synthesis_start, .start = synthesis_start },
        .tilt_gain = .{ .delta = shelf_end.gain - shelf_start.gain, .start = shelf_start.gain },
        .tilt_pole = .{ .delta = shelf_end.pole - shelf_start.pole, .start = shelf_start.pole },
        .tilt_zero = .{ .delta = shelf_end.zero - shelf_start.zero, .start = shelf_start.zero },
        .tuning = .{ .delta = end_plan.tuning - start_plan.tuning, .start = start_plan.tuning },
    };
}

fn share_of(index: u32) f32 {
    assert(index < frame_samples);

    const result = shares[index];

    assert(result > 0);
    assert(result <= 1);

    return result;
}

fn residuals_fill(
    tract: *Tract,
    ramp: *const Ramp,
    frame: *const [frame_samples]f32,
    residuals: *[frame_samples]f32,
) void {
    assert(std.math.isFinite(tract.emphasis_input));
    assert(std.math.isFinite(frame[frame_samples - 1]));

    var previous = tract.emphasis_input;

    for (residuals, frame) |*residual, sample| {
        residual.* = sample - emphasis * previous;
        previous = sample;
    }

    tract.emphasis_input = previous;
    analyze_frame(&tract.analysis_state, ramp, residuals);

    assert(tract.emphasis_input == frame[frame_samples - 1]);
}

fn analyze_frame(state: *[order]f32, ramp: *const Ramp, samples: *[frame_samples]f32) void {
    const Lanes = @Vector(lanes_count, f32);
    const reflections_delta: [order]f32 = ramp.delta;
    const reflections_start: [order]f32 = ramp.start;
    var backward: [2][frame_samples + 1]f32 = undefined;

    assert(@abs(reflections_start[0]) < 1);
    assert(@abs(reflections_start[0] + reflections_delta[0]) < 1);

    backward[0][1..].* = samples.*;

    for (state, reflections_delta, reflections_start, 0..) |*slot, delta, origin, stage| {
        const source = &backward[stage % 2];
        const target = &backward[(stage + 1) % 2];
        const reflection_delta: Lanes = @splat(delta);
        const reflection_start: Lanes = @splat(origin);

        source[0] = slot.*;
        slot.* = source[frame_samples];

        for (0..chunk_count) |chunk| {
            const first = chunk * lanes_count;
            const share: Lanes = shares[first..][0..lanes_count].*;
            const reflection = reflection_start + reflection_delta * share;
            const previous: Lanes = source[first..][0..lanes_count].*;
            const forward: Lanes = samples[first..][0..lanes_count].*;

            target[1 + first ..][0..lanes_count].* = reflection * forward + previous;
            samples[first..][0..lanes_count].* = forward + reflection * previous;
        }
    }

    for (samples) |sample| assert(std.math.isFinite(sample));
}

fn excitations_fill(
    tract: *Tract,
    ramps: *const Ramps,
    residuals: *const [frame_samples]f32,
    excitations: *[frame_samples]f32,
) void {
    assert(tract.envelope_power >= 0);
    assert(std.math.isFinite(residuals[0]));

    tract.breaths_fill(ramps, residuals, excitations);

    for (excitations, residuals, 0..) |*excitation, residual, index| {
        const share = share_of(@intCast(index));

        const shelf: Shelf = .{
            .gain = ramps.tilt_gain.at(share),
            .pole = ramps.tilt_pole.at(share),
            .zero = ramps.tilt_zero.at(share),
        };

        const shaped = tract.glottis_sample(shelf, residual);

        excitation.* = (shaped + excitation.*) * ramps.gain.at(share);
    }

    for (excitations) |excitation| assert(std.math.isFinite(excitation));
}

fn breaths_fill(
    tract: *Tract,
    ramps: *const Ramps,
    residuals: *const [frame_samples]f32,
    breaths: *[frame_samples]f32,
) void {
    assert(tract.envelope_power >= 0);
    assert(tract.noise_state != 0);

    var amplitudes: [frame_samples]f32 = undefined;
    var inputs: [frame_samples]f32 = undefined;
    var places: [frame_samples]u32 = undefined;
    var tunings: [frame_samples]f32 = undefined;
    var count: u32 = 0;

    for (residuals, 0..) |residual, index| {
        const share = share_of(@intCast(index));
        const amplitude = ramps.breath.at(share);
        const scale = @sqrt(3 * tract.envelope_power);

        tract.envelope_power += (residual * residual - tract.envelope_power) * envelope_rate;

        if (amplitude != 0) {
            amplitudes[count] = amplitude;
            inputs[count] = tract.noise_next() * scale;
            places[count] = @intCast(index);
            tunings[count] = ramps.tuning.at(share);
            count += 1;
        }
    }

    @memset(breaths, 0);

    if (count == 0) return;

    var outputs: [frame_samples]f32 = undefined;

    sections_run(&tract.breath_sections, &.{
        .inputs = inputs[0..count],
        .outputs = outputs[0..count],
        .tunings = tunings[0..count],
    });

    for (amplitudes[0..count], outputs[0..count], places[0..count]) |amplitude, output, place| {
        breaths[place] = amplitude * output;
    }
}

fn sections_run(sections: *[breath_sections_count]Section, block: *const Block) void {
    assert(block.inputs.len > 0);

    const Lanes = @Vector(lanes_count, f32);
    const Places = @Vector(lanes_count, u32);
    const count: u32 = @intCast(block.inputs.len);
    const dampings: Lanes = section_dampings;
    const delays: Places = section_delays;
    const last = breath_sections_count - 1;
    const one: Lanes = @splat(1);
    const shift = [lanes_count]i32{ -1, 0, 1, 2, 3, 4, 5, 6 };
    const two: Lanes = @splat(2);
    var bands: [lanes_count]f32 = @splat(0);
    var lows: [lanes_count]f32 = @splat(0);

    assert(count <= frame_samples);
    assert(block.tunings.len == count);
    assert(block.outputs.len == count);

    const bands_used = bands[0..breath_sections_count];
    const lows_used = lows[0..breath_sections_count];

    for (sections, bands_used, lows_used) |section, *band_lane, *low_lane| {
        band_lane.* = section.band;
        low_lane.* = section.low;
    }

    var band: Lanes = bands;
    var carried: Lanes = @splat(0);
    var low: Lanes = lows;
    var tuning: Lanes = @splat(1);

    for (0..count + last) |step_index| {
        const fresh = step_index < count;
        const offsets = @as(Places, @splat(@intCast(step_index))) -% delays;
        const active = offsets < @as(Places, @splat(count));
        const input_fresh: Lanes = @splat(if (fresh) block.inputs[step_index] else 0);
        const tuning_fresh: Lanes = @splat(if (fresh) block.tunings[step_index] else 1);
        const input = @shuffle(f32, carried, input_fresh, shift);

        tuning = @shuffle(f32, tuning, tuning_fresh, shift);

        const first = @as(Lanes, @splat(1.0)) / (one + tuning * (tuning + dampings));
        const second = tuning * first;
        const third = tuning * second;
        const difference = input - low;
        const band_half = first * band + second * difference;
        const low_half = low + second * band + third * difference;

        carried = input - dampings * band_half - low_half;
        band = @select(f32, active, two * band_half - band, band);
        low = @select(f32, active, two * low_half - low, low);

        if (step_index >= last) block.outputs[step_index - last] = carried[last];
    }

    bands = band;
    lows = low;

    for (sections, bands_used, lows_used) |*section, band_lane, low_lane| {
        section.band = band_lane;
        section.low = low_lane;
    }

    for (block.outputs) |output| assert(std.math.isFinite(output));
}

fn step(tract: *Tract, ramp: *const Ramp, index: u32, excitation: f32) f32 {
    assert(index < frame_samples);
    assert(std.math.isFinite(excitation));

    const reflections = ramp.at(share_of(index));
    const synthesized = synthesize_sample(&tract.synthesis_state, &reflections, excitation);
    const output = synthesized + emphasis * tract.emphasis_output;

    tract.emphasis_output = output;

    assert(std.math.isFinite(output));

    return output;
}

fn analyze_sample(state: *[order]f32, reflections: *const [order]f32, input: f32) f32 {
    assert(std.math.isFinite(input));
    assert(@abs(reflections[0]) < 1);

    var forward = input;
    var backward = input;

    for (state, reflections) |*slot, reflection| {
        const previous = slot.*;

        slot.* = backward;
        backward = reflection * forward + previous;
        forward += reflection * previous;
    }

    assert(std.math.isFinite(forward));

    return forward;
}

fn glottis_sample(tract: *Tract, shelf: Shelf, residual: f32) f32 {
    assert(shelf.pole >= 0);
    assert(shelf.pole < 1);
    assert(std.math.isFinite(residual));

    const kept = residual - shelf.zero * tract.glottis_input;
    const output = shelf.gain * kept + shelf.pole * tract.glottis_output;

    tract.glottis_input = residual;
    tract.glottis_output = output;

    assert(std.math.isFinite(output));

    return output;
}

fn noise_next(tract: *Tract) f32 {
    assert(tract.noise_state != 0);

    var state = tract.noise_state;

    state ^= state << 13;
    state ^= state >> 17;
    state ^= state << 5;
    tract.noise_state = state;

    const unit: f32 = @floatFromInt(state >> 8);
    const result = unit / @as(f32, 1 << 24) * 2 - 1;

    assert(@abs(result) <= 1);

    return result;
}

fn synthesize_sample(state: *[order]f32, reflections: *const [order]f32, input: f32) f32 {
    assert(std.math.isFinite(input));
    assert(@abs(reflections[order - 1]) < 1);

    var forward = input - reflections[order - 1] * state[order - 1];
    var stage: usize = order - 1;

    while (stage > 0) {
        stage -= 1;
        forward -= reflections[stage] * state[stage];
        state[stage + 1] = state[stage] + reflections[stage] * forward;
    }

    state[0] = forward;

    assert(std.math.isFinite(forward));

    return forward;
}

fn plan_of(settings: *const Settings, analysis: *const [order]f32, depth: f32) Plan {
    assert(depth >= 0);
    assert(depth <= 1);

    const offsets = offsets_of(settings, depth);
    var area_logs = area_logs_of(analysis);

    for (&area_logs, offsets) |*area_log, offset| area_log.* += offset;

    const synthesis = reflections_of(&area_logs);

    return .{
        .analysis = analysis.*,
        .breath = depth * @sqrt(settings.breath),
        .depth = depth,
        .gain = gain_of(.{ .analysis = analysis, .synthesis = &synthesis }),
        .shelf = shelf_of(settings, depth),
        .synthesis = synthesis,
        .tuning = tuning_of(settings.breath_cut_hz),
    };
}

fn offsets_of(settings: *const Settings, depth: f32) [areas_count]f64 {
    assert(depth >= 0);
    assert(depth <= 1);

    const length: f64 = @floatFromInt(order);
    const width_log: f64 = @log(@as(f64, settings.width));
    var result: [areas_count]f64 = undefined;

    for (&result, 0..) |*offset, index| {
        const position = 1 - @as(f64, @floatFromInt(index)) / length;
        const contour_log = contour_log_at(settings, position);
        const throat_log = width_log * width_weight_of(position);

        offset.* = depth * (contour_log + throat_log);
    }

    return result;
}

fn contour_log_at(settings: *const Settings, position: f64) f64 {
    assert(position >= 0);
    assert(position <= 1);

    var point: usize = 0;

    for (settings.positions) |place| {
        if (position < place) break;

        point += 1;
    }

    const last = points_count - 1;
    const here: f64 = @log(@as(f64, settings.contour[point]));

    assert(std.math.isFinite(here));

    if (point == last) return here;

    const begin: f64 = if (point == 0) 0 else settings.positions[point - 1];
    const end: f64 = settings.positions[point];
    const there: f64 = @log(@as(f64, settings.contour[point + 1]));
    const covered: f64 = position - begin;
    const span: f64 = end - begin;
    const share: f64 = covered / span;

    assert(end > begin);

    const result = std.math.lerp(here, there, share);

    assert(std.math.isFinite(result));

    return result;
}

fn width_weight_of(position: f64) f64 {
    assert(position >= 0);
    assert(position <= 1);

    const remaining: f64 = 1 - position;
    const scaled: f64 = remaining / width_taper_span;
    const result = std.math.clamp(scaled, 0, 1);

    assert(result >= 0);
    assert(result <= 1);

    return result;
}

fn area_logs_of(reflections: *const [order]f32) [areas_count]f64 {
    assert(@abs(reflections[0]) < 1);
    assert(@abs(reflections[order - 1]) < 1);

    var result: [areas_count]f64 = @splat(0);

    for (reflections, 0..) |reflection, index| {
        const value: f64 = reflection;

        assert(@abs(value) < 1);

        result[index + 1] = result[index] - 2 * std.math.atanh(value);
    }

    assert(result[0] == 0);
    assert(std.math.isFinite(result[order]));

    return result;
}

fn reflections_of(area_logs: *const [areas_count]f64) [order]f32 {
    assert(area_logs.len == areas_count);
    assert(std.math.isFinite(area_logs[order]));

    var result: [order]f32 = undefined;

    for (&result, 0..) |*reflection, index| {
        const half: f64 = (area_logs[index] - area_logs[index + 1]) / 2.0;
        const value = std.math.clamp(std.math.tanh(half), -reflection_max, reflection_max);

        reflection.* = @floatCast(value);
    }

    return result;
}

fn gain_of(pair: Pair) f32 {
    assert(@abs(pair.analysis[0]) < 1);
    assert(@abs(pair.synthesis[0]) < 1);

    var total: f64 = 0;

    for (pair.analysis, pair.synthesis) |before, after| {
        const before_wide: f64 = before;
        const after_wide: f64 = after;

        total += @log(1 - after_wide * after_wide) - @log(1 - before_wide * before_wide);
    }

    const result: f32 = @floatCast(std.math.clamp(@exp(total / 2), gain_min, gain_max));

    assert(result >= gain_min);
    assert(result <= gain_max);

    return result;
}

fn shelf_of(settings: *const Settings, depth: f32) Shelf {
    assert(depth >= 0);
    assert(depth <= 1);

    const source_hz: f32 = tilt_hz_of(pulse_shape_by_glottis.get(settings.glottis_source));
    const model_hz: f32 = tilt_hz_of(pulse_shape_model_of(settings));
    const tilt_ratio: f32 = model_hz / source_hz;
    const tilt_hz = source_hz * std.math.pow(f32, tilt_ratio, depth);
    const zero = pole_of(source_hz);
    const pole = pole_of(tilt_hz);
    const omega: f32 = std.math.tau * pivot_hz / @as(f32, @floatFromInt(sample_rate));
    const cosine = @cos(omega);
    const numerator: f32 = 1 - 2 * zero * cosine + zero * zero;
    const denominator: f32 = 1 - 2 * pole * cosine + pole * pole;
    const gain: f32 = @sqrt(denominator / numerator);

    assert(gain > 0);
    assert(pole < 1);

    return .{ .gain = gain, .pole = pole, .zero = zero };
}

fn pulse_shape_model_of(settings: *const Settings) f32 {
    assert(settings.pulse >= 0);
    assert(settings.pulse <= 1);

    const stretch = @exp2(2 * (settings.pulse - pulse_default));
    const stretched = pulse_shape_by_glottis.get(settings.glottis) * stretch;
    const result = std.math.clamp(stretched, pulse_shape_min, pulse_shape_max);

    assert(result >= pulse_shape_min);
    assert(result <= pulse_shape_max);

    return result;
}

fn tilt_hz_of(pulse_shape: f32) f32 {
    assert(pulse_shape >= pulse_shape_min);
    assert(pulse_shape <= pulse_shape_max);

    const return_quotient: f32 = (4.8 * pulse_shape - 1) / 100.0;
    const return_radians: f32 = std.math.tau * return_quotient;
    const result: f32 = tilt_reference_hz / return_radians;

    assert(result > 0);

    return result;
}

fn pole_of(frequency_hz: f32) f32 {
    assert(frequency_hz > 0);
    assert(frequency_hz < @as(f32, @floatFromInt(sample_rate)) / 2);

    const result = @exp(-std.math.tau * frequency_hz / @as(f32, @floatFromInt(sample_rate)));

    assert(result > 0);
    assert(result < 1);

    return result;
}

fn tuning_of(cut_hz: f32) f32 {
    assert(cut_hz >= breath_cut_hz_min);
    assert(cut_hz <= breath_cut_hz_max);

    const result = @tan(std.math.pi * cut_hz / @as(f32, @floatFromInt(sample_rate)));

    assert(result > 0);

    return result;
}

fn lag_window_of(bandwidth_hz: f32) [order + 1]f64 {
    assert(bandwidth_hz >= lag_bandwidth_hz_min);
    assert(bandwidth_hz <= lag_bandwidth_hz_max);

    const scale = std.math.tau * @as(f64, bandwidth_hz) / @as(f64, @floatFromInt(sample_rate));
    var result: [order + 1]f64 = undefined;

    for (&result, 0..) |*weight, lag| {
        const spread = scale * @as(f64, @floatFromInt(lag));

        weight.* = @exp(-0.5 * spread * spread);
    }

    assert(result[0] == 1);
    assert(result[order] > 0);

    return result;
}

fn breath_dampings_of() [breath_sections_count]f32 {
    const poles_count: f32 = @floatFromInt(2 * breath_sections_count);
    var result: [breath_sections_count]f32 = undefined;

    for (&result, 0..) |*damping, index| {
        const angle = std.math.pi * @as(f32, @floatFromInt(2 * index + 1)) / (2 * poles_count);

        damping.* = 2 * @sin(angle);
    }

    assert(result[0] > 0);
    assert(result[breath_sections_count - 1] < 2);

    return result;
}

fn window_of() [window_samples]f64 {
    @setEvalBranchQuota(64 * window_samples);

    const rise: f64 = @floatFromInt(window_rise);
    const fall: f64 = @floatFromInt(window_fall);
    var result: [window_samples]f64 = undefined;

    for (&result, 0..) |*weight, index| {
        const position = @as(f64, @floatFromInt(index)) + 0.5;
        const rising = 0.5 - 0.5 * @cos(std.math.pi * position / rise);
        const falling = @cos(0.5 * std.math.pi * (position - rise) / fall);

        weight.* = if (index < window_rise) rising else falling;
    }

    assert(result[0] < 0.01);
    assert(result[window_rise] > 0.99);

    return result;
}

const testing = std.testing;
const Singer = @import("testing/singer.zig");

const Band = struct {
    high_hz: f32,
    low_hz: f32,
};

const Measurement = struct {
    input: Spectrum,
    output: Spectrum,
};

const Spectrum = [bins_count]f64;

const Voice = struct {
    frequency_hz: f32,
    vowel: Singer.Vowel,
};

const Windowing = enum {
    hann,
    rectangular,
};

const bins_count: u32 = @divExact(frame_samples, 2);
const measured_frames: u32 = 20;
const pitch_hz: f32 = 100;
const warm_frames: u32 = 20;
const run_frames: u32 = warm_frames + measured_frames;
const run_samples: u32 = run_frames * frame_samples;
const formant_first: Band = .{ .high_hz = 900, .low_hz = 450 };
const formant_second: Band = .{ .high_hz = 1600, .low_hz = 950 };

const voices = [_]Voice{
    .{ .frequency_hz = 80, .vowel = .close_front },
    .{ .frequency_hz = 330, .vowel = .open_central },
    .{ .frequency_hz = 1000, .vowel = .close_back },
};

fn sung(vowel: Singer.Vowel, frequency_hz: f32, output: []f32) void {
    assert(output.len > 0);
    assert(frequency_hz > 0);

    const phrase: Singer.Phrase = .{
        .frequency_end = frequency_hz,
        .frequency_start = frequency_hz,
        .vowel = vowel,
    };

    var singer: Singer = undefined;

    singer.init(0x51ed);
    singer.sing(&phrase, output);
}

fn shaped_all(tract: *Tract, settings: *const Settings, period: f32, samples: []f32) void {
    assert(samples.len % frame_samples == 0);
    assert(settings.valid());
    assert(period >= 0);
    assert(period <= period_max);

    var index: usize = 0;

    while (index < samples.len) : (index += frame_samples) {
        tract.process(settings, period, samples[index..][0..frame_samples]);
    }
}

fn period_of(frequency_hz: f32) f32 {
    assert(frequency_hz > 0);
    assert(frequency_hz < @as(f32, @floatFromInt(sample_rate)) / 2);

    return @as(f32, @floatFromInt(sample_rate)) / frequency_hz;
}

fn measure(vowel: Singer.Vowel, frequency_hz: f32, settings: *const Settings) !Measurement {
    comptime assert(@as(u32, @intFromFloat(pitch_hz)) * frame_samples == sample_rate);
    comptime assert(formant_first.high_hz < formant_second.low_hz);
    assert(settings.active());
    assert(frequency_hz > 0);

    const samples = try testing.allocator.alloc(f32, run_samples);
    defer testing.allocator.free(samples);

    const tract = try testing.allocator.create(Tract);
    defer testing.allocator.destroy(tract);

    sung(vowel, frequency_hz, samples);
    tract.init();

    const tail = samples[warm_frames * frame_samples ..];
    const input = spectrum_of(tail, .rectangular);

    shaped_all(tract, settings, period_of(frequency_hz), samples);

    return .{ .input = input, .output = spectrum_of(tail, .rectangular) };
}

fn spectrum_of(samples: []const f32, windowing: Windowing) Spectrum {
    assert(samples.len % frame_samples == 0);
    assert(samples.len > 0);

    var cosines: [frame_samples]f64 = undefined;
    var sines: [frame_samples]f64 = undefined;
    var weights: [frame_samples]f64 = undefined;

    for (&cosines, &sines, &weights, 0..) |*cosine, *sine, *weight, index| {
        const angle = std.math.tau * @as(f64, @floatFromInt(index)) / frame_samples;

        cosine.* = @cos(angle);
        sine.* = @sin(angle);

        weight.* = switch (windowing) {
            .hann => 0.5 - 0.5 * cosine.*,
            .rectangular => 1,
        };
    }

    var result: Spectrum = @splat(0);
    var offset: usize = 0;

    while (offset < samples.len) : (offset += frame_samples) {
        const frame = samples[offset..][0..frame_samples];

        for (&result, 0..) |*power, bin| {
            var real: f64 = 0;
            var imaginary: f64 = 0;

            for (frame, weights, 0..) |sample, weight, index| {
                const phase = (bin * index) % frame_samples;
                const value = sample * weight;

                real += value * cosines[phase];
                imaginary += value * sines[phase];
            }

            power.* += real * real + imaginary * imaginary;
        }
    }

    return result;
}

fn peak_hz_of(spectrum: *const Spectrum, band: Band) !f32 {
    assert(band.low_hz > pitch_hz);
    assert(band.high_hz > band.low_hz);

    const first: u32 = @intFromFloat(@ceil(band.low_hz / pitch_hz));
    const last: u32 = @intFromFloat(@floor(band.high_hz / pitch_hz));
    var best = first;

    for (first..last + 1) |bin| {
        if (spectrum[bin] > spectrum[best]) best = @intCast(bin);
    }

    try testing.expect(spectrum[best - 1] < spectrum[best]);
    try testing.expect(spectrum[best + 1] < spectrum[best]);

    const below = 10 * std.math.log10(spectrum[best - 1]);
    const middle = 10 * std.math.log10(spectrum[best]);
    const above = 10 * std.math.log10(spectrum[best + 1]);
    const slope: f64 = below - above;
    const curvature: f64 = below - 2 * middle + above;
    const offset: f64 = 0.5 * (slope / curvature);

    assert(@abs(offset) <= 0.5);

    return @floatCast((@as(f64, @floatFromInt(best)) + offset) * pitch_hz);
}

fn centroid_hz_of(spectrum: *const Spectrum) f32 {
    var weighted: f64 = 0;
    var total: f64 = 0;

    for (spectrum, 0..) |power, bin| {
        weighted += power * @as(f64, @floatFromInt(bin)) * pitch_hz;
        total += power;
    }

    assert(total > 0);
    assert(weighted >= 0);

    return @floatCast(weighted / total);
}

fn power_of(spectrum: *const Spectrum, band: Band) f64 {
    assert(band.low_hz >= 0);
    assert(band.high_hz > band.low_hz);

    var result: f64 = 0;

    for (spectrum, 0..) |power, bin| {
        const frequency_hz = @as(f32, @floatFromInt(bin)) * pitch_hz;

        if (frequency_hz < band.low_hz) continue;
        if (frequency_hz >= band.high_hz) continue;

        result += power;
    }

    assert(result >= 0);

    return result;
}

fn level_db_of(measurement: *const Measurement) f64 {
    const everything: Band = .{ .high_hz = 24000, .low_hz = 0 };
    const input: f64 = power_of(&measurement.input, everything);
    const output: f64 = power_of(&measurement.output, everything);

    assert(input > 0);
    assert(output > 0);

    const ratio: f64 = output / input;
    const result: f64 = 10 * std.math.log10(ratio);

    assert(std.math.isFinite(result));

    return result;
}

fn brightness_change_db_of(measurement: *const Measurement) f64 {
    const before: f64 = brightness_of(&measurement.input);
    const after: f64 = brightness_of(&measurement.output);

    assert(before > 0);
    assert(after > 0);

    const ratio: f64 = after / before;
    const result: f64 = 10 * std.math.log10(ratio);

    assert(std.math.isFinite(result));

    return result;
}

fn brightness_of(spectrum: *const Spectrum) f64 {
    const high: f64 = power_of(spectrum, .{ .high_hz = 24000, .low_hz = 3000 });
    const low: f64 = power_of(spectrum, .{ .high_hz = 1000, .low_hz = 0 });

    assert(low > 0);
    assert(high > 0);

    const result: f64 = high / low;

    assert(result > 0);

    return result;
}

fn change_db_at(measurement: *const Measurement, bin: usize) f64 {
    assert(bin > 0);
    assert(bin < bins_count);

    const input: f64 = measurement.input[bin];
    const output: f64 = measurement.output[bin];

    assert(input > 0);

    const ratio: f64 = output / input;
    const result: f64 = 10 * std.math.log10(ratio);

    assert(std.math.isFinite(result));

    return result;
}

fn step_max_of(differences: []const f32) f32 {
    assert(differences.len > 1);
    assert(std.math.isFinite(differences[0]));

    var result: f32 = 0;

    for (differences[1..], differences[0 .. differences.len - 1]) |difference, previous| {
        result = @max(result, @abs(difference - previous));
    }

    assert(std.math.isFinite(result));

    return result;
}

fn checked_peak_of(tract: *Tract, settings: *const Settings, period: f32, samples: []f32) !f32 {
    assert(samples.len % frame_samples == 0);
    assert(settings.valid());
    assert(period >= 0);
    assert(period <= period_max);

    var input_peak: f32 = 0;
    var output_peak: f32 = 0;
    var index: usize = 0;

    tract.init();

    while (index < samples.len) : (index += frame_samples) {
        const frame = samples[index..][0..frame_samples];
        const voiced = @divExact(index, frame_samples) % 12 < 8;

        for (frame) |sample| input_peak = @max(input_peak, @abs(sample));

        tract.process(settings, if (voiced) period else 0, frame);

        for (tract.plan.synthesis, tract.plan.analysis) |synthesis, analysis| {
            try testing.expect(@abs(synthesis) < 1);
            try testing.expect(@abs(analysis) < 1);
        }

        for (frame) |sample| output_peak = @max(output_peak, @abs(sample));
    }

    assert(input_peak > 0);

    return output_peak / input_peak;
}

test "the area function returns the reflection coefficients it was built from" {
    var prng = std.Random.DefaultPrng.init(0x7ac7);
    const random = prng.random();

    for (0..64) |_| {
        var reflections: [order]f32 = undefined;

        for (&reflections) |*reflection| {
            const unit = random.float(f64) * 2 - 1;

            reflection.* = @floatCast(unit * reflection_max);
        }

        const area_logs = area_logs_of(&reflections);
        const returned = reflections_of(&area_logs);

        try testing.expectEqual(@as(f64, 0), area_logs[0]);

        for (reflections, returned, 0..) |reflection, back, index| {
            const lips_side: f64 = @exp(area_logs[index]);
            const glottis_side: f64 = @exp(area_logs[index + 1]);
            const difference: f64 = lips_side - glottis_side;
            const sum: f64 = lips_side + glottis_side;
            const junction: f64 = difference / sum;

            try testing.expectApproxEqAbs(reflection, back, 1e-6);
            try testing.expectApproxEqAbs(@as(f64, reflection), junction, 1e-6);
        }
    }
}

test "the vectorized autocorrelation matches a direct sum" {
    var prng = std.Random.DefaultPrng.init(0xc0de);
    const random = prng.random();
    var weighted: [window_samples]f64 = undefined;

    for (&weighted) |*value| value.* = random.float(f64) * 2 - 1;

    const lag_window = lag_window_of(lag_bandwidth_hz_default);
    const correlation = correlation_of(&weighted, &lag_window);
    const tolerance = 1e-12 * correlation[0];

    for (correlation, lag_window, 0..) |value, lag_weight, lag| {
        var total: f64 = 0;

        for (lag..window_samples) |index| total += weighted[index] * weighted[index - lag];

        const scaled = total * lag_weight;
        const expected = if (lag == 0) scaled * whitening + correlation_floor else scaled;

        try testing.expectApproxEqAbs(expected, value, tolerance);
    }
}

test "levinson recovers a first order autoregressive model" {
    const coefficient: f64 = 0.8;
    var correlation: [order + 1]f64 = undefined;

    for (&correlation, 0..) |*value, lag| {
        value.* = 3 * std.math.pow(f64, coefficient, @floatFromInt(lag));
    }

    const reflections = levinson_of(&correlation);
    const first: f32 = @floatCast(-coefficient);

    try testing.expectApproxEqAbs(first, reflections[0], 1e-6);

    for (reflections[1..]) |reflection| {
        try testing.expectApproxEqAbs(@as(f32, 0), reflection, 1e-6);
    }
}

test "the synthesis lattice raises white noise power by its reflections and analysis inverts it" {
    const samples_count: u32 = 1 << 18;
    const settle_samples: u32 = 1 << 12;
    var prng = std.Random.DefaultPrng.init(0x1a77);
    const random = prng.random();
    var reflections: [order]f32 = undefined;

    for (&reflections) |*reflection| reflection.* = 0.3 * (random.float(f32) * 2 - 1);

    var product: f64 = 1;
    var synthesis_state: [order]f32 = @splat(0);
    var analysis_state: [order]f32 = @splat(0);
    var input_power: f64 = 0;
    var output_power: f64 = 0;
    var error_power: f64 = 0;

    for (reflections) |reflection| product *= 1 - @as(f64, reflection) * reflection;

    for (0..samples_count) |index| {
        const input = random.float(f32) * 2 - 1;
        const output = synthesize_sample(&synthesis_state, &reflections, input);
        const recovered = analyze_sample(&analysis_state, &reflections, output);

        if (index < settle_samples) continue;

        input_power += input * input;
        output_power += output * output;
        error_power += (recovered - input) * (recovered - input);
    }

    try testing.expectApproxEqRel(1 / product, output_power / input_power, 0.05);
    try testing.expect(error_power < 1e-8 * input_power);
}

test "the frame lattice leaves the residual and state that the sample lattice leaves" {
    var prng = std.Random.DefaultPrng.init(0x1a771ce);
    const random = prng.random();
    var reflections_start: [order]f32 = undefined;
    var reflections_end: [order]f32 = undefined;
    var frame_state: [order]f32 = undefined;
    var samples: [frame_samples]f32 = undefined;

    for (&reflections_start, &reflections_end, &frame_state) |*first, *last, *slot| {
        first.* = (random.float(f32) * 2 - 1) * 0.9;
        last.* = (random.float(f32) * 2 - 1) * 0.9;
        slot.* = random.float(f32) * 2 - 1;
    }

    const start_lanes: @Vector(order, f32) = reflections_start;
    const end_lanes: @Vector(order, f32) = reflections_end;
    const ramp: Ramp = .{ .delta = end_lanes - start_lanes, .start = start_lanes };
    var sample_state = frame_state;

    for (0..3) |_| {
        for (&samples) |*sample| sample.* = random.float(f32) * 2 - 1;

        var expected: [frame_samples]f32 = undefined;

        for (&expected, samples, 0..) |*residual, sample, index| {
            const reflections = ramp.at(share_of(@intCast(index)));

            residual.* = analyze_sample(&sample_state, &reflections, sample);
        }

        analyze_frame(&frame_state, &ramp, &samples);

        try testing.expectEqualSlices(f32, &expected, &samples);
        try testing.expectEqualSlices(f32, &sample_state, &frame_state);
    }

    try testing.expect(frame_state[order - 1] != 0);
}

test "the frame passes render what a sample by sample loop renders, through a release" {
    const tracts = try testing.allocator.alloc(Tract, 2);
    defer testing.allocator.free(tracts);

    var settings = Settings.neutral;

    settings.breath = 0.4;
    settings.width = 1.3;
    tracts[0].init();

    for (&tracts[0].history, 0..) |*sample, index| sample.* = vowel_at(@intCast(index));

    const analysis = analysis_of(&tracts[0].history, lag_bandwidth_hz_default);

    tracts[0].start(&settings, &analysis);
    tracts[1] = tracts[0];

    var frames_compared: u32 = 0;

    for (0..16) |frame_index| {
        const engaged = frame_index < 6;
        const time = window_samples + frame_index * frame_samples;
        var frame: [frame_samples]f32 = undefined;

        for (&frame, time..) |*sample, index| sample.* = vowel_at(@intCast(index));

        var expected = frame;

        tracts[0].render(&settings, &analysis, engaged, &frame);

        const reference: Reference = .{
            .analysis = &analysis,
            .engaged = engaged,
            .settings = &settings,
        };

        reference_render(&tracts[1], &reference, &expected);

        frames_compared += 1;

        try testing.expectEqualSlices(f32, &expected, &frame);
        try testing.expectEqualSlices(f32, &tracts[1].analysis_state, &tracts[0].analysis_state);
        try testing.expectEqualSlices(f32, &tracts[1].synthesis_state, &tracts[0].synthesis_state);
        try testing.expectEqual(tracts[1].breath_sections, tracts[0].breath_sections);
        try testing.expectEqual(tracts[1].envelope_power, tracts[0].envelope_power);
        try testing.expectEqual(tracts[1].noise_state, tracts[0].noise_state);
        try testing.expectEqual(tracts[1].running, tracts[0].running);

        if (!tracts[0].running) break;
    }

    try testing.expect(!tracts[0].running);
    try testing.expect(frames_compared > 8);
}

const Reference = struct {
    analysis: *const [order]f32,
    engaged: bool,
    settings: *const Settings,
};

fn reference_render(tract: *Tract, reference: *const Reference, frame: *[frame_samples]f32) void {
    const depth = depth_next(tract.plan.depth, reference.engaged);
    const release = tract.plan.depth == 0 and !reference.engaged;
    const next = plan_of(reference.settings, reference.analysis, depth);
    const ramps = ramps_of(.{ .end = &next, .start = &tract.plan });

    for (frame, 0..) |*sample, index| {
        const share = share_of(@intCast(index));
        const analysis = ramps.analysis.at(share);
        const synthesis = ramps.synthesis.at(share);
        const emphasized = sample.* - emphasis * tract.emphasis_input;
        const residual = analyze_sample(&tract.analysis_state, &analysis, emphasized);
        const amplitude = ramps.breath.at(share);
        var breath: f32 = 0;

        const shelf: Shelf = .{
            .gain = ramps.tilt_gain.at(share),
            .pole = ramps.tilt_pole.at(share),
            .zero = ramps.tilt_zero.at(share),
        };

        if (amplitude != 0) {
            const tuning = ramps.tuning.at(share);
            var value = tract.noise_next() * @sqrt(3 * tract.envelope_power);

            for (&tract.breath_sections, breath_dampings) |*section, damping| {
                value = section_high(section, .{ .damping = damping, .tuning = tuning }, value);
            }

            breath = amplitude * value;
        }

        const shaped = tract.glottis_sample(shelf, residual);
        const excitation = (shaped + breath) * ramps.gain.at(share);
        const synthesized = synthesize_sample(&tract.synthesis_state, &synthesis, excitation);
        const output = synthesized + emphasis * tract.emphasis_output;

        tract.emphasis_input = sample.*;
        tract.emphasis_output = output;
        tract.envelope_power += (residual * residual - tract.envelope_power) * envelope_rate;
        sample.* = if (release) output * (1 - share) + sample.* * share else output;
    }

    tract.plan = next;
    tract.running = !release;
}

fn vowel_at(index: u32) f32 {
    assert(index < 1 << 24);

    const time: f32 = @floatFromInt(index);
    const result = 0.4 * @sin(time * 0.031) + 0.2 * @sin(time * 0.113) + 0.05 * @sin(time * 0.71);

    assert(@abs(result) < 1);

    return result;
}

test "the vector cascade runs each section as the scalar cascade runs it, sample by sample" {
    var prng = std.Random.DefaultPrng.init(0xb4ea7);
    const random = prng.random();
    var vector_sections: [breath_sections_count]Section = undefined;
    var inputs: [frame_samples]f32 = undefined;
    var tunings: [frame_samples]f32 = undefined;
    var outputs: [frame_samples]f32 = undefined;

    for (&vector_sections) |*section| {
        section.* = .{ .band = random.float(f32) - 0.5, .low = random.float(f32) - 0.5 };
    }

    var scalar_sections = vector_sections;

    for ([_]u32{ frame_samples, 1, 5, 6, 7, 233 }) |count| {
        for (inputs[0..count], tunings[0..count]) |*input, *tuning| {
            input.* = random.float(f32) * 2 - 1;
            tuning.* = 0.05 + random.float(f32) * 2;
        }

        sections_run(&vector_sections, &.{
            .inputs = inputs[0..count],
            .outputs = outputs[0..count],
            .tunings = tunings[0..count],
        });

        for (inputs[0..count], tunings[0..count], outputs[0..count]) |input, tuning, output| {
            var value = input;

            for (&scalar_sections, breath_dampings) |*section, damping| {
                value = section_high(section, .{ .damping = damping, .tuning = tuning }, value);
            }

            try testing.expectEqual(value, output);
        }

        try testing.expectEqualSlices(
            u8,
            std.mem.asBytes(&scalar_sections),
            std.mem.asBytes(&vector_sections),
        );
    }
}

fn section_high(section: *Section, filter: Filter, input: f32) f32 {
    assert(filter.tuning > 0);
    assert(filter.damping > 0);
    assert(std.math.isFinite(input));

    const first: f32 = 1.0 / (1 + filter.tuning * (filter.tuning + filter.damping));
    const second = filter.tuning * first;
    const third = filter.tuning * second;
    const difference = input - section.low;
    const band = first * section.band + second * difference;
    const low = section.low + second * section.band + third * difference;

    section.band = 2 * band - section.band;
    section.low = 2 * low - section.low;

    const result = input - filter.damping * band - low;

    assert(std.math.isFinite(result));

    return result;
}

const Filter = struct {
    damping: f32,
    tuning: f32,
};

test "the breath high pass has the magnitude of a twelfth order Butterworth" {
    const cut_hz: f32 = 2000;
    const settle_samples: u32 = 4800;
    const measured_samples: u32 = 4800;
    const tuning = tuning_of(cut_hz);
    const rate: f64 = @floatFromInt(sample_rate);

    const tunings: [frame_samples]f32 = @splat(tuning);

    for ([_]f64{ 1000, 1500, 2000, 3000, 6000 }) |frequency_hz| {
        var filter_sections: [breath_sections_count]Section = @splat(.{ .band = 0, .low = 0 });
        var power: f64 = 0;
        var inputs: [frame_samples]f32 = undefined;
        var outputs: [frame_samples]f32 = undefined;

        for (0..@divExact(settle_samples + measured_samples, frame_samples)) |frame_index| {
            const first = frame_index * frame_samples;

            for (&inputs, first..) |*input, index| {
                const phase = std.math.tau * frequency_hz * @as(f64, @floatFromInt(index)) / rate;

                input.* = @floatCast(@sin(phase));
            }

            sections_run(&filter_sections, &.{
                .inputs = &inputs,
                .outputs = &outputs,
                .tunings = &tunings,
            });

            if (first < settle_samples) continue;

            for (outputs) |value| power += value * value;
        }

        const measured_db = 10 * std.math.log10(2 * power / measured_samples);
        const cut_tangent: f64 = @tan(std.math.pi * cut_hz / rate);
        const tangent: f64 = @tan(std.math.pi * frequency_hz / rate);
        const ratio: f64 = cut_tangent / tangent;
        const exponent: f64 = @floatFromInt(4 * breath_sections_count);
        const expected_db = -10 * std.math.log10(1 + std.math.pow(f64, ratio, exponent));

        try testing.expectApproxEqAbs(expected_db, measured_db, 0.02);
    }
}

test "the contour passes through each point and holds after the last" {
    var settings = Settings.neutral;

    settings.contour = .{ 0.5, 1.5, 0.7, 1.2, 0.9 };
    settings.positions = .{ 0.2, 0.4, 0.6, 0.8 };

    const glottis_log: f64 = @log(@as(f64, settings.contour[0]));
    const lips_log: f64 = @log(@as(f64, settings.contour[points_count - 1]));
    const throat_log: f64 = @log(@as(f64, settings.contour[1]));
    const mouth_log: f64 = @log(@as(f64, settings.contour[2]));

    const between = contour_log_at(&settings, 0.3);
    const midpoint_log: f64 = (throat_log + mouth_log) / 2.0;

    try testing.expectEqual(glottis_log, contour_log_at(&settings, 0));
    try testing.expectEqual(lips_log, contour_log_at(&settings, 1));
    try testing.expectApproxEqAbs(midpoint_log, between, 1e-6);

    for (settings.positions, settings.contour[1..]) |position, factor| {
        const factor_log: f64 = @log(@as(f64, factor));

        try testing.expectApproxEqAbs(factor_log, contour_log_at(&settings, position), 1e-12);
    }
}

test "forced processing at neutral settings reproduces the input within -40 dB" {
    const samples = try testing.allocator.alloc(f32, run_samples);
    defer testing.allocator.free(samples);

    const tract = try testing.allocator.create(Tract);
    defer testing.allocator.destroy(tract);

    const phrase: Singer.Phrase = .{
        .breath = 0.02,
        .frequency_end = 330,
        .frequency_start = 196,
        .vibrato_cents = 60,
    };

    var singer: Singer = undefined;

    singer.init(0x9e37);
    singer.sing(&phrase, samples);
    tract.init();

    var error_energy: f64 = 0;
    var signal_energy: f64 = 0;
    var index: usize = 0;

    while (index < samples.len) : (index += frame_samples) {
        const frame = samples[index..][0..frame_samples];
        const original = frame.*;

        tract.shape(&Settings.neutral, true, frame);

        if (index < 4 * frame_samples) continue;

        for (original, frame) |before, after| {
            error_energy += (after - before) * (after - before);
            signal_energy += before * before;
        }
    }

    const error_db = 10 * std.math.log10(error_energy / signal_energy);

    try testing.expect(tract.running);
    try testing.expect(tract.plan.depth == 1);
    try testing.expect(error_db < -40);
}

test "neutral settings pass every frame through bit identical" {
    const samples = try testing.allocator.alloc(f32, run_samples);
    defer testing.allocator.free(samples);

    const tract = try testing.allocator.create(Tract);
    defer testing.allocator.destroy(tract);

    sung(.open_central, pitch_hz, samples);
    tract.init();

    var index: usize = 0;

    while (index < samples.len) : (index += frame_samples) {
        const frame = samples[index..][0..frame_samples];
        const original = frame.*;
        const voiced = index % (3 * frame_samples) != 0;

        tract.process(&Settings.neutral, if (voiced) period_of(pitch_hz) else 0, frame);

        try testing.expectEqualSlices(f32, &original, frame);
    }

    try testing.expect(!tract.running);
}

test "the effect fades in and out without a click" {
    const onset_frame: u32 = 10;
    const release_frame: u32 = 30;
    const samples = try testing.allocator.alloc(f32, run_samples);
    defer testing.allocator.free(samples);

    const dry = try testing.allocator.alloc(f32, run_samples);
    defer testing.allocator.free(dry);

    const tract = try testing.allocator.create(Tract);
    defer testing.allocator.destroy(tract);

    var settings = Settings.neutral;

    settings.contour[points_count - 1] = 0.6;
    settings.glottis = .intense;
    settings.glottis_source = .soft;
    settings.width = 1.4;
    sung(.open_central, pitch_hz, samples);
    @memcpy(dry, samples);
    tract.init();

    for (0..run_frames) |frame_index| {
        const frame = samples[frame_index * frame_samples ..][0..frame_samples];
        const chosen = if (frame_index < release_frame) &settings else &Settings.neutral;

        const period = if (frame_index >= onset_frame) period_of(pitch_hz) else 0;

        tract.process(chosen, period, frame);
    }

    const onset = onset_frame * frame_samples;
    const steady = (onset_frame + 4) * frame_samples;
    const release = release_frame * frame_samples;
    const settled = (release_frame + 4) * frame_samples;

    try testing.expectEqualSlices(f32, dry[0..onset], samples[0..onset]);
    try testing.expectEqualSlices(f32, dry[settled..], samples[settled..]);

    for (samples, dry) |*sample, original| sample.* -= original;

    const onset_step = step_max_of(samples[onset - 1 .. steady]);
    const steady_step = step_max_of(samples[steady - 1 .. release]);
    const release_step = step_max_of(samples[release - 1 .. settled + 1]);

    try testing.expect(onset_step <= steady_step);
    try testing.expect(release_step <= steady_step);
    try testing.expect(!tract.running);
}

test "narrowing the lips lowers the first two formants and widening them raises the first" {
    var settings = Settings.neutral;

    settings.contour[points_count - 1] = factor_min;

    const narrowed = try measure(.open_central, pitch_hz, &settings);

    settings.contour[points_count - 1] = factor_max;

    const widened = try measure(.open_central, pitch_hz, &settings);
    const formant_first_input = try peak_hz_of(&narrowed.input, formant_first);
    const formant_second_input = try peak_hz_of(&narrowed.input, formant_second);
    const formant_first_narrowed = try peak_hz_of(&narrowed.output, formant_first);
    const formant_second_narrowed = try peak_hz_of(&narrowed.output, formant_second);
    const formant_first_widened = try peak_hz_of(&widened.output, formant_first);

    try testing.expect(formant_first_narrowed < formant_first_input * 0.97);
    try testing.expect(formant_second_narrowed < formant_second_input * 0.98);
    try testing.expect(formant_first_widened > formant_first_input * 1.03);
    try testing.expect(@abs(level_db_of(&narrowed)) < 1.5);
    try testing.expect(@abs(level_db_of(&widened)) < 1.5);
}

test "a wider tract lowers the formants and the spectral centroid" {
    var settings = Settings.neutral;

    settings.width = factor_max;

    const wide = try measure(.open_central, pitch_hz, &settings);

    settings.width = factor_min;

    const narrow = try measure(.open_central, pitch_hz, &settings);
    const centroid_before = centroid_hz_of(&wide.input);
    const centroid_wide = centroid_hz_of(&wide.output);
    const centroid_narrow = centroid_hz_of(&narrow.output);
    const formant_first_input = try peak_hz_of(&wide.input, formant_first);
    const formant_second_input = try peak_hz_of(&wide.input, formant_second);
    const formant_first_wide = try peak_hz_of(&wide.output, formant_first);
    const formant_second_wide = try peak_hz_of(&wide.output, formant_second);
    const formant_first_narrow = try peak_hz_of(&narrow.output, formant_first);

    try testing.expect(centroid_wide < centroid_before * 0.95);
    try testing.expect(centroid_narrow > centroid_before * 1.05);
    try testing.expect(formant_first_wide < formant_first_input);
    try testing.expect(formant_second_wide < formant_second_input);
    try testing.expect(formant_first_narrow > formant_first_input);
    try testing.expect(@abs(level_db_of(&wide)) < 1.5);
    try testing.expect(@abs(level_db_of(&narrow)) < 1.5);
}

test "an intense model over a soft source brightens the voice and the reverse darkens it" {
    var settings = Settings.neutral;

    settings.glottis = .intense;
    settings.glottis_source = .soft;

    const brighter = try measure(.open_central, pitch_hz, &settings);
    const shelf = shelf_of(&settings, 1);

    settings.glottis = .soft;
    settings.glottis_source = .intense;

    const darker = try measure(.open_central, pitch_hz, &settings);
    const rate: f64 = @floatFromInt(sample_rate);
    const zero: f64 = shelf.zero;
    const pole: f64 = shelf.pole;
    const gain: f64 = shelf.gain;
    var deviation_db: f64 = 0;

    for (1..80) |bin| {
        const cosine = @cos(std.math.tau * @as(f64, @floatFromInt(bin)) * pitch_hz / rate);
        const numerator: f64 = 1 - 2 * zero * cosine + zero * zero;
        const denominator: f64 = 1 - 2 * pole * cosine + pole * pole;
        const response: f64 = numerator / denominator;
        const expected_db: f64 = 10 * std.math.log10(gain * gain * response);
        const measured_db = change_db_at(&brighter, bin);

        deviation_db = @max(deviation_db, @abs(measured_db - expected_db));
    }

    const brighter_db = brightness_change_db_of(&brighter);
    const darker_db = brightness_change_db_of(&darker);

    try testing.expect(brighter_db > 6);
    try testing.expect(darker_db < -6);
    try testing.expect(deviation_db < 0.1);
}

test "breath adds noise above its cut in proportion to the mix and little an octave below" {
    const cut_hz: f32 = 3000;
    const drifting_pitch_hz: f32 = 110;
    const samples = try testing.allocator.alloc(f32, run_samples);
    defer testing.allocator.free(samples);

    const dry = try testing.allocator.alloc(f32, run_samples);
    defer testing.allocator.free(dry);

    const tract = try testing.allocator.create(Tract);
    defer testing.allocator.destroy(tract);

    const tail = warm_frames * frame_samples;
    const above: Band = .{ .high_hz = 24000, .low_hz = cut_hz };
    const below: Band = .{ .high_hz = cut_hz / 2, .low_hz = 0 };
    const mixes = [_]f32{ 1, 0.5 };
    var added: [mixes.len]f64 = undefined;
    var leaked: [mixes.len]f64 = undefined;
    var settings = Settings.neutral;

    sung(.open_central, drifting_pitch_hz, dry);
    settings.breath_cut_hz = cut_hz;

    for (mixes, &added, &leaked) |mix, *added_power, *leaked_power| {
        settings.breath = mix;
        @memcpy(samples, dry);
        tract.init();
        shaped_all(tract, &settings, period_of(drifting_pitch_hz), samples);

        for (samples, dry) |*sample, original| sample.* -= original;

        const noise = spectrum_of(samples[tail..], .hann);

        added_power.* = power_of(&noise, above);
        leaked_power.* = power_of(&noise, below);
    }

    const voice = spectrum_of(dry[tail..], .hann);
    const voice_above = power_of(&voice, above);

    try testing.expect(added[0] > 0.25 * voice_above);
    try testing.expect(added[0] < 4 * voice_above);
    try testing.expectApproxEqRel(0.5, added[1] / added[0], 0.01);
    try testing.expect(leaked[0] < 0.01 * added[0]);
}

test "a high pitch moves no harmonic by more than 6 dB at the extreme widths" {
    const high_pitch_hz: f32 = 600;
    const spacing: u32 = @intFromFloat(high_pitch_hz / pitch_hz);
    var settings = Settings.neutral;
    var change_db_max: f64 = 0;

    for ([_]f32{ factor_min, factor_max }) |width| {
        settings.width = width;

        const measurement = try measure(.open_central, high_pitch_hz, &settings);
        var bin = spacing;

        while (bin < 8 * spacing) : (bin += spacing) {
            change_db_max = @max(change_db_max, @abs(change_db_at(&measurement, bin)));
        }
    }

    try testing.expect(change_db_max < 6);
}

test "extreme settings keep every synthesis reflection coefficient inside (-1, 1)" {
    const samples = try testing.allocator.alloc(f32, run_samples);
    defer testing.allocator.free(samples);

    const tract = try testing.allocator.create(Tract);
    defer testing.allocator.destroy(tract);

    const extremes = [_]Settings{
        .{
            .breath = 1,
            .breath_cut_hz = breath_cut_hz_min,
            .contour = .{ factor_min, factor_max, factor_min, factor_max, factor_min },
            .glottis = .intense,
            .glottis_source = .soft,
            .positions = .{ 0.01, 0.02, 0.03, 0.04 },
            .pulse = 0,
            .width = factor_min,
        },
        .{
            .breath = 1,
            .breath_cut_hz = breath_cut_hz_max,
            .contour = .{ factor_max, factor_min, factor_max, factor_min, factor_max },
            .glottis = .soft,
            .glottis_source = .intense,
            .positions = .{ 0.96, 0.97, 0.98, 0.99 },
            .pulse = 1,
            .width = factor_max,
        },
        .{
            .breath = 0,
            .breath_cut_hz = breath_cut_hz_min,
            .contour = @splat(factor_min),
            .glottis = .intense,
            .glottis_source = .intense,
            .positions = Settings.neutral.positions,
            .pulse = 0,
            .width = factor_min,
        },
        .{
            .breath = 0.5,
            .breath_cut_hz = breath_cut_hz_max,
            .contour = @splat(factor_max),
            .glottis = .soft,
            .glottis_source = .soft,
            .positions = Settings.neutral.positions,
            .pulse = 1,
            .width = factor_max,
        },
    };

    var peak: f32 = 0;

    for (&extremes) |*settings| {
        for (voices) |voice| {
            const period = period_of(voice.frequency_hz);

            sung(voice.vowel, voice.frequency_hz, samples);
            peak = @max(peak, try checked_peak_of(tract, settings, period, samples));
        }

        var singer: Singer = undefined;

        singer.init(0xbad5eed);
        singer.noise(1, samples);
        peak = @max(peak, try checked_peak_of(tract, settings, period_of(pitch_hz), samples));
    }

    try testing.expect(peak < 64);
}
