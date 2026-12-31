const std = @import("std");

const scale = @import("scale.zig");

const assert = std.debug.assert;

const KeyFinder = @This();

found: Found,
frames: u32,
histogram: [scale.pitch_classes]f32,

pub const Found = struct {
    key: scale.Key,
    known: bool,
    minor: bool,

    pub const unknown: Found = .{ .key = .c_natural, .known = false, .minor = false };

    pub fn scale_of(found: Found) scale.Scale {
        assert(found.known);
        assert(@backingInt(found.key) < scale.pitch_classes);

        return if (found.minor) .minor else .major;
    }
};

const Candidate = struct {
    key: scale.Key,
    minor: bool,
    score: f32,
};

pub const decay_seconds: f32 = 30;
pub const frame_seconds: f32 = 0.01;
const evaluation_frames: u32 = 50;
const known_frames_min: u32 = 150;
const switch_margin: f32 = 0.04;
const tuning_tolerance: f32 = 0.35;

const major_profile = [scale.pitch_classes]f32{
    6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88,
};

const minor_profile = [scale.pitch_classes]f32{
    6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17,
};

comptime {
    assert(evaluation_frames < known_frames_min);
    assert(switch_margin > 0);
    assert(decay_seconds > 1);
}

pub fn init(finder: *KeyFinder) void {
    assert(major_profile.len == scale.pitch_classes);
    assert(minor_profile.len == scale.pitch_classes);

    finder.found = .unknown;
    finder.frames = 0;
    finder.histogram = @splat(0);
}

pub fn observe(finder: *KeyFinder, pitch: f32) void {
    assert(std.math.isFinite(pitch));
    assert(finder.frames <= std.math.maxInt(u32));

    const exponent: f32 = frame_seconds * (1.0 / decay_seconds);
    const decay = @exp(-exponent);

    for (&finder.histogram) |*bin| bin.* *= decay;

    finder.count(pitch);
    finder.frames +|= 1;

    if (finder.frames % evaluation_frames == 0) finder.evaluate();
}

fn count(finder: *KeyFinder, pitch: f32) void {
    assert(std.math.isFinite(pitch));
    assert(tuning_tolerance < 0.5);

    const nearest: f32 = @round(pitch);
    const deviation: f32 = @abs(pitch - nearest);

    if (deviation >= tuning_tolerance) return;
    if (nearest < 0) return;
    if (nearest > 127) return;

    const class = scale.class_of(@intFromFloat(nearest));
    const weight: f32 = 1 - deviation / tuning_tolerance;

    finder.histogram[class] += weight;

    assert(finder.histogram[class] > 0);
}

fn evaluate(finder: *KeyFinder) void {
    assert(finder.frames > 0);
    assert(finder.frames % evaluation_frames == 0);

    if (finder.frames < known_frames_min) return;

    var best: Candidate = .{ .key = .c_natural, .minor = false, .score = -2 };
    var score_current: f32 = -2;

    for (std.enums.values(scale.Key)) |key| {
        for ([_]bool{ false, true }) |minor| {
            const score = correlation_of(&finder.histogram, key, minor);

            if (score > best.score) best = .{ .key = key, .minor = minor, .score = score };

            const matches = finder.found.key == key and finder.found.minor == minor;

            const current = finder.found.known and matches;

            if (current) score_current = score;
        }
    }

    if (best.score <= 0) return;

    const unchanged = finder.found.known and finder.found.key == best.key;

    const same = unchanged and finder.found.minor == best.minor;
    const close = finder.found.known and best.score < score_current + switch_margin;

    if (same) return;
    if (close) return;

    finder.found = .{ .key = best.key, .known = true, .minor = best.minor };

    assert(finder.found.known);
}

fn correlation_of(histogram: *const [scale.pitch_classes]f32, key: scale.Key, minor: bool) f32 {
    assert(@backingInt(key) < scale.pitch_classes);
    assert(histogram.len == scale.pitch_classes);

    const profile = if (minor) &minor_profile else &major_profile;
    const classes: f32 = @floatFromInt(scale.pitch_classes);
    var histogram_mean: f32 = 0;
    var profile_mean: f32 = 0;

    for (histogram, profile) |value, weight| {
        histogram_mean += value / classes;
        profile_mean += weight / classes;
    }

    var product: f32 = 0;
    var histogram_spread: f32 = 0;
    var profile_spread: f32 = 0;

    for (0..scale.pitch_classes) |interval| {
        const class = (interval + @backingInt(key)) % scale.pitch_classes;
        const observed = histogram[class] - histogram_mean;
        const expected = profile[interval] - profile_mean;

        product += observed * expected;
        histogram_spread += observed * observed;
        profile_spread += expected * expected;
    }

    const denominator = @sqrt(histogram_spread * profile_spread);

    if (denominator <= 0) return 0;

    const result = product / denominator;

    assert(result >= -1.0001);
    assert(result <= 1.0001);

    return result;
}

const testing = std.testing;

fn sing_melody(finder: *KeyFinder, notes: []const f32, frames_each: u32) void {
    assert(notes.len > 0);
    assert(frames_each > 0);

    for (0..8) |_| {
        for (notes) |note| {
            for (0..frames_each) |_| finder.observe(note);
        }
    }
}

test "a melody in C major is found as C major" {
    var finder: KeyFinder = undefined;

    finder.init();
    sing_melody(&finder, &.{ 60, 64, 67, 65, 64, 62, 60, 67, 69, 67, 71, 72 }, 20);

    try testing.expect(finder.found.known);
    try testing.expectEqual(scale.Key.c_natural, finder.found.key);
    try testing.expect(!finder.found.minor);
    try testing.expectEqual(scale.Scale.major, finder.found.scale_of());
}

test "a melody in A minor with its raised seventh is found as A minor" {
    var finder: KeyFinder = undefined;

    finder.init();
    sing_melody(&finder, &.{ 57, 60, 64, 62, 60, 59, 57, 64, 65, 64, 68, 69 }, 20);

    try testing.expect(finder.found.known);
    try testing.expectEqual(scale.Key.a_natural, finder.found.key);
    try testing.expect(finder.found.minor);
}

test "the key is unknown until enough has been sung, and a new key takes over in time" {
    var finder: KeyFinder = undefined;

    finder.init();

    for (0..100) |_| finder.observe(62);

    try testing.expect(!finder.found.known);

    sing_melody(&finder, &.{ 62, 66, 69, 67, 66, 64, 62, 69, 71, 69, 73, 74 }, 20);

    try testing.expectEqual(scale.Key.d_natural, finder.found.key);

    for (0..6) |_| {
        sing_melody(&finder, &.{ 55, 59, 62, 60, 59, 57, 55, 62, 64, 62, 66, 67 }, 20);
    }

    try testing.expectEqual(scale.Key.g_natural, finder.found.key);
    try testing.expect(!finder.found.minor);
}

test "a note far between two semitones counts for nothing" {
    var finder: KeyFinder = undefined;

    finder.init();
    finder.observe(60.5);

    for (finder.histogram) |value| try testing.expectEqual(@as(f32, 0), value);

    finder.observe(60.1);

    try testing.expect(finder.histogram[0] > 0.7);
}
