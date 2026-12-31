const std = @import("std");

const assert = std.debug.assert;

pub const Key = enum(u4) {
    c_natural,
    c_sharp,
    d_natural,
    e_flat,
    e_natural,
    f_natural,
    f_sharp,
    g_natural,
    a_flat,
    a_natural,
    b_flat,
    b_natural,
};

pub const Scale = enum(u5) {
    chromatic,
    major,
    minor,
    harmonic_minor,
    melodic_minor,
    dorian,
    phrygian,
    lydian,
    mixolydian,
    locrian,
    major_pentatonic,
    minor_pentatonic,
    blues,
    whole_tone,
    diminished,
    phrygian_dominant,
    hungarian_minor,
    double_harmonic,
};

pub const Temperament = enum(u2) {
    equal,
    just,
    pythagorean,
    meantone,
};

pub const Chord = enum(u4) {
    major,
    minor,
    diminished,
    augmented,
    suspended_second,
    suspended_fourth,
    dominant_seventh,
    major_seventh,
    minor_seventh,
};

pub const Mask = u12;

pub const Tuning = struct {
    mask: Mask,
    offsets: [pitch_classes]f32,

    pub fn pitch_of(tuning: *const Tuning, note: i32) f32 {
        assert(note >= note_min);
        assert(note <= note_max);

        const result = @as(f32, @floatFromInt(note)) + tuning.offsets[class_of(note)];

        assert(@abs(result - @as(f32, @floatFromInt(note))) <= offset_max + 1e-4);

        return result;
    }

    pub fn allowed(tuning: *const Tuning, note: i32) bool {
        assert(note >= note_min);
        assert(note <= note_max);

        return contains(tuning.mask, note);
    }
};

pub const Selection = struct {
    hysteresis: f32,
    pitch: f32,
    previous: ?i32,
};

pub const pitch_classes: u32 = 12;
pub const note_max: i32 = 127;
pub const note_min: i32 = 0;
pub const offset_max: f32 = 2;
pub const steps_max: i32 = 24;
const search_radius: i32 = 7;
const cents_per_semitone: f64 = 100;
const semitones_per_cent: f64 = 0.01;
const fifth_just: f64 = 1200.0 * 0.5849625007211562;
const fifth_meantone: f64 = 1200.0 * 0.5804820237218405;

const scale_intervals = std.EnumArray(Scale, []const u4).init(.{
    .chromatic = &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 },
    .major = &.{ 0, 2, 4, 5, 7, 9, 11 },
    .minor = &.{ 0, 2, 3, 5, 7, 8, 10 },
    .harmonic_minor = &.{ 0, 2, 3, 5, 7, 8, 11 },
    .melodic_minor = &.{ 0, 2, 3, 5, 7, 9, 11 },
    .dorian = &.{ 0, 2, 3, 5, 7, 9, 10 },
    .phrygian = &.{ 0, 1, 3, 5, 7, 8, 10 },
    .lydian = &.{ 0, 2, 4, 6, 7, 9, 11 },
    .mixolydian = &.{ 0, 2, 4, 5, 7, 9, 10 },
    .locrian = &.{ 0, 1, 3, 5, 6, 8, 10 },
    .major_pentatonic = &.{ 0, 2, 4, 7, 9 },
    .minor_pentatonic = &.{ 0, 3, 5, 7, 10 },
    .blues = &.{ 0, 3, 5, 6, 7, 10 },
    .whole_tone = &.{ 0, 2, 4, 6, 8, 10 },
    .diminished = &.{ 0, 1, 3, 4, 6, 7, 9, 10 },
    .phrygian_dominant = &.{ 0, 1, 4, 5, 7, 8, 10 },
    .hungarian_minor = &.{ 0, 2, 3, 6, 7, 8, 11 },
    .double_harmonic = &.{ 0, 1, 4, 5, 7, 8, 11 },
});

