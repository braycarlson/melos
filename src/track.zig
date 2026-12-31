const std = @import("std");

const assert = std.debug.assert;

const Track = @This();

count: u64,
entries: [capacity]Entry,

pub const Entry = struct {
    center: u64,
    formants: [voices_max]f32,
    frequencies: [voices_max]f32,
    gains: [voices_max]f32,
    period: f32,
    voiced: bool,

    pub const silent: Entry = .{
        .center = 0,
        .formants = @splat(1),
        .frequencies = @splat(0),
        .gains = .{ 1, 0, 0, 0, 0, 0 },
        .period = 0,
        .voiced = false,
    };
};

pub const Point = struct {
    formant: f32,
    frequency: f32,
    gain: f32,
    period: f32,
    voiced: bool,
};

const Span = struct {
    earlier: Point,
    later: Point,
};

const Pairing = struct {
    earlier: f32,
    later: f32,
    near: f32,
    share: f32,
};

pub const capacity: u32 = 64;
pub const voices_max: u32 = 6;
const mask: u64 = capacity - 1;

comptime {
    assert(std.math.isPowerOfTwo(capacity));
    assert(voices_max >= 2);
}

pub fn init(track: *Track, center: u64) void {
    assert(center > 0);
    assert(Entry.silent.gains[0] == 1);

    track.count = 0;
    track.entries = @splat(Entry.silent);

    var first = Entry.silent;

    first.center = center;
    track.push(&first);

    assert(track.count == 1);
}

pub fn push(track: *Track, entry: *const Entry) void {
    assert(entry.period >= 0);
    assert(!entry.voiced or entry.period > 0);

    if (track.count > 0) assert(entry.center > track.newest().center);

    for (entry.gains) |gain| assert(gain >= 0);
    for (entry.formants) |formant| assert(formant > 0);

    track.entries[track.count & mask] = entry.*;
    track.count += 1;
}

pub fn newest(track: *const Track) *const Entry {
    assert(track.count > 0);
    assert(track.count <= std.math.maxInt(u64) - 1);

    return &track.entries[(track.count - 1) & mask];
}

pub fn previous(track: *const Track) *const Entry {
    assert(track.count >= 2);
    assert(track.count <= std.math.maxInt(u64) - 1);

    return &track.entries[(track.count - 2) & mask];
}

pub fn point(track: *const Track, position: f64, voice: u32) Point {
    assert(voice < voices_max);
    assert(track.count > 0);
    assert(position >= 0);

    const oldest_index = track.count -| capacity;
    const last = track.newest();
    const center_last: f64 = @floatFromInt(last.center);

    if (position >= center_last) return point_of(last, voice);

    var index = track.count - 1;

    while (index > oldest_index) {
        const earlier = &track.entries[(index - 1) & mask];
        const center: f64 = @floatFromInt(earlier.center);

        if (center <= position) {
            const later = &track.entries[index & mask];
            const width: f64 = @floatFromInt(later.center - earlier.center);
            const offset: f64 = position - center;
            const share: f32 = @floatCast(offset / width);

            const span: Span = .{
                .earlier = point_of(earlier, voice),
                .later = point_of(later, voice),
            };

            return blend(&span, share);
        }

        index -= 1;
    }

    return point_of(&track.entries[oldest_index & mask], voice);
}

fn point_of(entry: *const Entry, voice: u32) Point {
    assert(voice < voices_max);
    assert(entry.formants[voice] > 0);

    return .{
        .formant = entry.formants[voice],
        .frequency = entry.frequencies[voice],
        .gain = entry.gains[voice],
        .period = entry.period,
        .voiced = entry.voiced,
    };
}

fn blend(span: *const Span, share: f32) Point {
    assert(share >= 0);
    assert(share <= 1);
    assert(span.earlier.formant > 0);
    assert(span.later.formant > 0);

    const earlier = span.earlier;
    const later = span.later;
    const near = if (share < 0.5) earlier else later;

    const frequency: Pairing = .{
        .earlier = earlier.frequency,
        .later = later.frequency,
        .near = near.frequency,
        .share = share,
    };

    const period: Pairing = .{
        .earlier = earlier.period,
        .later = later.period,
        .near = near.period,
        .share = share,
    };

    const result: Point = .{
        .formant = std.math.lerp(earlier.formant, later.formant, share),
        .frequency = paired(frequency),
        .gain = std.math.lerp(earlier.gain, later.gain, share),
        .period = paired(period),
        .voiced = near.voiced,
    };

    assert(result.formant > 0);
    assert(result.gain >= 0);

    return result;
}

fn paired(pairing: Pairing) f32 {
    assert(pairing.earlier >= 0);
    assert(pairing.later >= 0);
    assert(pairing.near >= 0);
    assert(pairing.share >= 0);

    if (pairing.earlier == 0) return pairing.near;
    if (pairing.later == 0) return pairing.near;

    const ratio: f32 = pairing.later / pairing.earlier;
    const result = pairing.earlier * std.math.pow(f32, ratio, pairing.share);

    assert(result > 0);

    return result;
}

const testing = std.testing;

test "a point between two entries blends them, and a point past either end takes that end" {
    const track = try testing.allocator.create(Track);
    defer testing.allocator.destroy(track);

    track.init(1000);

    var entry = Entry.silent;

    entry.center = 1480;
    entry.frequencies = .{ 200, 0, 0, 0, 0, 0 };
    entry.gains = .{ 1, 0.5, 0, 0, 0, 0 };
    entry.period = 240;
    entry.voiced = true;
    track.push(&entry);

    entry.center = 1960;
    entry.frequencies = .{ 400, 0, 0, 0, 0, 0 };
    entry.gains = .{ 1, 1, 0, 0, 0, 0 };
    track.push(&entry);

    const middle = track.point(1720, 0);
    const harmony = track.point(1720, 1);

    try testing.expectApproxEqAbs(@as(f32, 282.8427), middle.frequency, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 0.75), harmony.gain, 1e-6);
    try testing.expectEqual(@as(f32, 400), track.point(5000, 0).frequency);
    try testing.expectEqual(@as(f32, 0), track.point(10, 0).frequency);
    try testing.expectEqual(@as(f32, 200), track.point(1300, 0).frequency);
    try testing.expect(!track.point(1100, 0).voiced);
    try testing.expect(track.point(1300, 0).voiced);
}

test "the ring keeps the newest entries once it wraps" {
    const track = try testing.allocator.create(Track);
    defer testing.allocator.destroy(track);

    track.init(480);

    var entry = Entry.silent;

    for (2..200) |index| {
        entry.center = 480 * index;
        entry.period = @floatFromInt(index);
        entry.voiced = true;
        track.push(&entry);
    }

    const oldest_center: f64 = @floatFromInt(480 * (200 - capacity));

    try testing.expectEqual(@as(f32, 199), track.point(1e9, 0).period);
    try testing.expectEqual(@as(f32, 200 - capacity), track.point(0, 0).period);
    try testing.expectEqual(@as(f32, 200 - capacity), track.point(oldest_center, 0).period);
}
