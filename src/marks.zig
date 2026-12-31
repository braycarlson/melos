const std = @import("std");

const History = @import("history.zig");
const Track = @import("track.zig");

const assert = std.debug.assert;

const Marks = @This();

count: u64,
entries: [capacity]Mark,
period_max: u32,

pub const Mark = struct {
    position: u64,
    voiced: bool,
};

const Window = struct {
    first: u64,
    stop: u64,
};

const Comparison = struct {
    anchor: u64,
    candidate: u64,
    period: u32,
};

pub const capacity: u32 = 512;
pub const guard: u32 = 4;
pub const onset_offset: u32 = 60;
pub const unvoiced_period: u32 = 240;
const mask: u64 = capacity - 1;
const spread_share: f32 = 0.15;
const updates_max: u32 = 128;

comptime {
    assert(std.math.isPowerOfTwo(capacity));
    assert(onset_offset < unvoiced_period);
}

pub fn spacing_max_of(period_max: u32) u32 {
    assert(period_max > 0);
    assert(period_max < @divExact(History.capacity, 4));

    const spread: u32 = spread_of(period_max);
    const result = @max(period_max + spread, onset_offset + period_max, unvoiced_period);

    assert(result >= period_max);

    return result;
}

fn spread_of(period: u32) u32 {
    assert(period > 0);
    assert(spread_share < 0.5);

    const scaled: f32 = @as(f32, @floatFromInt(period)) * spread_share;
    const result = @max(2, @as(u32, @intFromFloat(@ceil(scaled))));

    assert(result < period or period <= 4);

    return result;
}

pub fn init(marks: *Marks, position: u64, period_max: u32) void {
    assert(position >= 2 * unvoiced_period);
    assert(period_max > 0);

    marks.count = 0;
    marks.entries = @splat(.{ .position = 0, .voiced = false });
    marks.period_max = period_max;
    marks.push(.{ .position = position - unvoiced_period, .voiced = false });
    marks.push(.{ .position = position, .voiced = false });

    assert(marks.count == 2);
}

pub fn get(marks: *const Marks, index: u64) Mark {
    assert(index < marks.count);
    assert(index + capacity >= marks.count);

    return marks.entries[index & mask];
}

pub fn last(marks: *const Marks) Mark {
    assert(marks.count > 0);
    assert(marks.count <= std.math.maxInt(u64) - 1);

    return marks.entries[(marks.count - 1) & mask];
}

pub fn oldest_index(marks: *const Marks) u64 {
    assert(marks.count > 0);
    assert(capacity > 1);

    return marks.count -| capacity;
}

fn push(marks: *Marks, mark: Mark) void {
    if (marks.count > 0) assert(mark.position > marks.last().position);

    assert(marks.count < std.math.maxInt(u64));

    marks.entries[marks.count & mask] = mark;
    marks.count += 1;
}

pub fn update(marks: *Marks, history: *const History, track: *const Track) void {
    assert(history.written >= marks.last().position);
    assert(track.count > 0);

    var round: u32 = 0;

    while (round < updates_max) : (round += 1) {
        const previous = marks.last();
        const local = track.point(@floatFromInt(previous.position), 0);
        const next = marks.next_of(history, previous, local) orelse return;

        marks.push(next);
    }

    unreachable;
}

fn next_of(marks: *const Marks, history: *const History, previous: Mark, local: Track.Point) ?Mark {
    assert(previous.position <= history.written);
    assert(local.period >= 0);

    if (!local.voiced) return unvoiced_next(history, previous);
    if (local.period <= 0) return unvoiced_next(history, previous);

    const rounded: u32 = @intFromFloat(@round(local.period));
    const period = std.math.clamp(rounded, 2 * guard, marks.period_max);
    const fresh = !previous.voiced or previous.position < history.oldest() + 2 * period;

    if (fresh) {
        const first = previous.position + onset_offset;
        const window: Window = .{ .first = first, .stop = first + period };

        if (window.stop + guard > history.written) return null;

        return .{ .position = peak_of(history, window), .voiced = true };
    }

    const spread = spread_of(period);
    const center = previous.position + period;

    if (center + spread + guard > history.written) return null;

    var best = center;
    var score_best = -std.math.inf(f32);
    var candidate = center - spread;

    while (candidate <= center + spread) : (candidate += 1) {
        const comparison: Comparison = .{
            .anchor = previous.position,
            .candidate = candidate,
            .period = period,
        };

        const score = similarity(history, &comparison);

        if (score > score_best) {
            score_best = score;
            best = candidate;
        }
    }

    assert(best > previous.position);

    return .{ .position = best, .voiced = true };
}