const chord_intervals = std.EnumArray(Chord, []const u4).init(.{
    .major = &.{ 0, 4, 7 },
    .minor = &.{ 0, 3, 7 },
    .diminished = &.{ 0, 3, 6 },
    .augmented = &.{ 0, 4, 8 },
    .suspended_second = &.{ 0, 2, 7 },
    .suspended_fourth = &.{ 0, 5, 7 },
    .dominant_seventh = &.{ 0, 4, 7, 10 },
    .major_seventh = &.{ 0, 4, 7, 11 },
    .minor_seventh = &.{ 0, 3, 7, 10 },
});

const just_ratios = [pitch_classes][2]f64{
    .{ 1, 1 },
    .{ 16, 15 },
    .{ 9, 8 },
    .{ 6, 5 },
    .{ 5, 4 },
    .{ 4, 3 },
    .{ 45, 32 },
    .{ 3, 2 },
    .{ 8, 5 },
    .{ 5, 3 },
    .{ 9, 5 },
    .{ 15, 8 },
};

const pythagorean_fifths = [pitch_classes]i32{ 0, -5, 2, -3, 4, -1, 6, 1, -4, 3, -2, 5 };
const meantone_fifths = [pitch_classes]i32{ 0, 7, 2, -3, 4, -1, 6, 1, 8, 3, -2, 5 };

const temperament_offsets = offsets: {
    @setEvalBranchQuota(10_000);

    var result = std.EnumArray(Temperament, [pitch_classes]f32).initFill(@splat(0));

    for (0..pitch_classes) |interval| {
        const equal: f64 = cents_per_semitone * @as(f64, @floatFromInt(interval));
        const ratio = just_ratios[interval][0] / just_ratios[interval][1];
        const just = 1200.0 * @log2(ratio);
        const pythagorean = fifths_cents(pythagorean_fifths[interval], fifth_just);
        const meantone = fifths_cents(meantone_fifths[interval], fifth_meantone);

        const just_cents: f64 = just - equal;
        const pythagorean_cents: f64 = pythagorean - equal;
        const meantone_cents: f64 = meantone - equal;

        result.getPtr(.just)[interval] = @floatCast(just_cents * semitones_per_cent);
        result.getPtr(.pythagorean)[interval] = @floatCast(pythagorean_cents * semitones_per_cent);
        result.getPtr(.meantone)[interval] = @floatCast(meantone_cents * semitones_per_cent);
    }

    break :offsets result;
};

comptime {
    assert(@typeInfo(Key).@"enum".field_names.len == pitch_classes);
    assert(@bitSizeOf(Mask) == pitch_classes);
    assert(note_min < note_max);
    assert(@as(u32, @intCast(search_radius)) * 2 + 1 > pitch_classes);

    for (std.enums.values(Scale)) |scale| {
        const intervals = scale_intervals.get(scale);

        assert(intervals[0] == 0);

        for (intervals[1..], 1..) |interval, index| assert(interval > intervals[index - 1]);
    }

    for (std.enums.values(Chord)) |chord| assert(chord_intervals.get(chord)[0] == 0);
}

fn fifths_cents(fifths: i32, fifth: f64) f64 {
    assert(@abs(fifths) <= pitch_classes);
    assert(fifth > 680);
    assert(fifth < 720);

    const raw: f64 = @as(f64, @floatFromInt(fifths)) * fifth;
    const result = raw - 1200.0 * @floor(raw / 1200.0);

    assert(result >= 0);
    assert(result < 1200);

    return result;
}

pub fn class_of(note: i32) u4 {
    assert(note >= note_min);
    assert(note <= note_max);

    return @intCast(@mod(note, @as(i32, pitch_classes)));
}

pub fn contains(mask: Mask, note: i32) bool {
    assert(note >= note_min);
    assert(note <= note_max);

    const bit: Mask = @as(Mask, 1) << class_of(note);

    return mask & bit != 0;
}

pub fn mask_of(scale: Scale, key: Key) Mask {
    const result = rotated(scale_intervals.get(scale), key);

    assert(result & (@as(Mask, 1) << @backingInt(key)) != 0);
    assert(@popCount(result) == scale_intervals.get(scale).len);

    return result;
}

pub fn chord_mask_of(chord: Chord, root: Key) Mask {
    const result = rotated(chord_intervals.get(chord), root);

    assert(result & (@as(Mask, 1) << @backingInt(root)) != 0);
    assert(@popCount(result) == chord_intervals.get(chord).len);

    return result;
}

