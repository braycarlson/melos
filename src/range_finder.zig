const std = @import("std");

const Detector = @import("detector.zig");

const assert = std.debug.assert;

const RangeFinder = @This();

counts: [bins]u32,
observed: u32,

pub const Input = Detector.Input;

const Span = struct {
    high: f32,
    low: f32,
};

pub const margin_semitones: f32 = 3;
pub const observations_needed: u32 = 150;
const note_high: i32 = 100;
const note_low: i32 = 20;
const bins: u32 = note_high - note_low + 1;
const trim_percent: u32 = 2;
const reference_hz: f32 = 440;
const reference_note: f32 = 69;

const candidates = [_]Input{
    .soprano,
    .alto_tenor,
    .low_male,
    .instrument,
    .bass_instrument,
};

comptime {
    assert(note_low < note_high);
    assert(observations_needed * trim_percent >= 100);
    assert(candidates.len + 1 == std.enums.values(Input).len);

    for (candidates) |candidate| assert(candidate != .auto);
}

pub fn init(finder: *RangeFinder) void {
    assert(finder.counts.len == bins);
    assert(bins > 0);

    finder.counts = @splat(0);
    finder.observed = 0;
}

pub fn observe(finder: *RangeFinder, pitch: f32) void {
    assert(std.math.isFinite(pitch));
    assert(finder.observed <= std.math.maxInt(u32));

    const low: f32 = @floatFromInt(note_low);
    const high: f32 = @floatFromInt(note_high);
    const note: i32 = @intFromFloat(@round(std.math.clamp(pitch, low, high)));
    const bin: usize = @intCast(note - note_low);

    finder.counts[bin] +|= 1;
    finder.observed +|= 1;

    assert(finder.counts[bin] > 0);
}

pub fn found(finder: *const RangeFinder) ?Input {
    assert(finder.observed <= std.math.maxInt(u32));
    assert(finder.counts.len == bins);

    if (finder.observed < observations_needed) return null;

    const span = finder.span_of();

    for (candidates) |candidate| {
        if (covers(candidate, span)) return candidate;
    }

    return .auto;
}

fn span_of(finder: *const RangeFinder) Span {
    assert(finder.observed >= observations_needed);
    assert(trim_percent < 50);

    const trim = @divFloor(finder.observed * trim_percent, 100);
    var low: ?i32 = null;
    var high: ?i32 = null;
    var below: u32 = 0;
    var above: u32 = 0;

    for (0..bins) |offset| {
        const rising: usize = offset;
        const falling: usize = bins - 1 - offset;

        below += finder.counts[rising];
        above += finder.counts[falling];

        if (low == null) {
            if (below > trim) low = note_low + @as(i32, @intCast(rising));
        }

        if (high == null) {
            if (above > trim) high = note_low + @as(i32, @intCast(falling));
        }
    }

    const result: Span = .{
        .high = @floatFromInt(high.?),
        .low = @floatFromInt(low.?),
    };

    assert(result.low <= result.high);

    return result;
}

fn covers(input: Input, span: Span) bool {
    assert(input != .auto);
    assert(span.low <= span.high);

    const range = Detector.range_of(input);
    const lowest = pitch_of(range.frequency_min);
    const highest = pitch_of(range.frequency_max);

    if (span.low - margin_semitones < lowest) return false;

    return span.high + margin_semitones <= highest;
}

fn pitch_of(frequency: f32) f32 {
    assert(frequency > 0);
    assert(std.math.isFinite(frequency));

    const result = reference_note + 12 * std.math.log2(frequency / reference_hz);

    assert(std.math.isFinite(result));

    return result;
}

const testing = std.testing;

fn sung(notes: Span, count: u32) RangeFinder {
    assert(notes.low <= notes.high);
    assert(count > 0);

    var finder: RangeFinder = undefined;

    finder.init();

    for (0..count) |index| {
        const share = @as(f32, @floatFromInt(index)) / @as(f32, @floatFromInt(count - 1));

        finder.observe(std.math.lerp(notes.low, notes.high, share));
    }

    return finder;
}

test "the finder picks the input with the least lookahead that covers the sung notes" {
    const cases = [_]struct { notes: Span, input: Input }{
        .{ .notes = .{ .high = 79, .low = 60 }, .input = .soprano },
        .{ .notes = .{ .high = 64, .low = 45 }, .input = .alto_tenor },
        .{ .notes = .{ .high = 55, .low = 40 }, .input = .low_male },
        .{ .notes = .{ .high = 84, .low = 37 }, .input = .instrument },
        .{ .notes = .{ .high = 45, .low = 31 }, .input = .bass_instrument },
        .{ .notes = .{ .high = 90, .low = 31 }, .input = .auto },
    };

    for (cases) |case| {
        const finder = sung(case.notes, observations_needed);

        try testing.expectEqual(@as(?Input, case.input), finder.found());
    }
}

test "the finder waits for enough notes and ignores a few stray ones" {
    var finder = sung(.{ .high = 79, .low = 60 }, observations_needed - 1);

    try testing.expectEqual(@as(?Input, null), finder.found());

    finder.observe(30);
    finder.observe(30.2);

    try testing.expectEqual(@as(?Input, .soprano), finder.found());

    for (0..20) |_| finder.observe(30);

    try testing.expectEqual(@as(?Input, .auto), finder.found());
}