fn unvoiced_next(history: *const History, previous: Mark) ?Mark {
    assert(previous.position <= history.written);
    assert(unvoiced_period > guard);

    const position = previous.position + unvoiced_period;

    if (position + guard > history.written) return null;

    return .{ .position = position, .voiced = false };
}

fn peak_of(history: *const History, window: Window) u64 {
    assert(window.first < window.stop);
    assert(window.stop <= history.written);

    const first = window.first;
    const stop = window.stop;
    var best = first;
    var peak: f32 = -1;
    var position = first;

    while (position < stop) : (position += 1) {
        const magnitude = @abs(history.at(position));

        if (magnitude > peak) {
            peak = magnitude;
            best = position;
        }
    }

    assert(best >= first);
    assert(best < stop);

    return best;
}

fn similarity(history: *const History, comparison: *const Comparison) f32 {
    assert(comparison.anchor >= comparison.period);
    assert(comparison.candidate > comparison.anchor);

    const anchor = comparison.anchor;
    const candidate = comparison.candidate;
    const period = comparison.period;

    var product: f32 = 0;
    var energy: f32 = 0;

    for (0..period) |offset| {
        const reference = history.at(anchor - period + offset);
        const sample = history.at(candidate - period + offset);

        product += reference * sample;
        energy += sample * sample;
    }

    const result = product / @sqrt(energy + 1e-9);

    assert(!std.math.isNan(result));

    return result;
}

pub fn nearest(marks: *const Marks, position: f64) u64 {
    assert(marks.count >= 3);
    assert(position >= 0);

    var low = marks.oldest_index();
    var high = marks.count - 1;

    while (low < high) {
        const middle = low + @divFloor(high - low + 1, 2);
        const value: f64 = @floatFromInt(marks.get(middle).position);

        if (value <= position) {
            low = middle;
        } else {
            high = middle - 1;
        }
    }

    var result = low;

    if (result + 1 < marks.count) {
        const here: f64 = @floatFromInt(marks.get(result).position);
        const after: f64 = @floatFromInt(marks.get(result + 1).position);

        if (after - position < position - here) result += 1;
    }

    result = @max(result, marks.oldest_index() + 1);

    assert(result > marks.oldest_index());
    assert(result + 1 < marks.count);

    return result;
}

const testing = std.testing;
const Singer = @import("testing/singer.zig");

test "voiced marks fall one period apart and stay on the same point of the wave" {
    const history = try testing.allocator.create(History);
    defer testing.allocator.destroy(history);

    const marks = try testing.allocator.create(Marks);
    defer testing.allocator.destroy(marks);

    const track = try testing.allocator.create(Track);
    defer testing.allocator.destroy(track);

    var singer: Singer = undefined;

    history.init();
    marks.init(History.start, 534);
    track.init(History.start);
    singer.init(0x1234567);

    var entry = Track.Entry.silent;

    entry.period = 48000.0 / 200.0;
    entry.voiced = true;

    var frame: [480]f32 = undefined;

    for (0..40) |_| {
        singer.sing(&.{ .frequency_end = 200, .frequency_start = 200 }, &frame);
        history.append(&frame);
        entry.center = history.written;
        track.push(&entry);
        marks.update(history, track);
    }

    var voiced: u32 = 0;
    var index = marks.oldest_index() + 1;

    while (index < marks.count) : (index += 1) {
        const earlier = marks.get(index - 1);
        const later = marks.get(index);

        if (!earlier.voiced) continue;
        if (!later.voiced) continue;

        voiced += 1;

        try testing.expectEqual(@as(u64, 240), later.position - earlier.position);
    }

    try testing.expect(voiced > 50);
    try testing.expect(marks.last().position + spacing_max_of(534) + guard > history.written);
}

test "the nearest mark has neighbours on both sides" {
    const marks = try testing.allocator.create(Marks);
    defer testing.allocator.destroy(marks);

    marks.init(1000, 300);
    marks.push(.{ .position = 1100, .voiced = true });
    marks.push(.{ .position = 1300, .voiced = true });
    marks.push(.{ .position = 1400, .voiced = true });

    try testing.expectEqual(@as(u64, 2), marks.nearest(1149));
    try testing.expectEqual(@as(u64, 3), marks.nearest(1201));
    try testing.expectEqual(@as(u64, 1), marks.nearest(0));
    try testing.expectEqual(@as(u64, 3), marks.nearest(1340));
}