fn rotated(intervals: []const u4, key: Key) Mask {
    assert(intervals.len > 0);
    assert(intervals.len <= pitch_classes);

    var result: Mask = 0;

    for (intervals) |interval| {
        const class: u4 = @intCast((@as(u32, interval) + @backingInt(key)) % pitch_classes);

        result |= @as(Mask, 1) << class;
    }

    assert(@popCount(result) == intervals.len);

    return result;
}

pub fn offsets_of(temperament: Temperament, key: Key, detune_cents: i32) [pitch_classes]f32 {
    assert(@abs(detune_cents) <= 100);
    assert(@backingInt(key) < pitch_classes);

    const table = temperament_offsets.get(temperament);
    const detune: f32 = @as(f32, @floatFromInt(detune_cents)) / 100;
    var result: [pitch_classes]f32 = undefined;

    for (&result, 0..) |*offset, class| {
        const interval = (class + pitch_classes - @backingInt(key)) % pitch_classes;

        offset.* = table[interval] + detune;
    }

    for (result) |offset| assert(@abs(offset) <= offset_max);

    return result;
}

pub fn nearest(tuning: *const Tuning, selection: Selection) ?i32 {
    assert(selection.hysteresis >= 0);
    assert(std.math.isFinite(selection.pitch));

    if (tuning.mask == 0) return null;

    const low: f32 = @floatFromInt(note_min + search_radius);
    const high: f32 = @floatFromInt(note_max - search_radius);
    const pitch = std.math.clamp(selection.pitch, low, high);
    const center: i32 = @intFromFloat(@round(pitch));
    var best: i32 = center;
    var distance_best = std.math.inf(f32);
    var offset: i32 = -search_radius;

    while (offset <= search_radius) : (offset += 1) {
        const note = center + offset;

        if (!tuning.allowed(note)) continue;

        const distance = @abs(pitch - tuning.pitch_of(note));

        if (distance < distance_best) {
            distance_best = distance;
            best = note;
        }
    }

    assert(tuning.allowed(best));

    const previous = selection.previous orelse return best;

    if (previous < note_min) return best;
    if (previous > note_max) return best;
    if (!tuning.allowed(previous)) return best;

    const distance_previous = @abs(pitch - tuning.pitch_of(previous));

    if (distance_previous <= distance_best + selection.hysteresis) return previous;

    return best;
}

pub const Move = struct {
    note: i32,
    steps: i32,
};

pub fn step(mask: Mask, move: Move) i32 {
    assert(@abs(move.steps) <= steps_max);
    assert(move.note >= note_min);
    assert(move.note <= note_max);
    assert(@popCount(mask) <= pitch_classes);

    const note = move.note;
    const steps = move.steps;

    if (steps == 0) return note;
    if (mask == 0) return note;

    const direction: i32 = if (steps > 0) 1 else -1;
    const scan_max: u32 = @as(u32, @abs(steps)) * pitch_classes + pitch_classes;
    var remaining: u32 = @abs(steps);
    var current = note;
    var scanned: u32 = 0;

    while (remaining > 0) {
        assert(scanned < scan_max);

        const next = current + direction;

        if (next < note_min) return current;
        if (next > note_max) return current;

        current = next;
        scanned += 1;

        if (contains(mask, current)) remaining -= 1;
    }

    assert(contains(mask, current));

    return current;
}

const testing = std.testing;

test "a scale mask holds its intervals rotated to the key" {
    const c_major = mask_of(.major, .c_natural);
    const d_major = mask_of(.major, .d_natural);

    try testing.expectEqual(@as(Mask, 0b1010_1011_0101), c_major);
    try testing.expectEqual(std.math.rotl(Mask, c_major, 2), d_major);
    try testing.expectEqual(@as(Mask, 0xfff), mask_of(.chromatic, .f_sharp));
    try testing.expectEqual(@as(u32, 3), @popCount(chord_mask_of(.minor, .a_natural)));
    try testing.expect(contains(chord_mask_of(.minor, .a_natural), 60));
    try testing.expect(!contains(chord_mask_of(.minor, .a_natural), 61));
}

