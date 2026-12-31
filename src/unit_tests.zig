const std = @import("std");

const assert = std.debug.assert;

comptime {
    _ = @import("aspiration.zig");
    _ = @import("biquad.zig");
    _ = @import("choir.zig");
    _ = @import("controls.zig");
    _ = @import("corrector.zig");
    _ = @import("detector.zig");
    _ = @import("history.zig");
    _ = @import("key_finder.zig");
    _ = @import("marks.zig");
    _ = @import("master.zig");
    _ = @import("melos.zig");
    _ = @import("mutator.zig");
    _ = @import("rack.zig");
    _ = @import("range_finder.zig");
    _ = @import("scale.zig");
    _ = @import("splicer.zig");
    _ = @import("stereo.zig");
    _ = @import("synth.zig");
    _ = @import("synthesis.zig");
    _ = @import("testing/singer.zig");
    _ = @import("tidy.zig");
    _ = @import("track.zig");
    _ = @import("tract.zig");
    _ = @import("tune.zig");
    _ = @import("vocoder.zig");
}

test "every public declaration compiles" {
    const melos = @import("melos.zig");

    comptime assert(@hasDecl(melos, "Tune"));
    comptime assert(@hasDecl(melos.Tune, "Controls"));

    std.testing.refAllDecls(melos);
    std.testing.refAllDecls(melos.Tune);
    std.testing.refAllDecls(melos.Tune.Controls);
    std.testing.refAllDecls(melos.Tune.Status);
}
