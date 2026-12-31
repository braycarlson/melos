# Usage

This page describes how to correct the pitch of a voice and configure the effects.

A `Tune` processes one frame at a time. A frame contains 480 mono samples at 48 kHz, and the output is stereo. This example uses the `hard_tune` preset:

```zig
const Tune = @import("melos").Tune;

const tune = try allocator.create(Tune);
const controls = Tune.controls_of(.hard_tune, Tune.setup_of(&Tune.Controls.neutral));
var output: Tune.Stereo = undefined;

tune.init(&controls);
tune.process(&frame, &output);
```

`process` writes the result to `output.left` and `output.right`. After each frame, `tune.status` contains the detected note, the corrected note and the latency. The complete program is in `examples/correct.zig`.

A `Tune` requires about 2 MB. Allocate it once when the program starts, because it can exceed the stack size of an audio thread. A `Tune` is not thread-safe, and its functions must be called from a single thread.

## Presets

The presets are `alien`, `arpeggio`, `backwards`, `breathy`, `choir`, `chords`, `deep_voice`, `double`, `duet`, `hard_tune`, `harmony`, `natural`, `none`, `opera`, `overdrive`, `pop_star`, `scale_run`, `synth_chord` and `vocoder`.

## Controls

The controls of a preset can be modified. Call `configure` between two frames to apply the changes:

```zig
var controls = Tune.controls_of(.natural, Tune.setup_of(&Tune.Controls.neutral));
controls.correction.retune_ms = 40;

tune.configure(&controls);
```

A value that is out of range fails an assertion. `Tune.range_of` returns the minimum and maximum value of a control.

| Group | Description |
|---|---|
| `correction` | The key, scale, retune time and input range of the pitch correction. |
| `tuning` | The transposition, detuning and temperament. |
| `vibrato` | The vibrato that is added to the lead voice. |
| `harmony` | The notes of the four harmony voices. |
| `voices` | The level and pan of each harmony voice. |
| `character` | The throat length of each harmony voice. |
| `backing` | The variation in pitch and timing of the harmony voices. |
| `master` | The stereo width, gate and filters of the harmony voices. |
| `lead` | The level and pan of the lead voice. |
| `double` | The second copy of the lead voice. |
| `choir` | The number of choir singers and the variation between them. |
| `motion` | The pattern of the harmony voices, such as an arpeggio or a trill. |
| `vocoder` | The model, level and filter settings of the vocoder. |
| `synth` | The synthesizer that the vocoder uses as its carrier. |
| `rack` | The four effect slots: a filter, a tube amplifier or a ring modulator. |
| `pads` | The two settings of each effect slot. |
| `throat` | The vocal tract model, including the amount of breath. |
| `contour` | The width of the vocal tract at five points. |
| `aspiration` | The breath noise that follows the voice. |
| `mutator` | The ring modulation and reversed playback of the voice. |

`perform` changes two settings during a song. `freeze` sustains the current notes of the harmony voices, and `play` starts the pattern of the `motion` group.

## Latency

The latency depends on the lowest note of the input range. Choose the narrowest range that fits the voice:

| Input | Pitch range | Latency |
|---|---|---|
| `.soprano` | 130 to 1400 Hz | 31.9 ms |
| `.alto_tenor` | 90 to 1000 Hz | 45.4 ms |
| `.low_male` | 60 to 600 Hz | 67.7 ms |
| `.instrument` | 55 to 1800 Hz | 73.9 ms |
| `.bass_instrument` | 38 to 420 Hz | 106.5 ms |
| `.auto` | 38 to 1800 Hz | 106.5 ms |

With `.auto`, melos detects the range of the voice and then switches to the latency of that range.

`correction.low_latency` corrects the pitch without this delay. The formants are not preserved in this mode, and the voice sounds less natural.