test "the temperaments land on their ratios relative to the key" {
    const just = offsets_of(.just, .c_natural, 0);
    const pythagorean = offsets_of(.pythagorean, .c_natural, 0);
    const meantone = offsets_of(.meantone, .c_natural, 0);

    try testing.expectApproxEqAbs(@as(f32, -0.13686), just[4], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 0.01955), just[7], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 0.07820), pythagorean[4], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, -0.03422), meantone[7], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, -0.13686), meantone[4], 1e-4);

    const just_d = offsets_of(.just, .d_natural, 0);
    const equal = offsets_of(.equal, .d_natural, 0);

    try testing.expectApproxEqAbs(just[4], just_d[6], 1e-6);

    for (equal) |offset| try testing.expectEqual(@as(f32, 0), offset);
    for (just, offsets_of(.just, .c_natural, 25)) |plain, raised| {
        try testing.expectApproxEqAbs(plain + 0.25, raised, 1e-6);
    }
}

test "the nearest note matches a search over every note, and hysteresis holds the previous one" {
    var prng = std.Random.DefaultPrng.init(0x5eed);
    const random = prng.random();

    for (0..2000) |_| {
        const key = random.enumValue(Key);

        const tuning: Tuning = .{
            .mask = mask_of(random.enumValue(Scale), key),
            .offsets = offsets_of(random.enumValue(Temperament), key, 0),
        };

        const pitch = 30 + 60 * random.float(f32);
        const found = nearest(&tuning, .{ .hysteresis = 0, .pitch = pitch, .previous = null }).?;
        var reference: i32 = 0;
        var reference_distance = std.math.inf(f32);
        var note: i32 = note_min;

        while (note <= note_max) : (note += 1) {
            if (!tuning.allowed(note)) continue;

            const distance = @abs(pitch - tuning.pitch_of(note));

            if (distance < reference_distance) {
                reference_distance = distance;
                reference = note;
            }
        }

        const distance = @abs(pitch - tuning.pitch_of(found));

        try testing.expectApproxEqAbs(reference_distance, distance, 1e-5);
    }

    const chromatic: Tuning = .{ .mask = 0xfff, .offsets = @splat(0) };
    const held: Selection = .{ .hysteresis = 0.12, .pitch = 64.55, .previous = 64 };
    const moved: Selection = .{ .hysteresis = 0.12, .pitch = 64.62, .previous = 64 };

    try testing.expectEqual(@as(?i32, 64), nearest(&chromatic, held));
    try testing.expectEqual(@as(?i32, 65), nearest(&chromatic, moved));
    try testing.expectEqual(@as(?i32, null), nearest(&.{ .mask = 0, .offsets = @splat(0) }, held));
}

test "stepping walks the allowed notes in either direction" {
    const c_major = mask_of(.major, .c_natural);
    const c_chord = chord_mask_of(.major, .c_natural);

    try testing.expectEqual(@as(i32, 67), step(c_major, .{ .note = 64, .steps = 2 }));
    try testing.expectEqual(@as(i32, 60), step(c_major, .{ .note = 64, .steps = -2 }));
    try testing.expectEqual(@as(i32, 76), step(c_major, .{ .note = 64, .steps = 7 }));
    try testing.expectEqual(@as(i32, 67), step(c_chord, .{ .note = 64, .steps = 1 }));
    try testing.expectEqual(@as(i32, 72), step(c_chord, .{ .note = 64, .steps = 2 }));
    try testing.expectEqual(@as(i32, 76), step(c_chord, .{ .note = 64, .steps = 3 }));
    try testing.expectEqual(@as(i32, 67), step(c_major, .{ .note = 66, .steps = 1 }));
    try testing.expectEqual(@as(i32, 65), step(c_major, .{ .note = 66, .steps = -1 }));
    try testing.expectEqual(@as(i32, 63), step(0xfff, .{ .note = 60, .steps = 3 }));
    try testing.expectEqual(@as(i32, 60), step(c_major, .{ .note = 60, .steps = 0 }));
    try testing.expectEqual(note_max, step(0xfff, .{ .note = 126, .steps = 5 }));
}
