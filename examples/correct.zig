const std = @import("std");

const Tune = @import("melos").Tune;

const assert = std.debug.assert;

const amplitude: f32 = 0.3;
const frame_count: u32 = 100;
const frequency_hz: f32 = 215;

pub fn main(init: std.process.Init) !void {
    const tune = try init.arena.allocator().create(Tune);
    const controls = Tune.controls_of(.hard_tune, Tune.setup_of(&Tune.Controls.neutral));

    tune.init(&controls);

    const rate: f32 = @floatFromInt(Tune.sample_rate);
    const step = std.math.tau * frequency_hz / rate;
    var phase: f32 = 0;
    var frame: [Tune.frame_samples]f32 = undefined;
    var output: Tune.Stereo = undefined;

    for (0..frame_count) |_| {
        for (&frame) |*sample| {
            sample.* = amplitude * @sin(phase);
            phase = @mod(phase + step, std.math.tau);
        }

        tune.process(&frame, &output);
    }

    assert(output.finite());

    const status = tune.status;

    assert(status.voiced);
    assert(status.targeted);

    std.debug.print("sung: note {d}, {d} cents\n", .{ status.note, status.cents });

    std.debug.print("corrected: note {d}, {d} cents\n", .{
        status.target,
        status.correction_cents,
    });

    std.debug.print("latency: {d} ms\n", .{status.latency_ms});
}
