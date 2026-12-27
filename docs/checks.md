# Checks

`julia dipstik.jl <file.wav | -> [options]` analyses one sound and prints a verdict.

```
OK: 542Hz(-5.9dB) 803Hz(+0.0dB) decay=44ms end=429ms peak=-5.9dB
WARN: 803Hz 542Hz decay=44ms end=429ms peak=-5.9dB [dc_offset]
FAIL: missing 540Hz, end 892ms not in 400:500
```

Exit codes: 0 = PASS (or WARN), 1 = FAIL (or WARN with `--warn-is-fail`), 2 = the check could
not run: an unknown flag, or an input or reference file that is missing, empty or too long.
An unknown flag is never a silent pass: an assertion tool must not "pass" because a typo did
nothing. And a render that never got written exits 2, not 1, so CI can tell it from a bad one.

## Input and output

| Option | What it does |
|---|---|
| `file.wav` | WAV input, any channel count |
| `- --f32 --sr=48000` | raw little-endian float32 mono from stdin (default sr 44100) |
| `--channel=mid` | signal analysed in multichannel files: `left`, `right`, `mid`, `side` (see Stereo) |
| `--max-duration=30` | refuse inputs longer than this many seconds (guards against runaway renderers) |
| `--json` | structured output, see [json.md](json.md) |
| `--verbose` | full human-readable analysis |
| `--score` | add a 0.0-1.0 quality score, for optimisation loops |
| `--ffmpeg` | cross-check levels with ffmpeg's astats |
| `--warn-is-fail` | any detected problem fails (exit 1) |
| `--expect-silence` | the output should be silent (bypass and mute paths) |

## Auto-detected problems

Always on; they make the status WARN unless an assertion already failed.

| Problem | Usually means |
|---|---|
| `dc_offset` (mean above 0.01) | missing highpass, an integrator drifting, a feedback loop |
| `clipping` (samples at or above 0.999) | output gain too high, an unbounded saturator |
| `silence` (RMS below 0.001) | signal not reaching the output, oscillator not running, trigger not firing |
| `long_decay` (still above -60 dB after 1 s) | envelope not closing, gate not working, feedback sustaining |

## Frequencies

| Option | What it does |
|---|---|
| `--freqs=540,800` | frequencies that should be present (FFT of the first 0.5 s from the attack) |
| `--strict` | fail if any is missing, including when the output is silent, DC or noise |
| `--freq-tol=30` | match tolerance in Hz |
| `--max-freq=5000` | top of the spectrum searched for peaks |

## Partials over time

A single FFT says which frequencies are there, not how each one evolves. These run an STFT
and measure each target's decay on its own: "does the fundamental ring while the upper
partial dies?"

| Option | What it does |
|---|---|
| `--partials` | report decay per `--freqs` target (`partial_tracking` in the JSON) |
| `--assert-partial-decay=f:a:b` | fail unless frequency `f` decays by 20 dB within `a` to `b` ms |

```bash
# fundamental should ring, the octave should die fast
./render | julia dipstik.jl - --f32 --assert-partial-decay=540:150:900 --assert-partial-decay=1080:5:120
```

## Assertions

| Option | Fails when |
|---|---|
| `--assert-decay=a:b` | time from peak to -20 dB is outside a:b ms |
| `--assert-end=a:b` | time the signal falls below -60 dB is outside a:b ms |
| `--assert-peak=a:b` | peak level is outside a:b dBFS |
| `--assert-no-dc=N` | DC offset exceeds N, on any channel |
| `--assert-no-clip` | any sample clips, on any channel |
| `--assert-rms=a:b` | RMS (linear) is outside a:b |
| `--assert-centroid=a:b` | spectral centroid is outside a:b Hz (brightness) |
| `--assert-pitch=a:b` | cepstral f0 is outside a:b Hz, or no pitch is found |

## Reference comparison

| Option | What it does |
|---|---|
| `--reference=golden.wav` | compare with a reference render |
| `--tolerance=10` | allowed % deviation for time metrics and centroid |
| `--tolerance-db=1` | allowed dB deviation for peak and RMS |
| `--assert-cepstral=N` | fail if the cepstral distance (overall spectral shape) exceeds N |

The distance itself is always in the JSON (`reference.cepstral_distance`), so there is no
need to assert a tiny threshold just to see the number.

The comparison looks at several things, so a regression can't slip through by matching only
the envelope and loudness:

- **time**: decay and end, in percent (`--tolerance`)
- **level**: peak and RMS, in absolute dB (`--tolerance-db`). A percentage of a dB value is
  meaningless: it false-fails near 0 dBFS and lets anything through near -40 dB.
- **brightness**: spectral centroid, in percent
- **content**: the reference's loudest partials must appear in the output within `--freq-tol`,
  so a pitch shift or a missing harmonic fails
- **shape** (opt-in, `--assert-cepstral`): one number over the log spectrum. It catches
  rebalancing that the checks above miss: every partial present, relative levels shifted.
  About 0 for identical audio; a 440 to 880 Hz shift measures about 0.3. It is reported next
  to the plain-language failures, not instead of them.

Reference files are WAV and need the same sample rate for the cepstral distance. The
reference is read with the same `--channel` as the input.

`--compare a.wav b.wav` lists the metrics that differ between two files (exit 1 if any do).

## Stereo

For files with more than one channel, DC offset, clipping and silence are checked on **every**
channel, and `--assert-no-clip` / `--assert-no-dc` fail on any of them. Messages name the
channel ("Clipping (right): 11820 samples"), and the JSON lists each channel under `channels`.
A downmix or a single channel hides exactly these faults: one clipped channel averages below
the clip level, and opposite DC in left and right cancels. A silent mid while both channels
are live is reported as cancellation (a polarity or phase problem).

Everything else (frequencies, partials, cepstrum, reference) runs on one signal, picked with
`--channel`: `mid` (default, the average), `left`, `right`, or `side` (half the difference).
Use `left` or `right` when one side carries the instrument and the other the room.

Raw `--f32` input is mono: deinterleave stereo before piping it in.

## Pitch and timbre fields

`pitch_hz` comes from the cepstrum's quefrency peak, which finds the fundamental from the
spacing of the harmonics, so it works even when the fundamental itself is weak. A pure sine
has no harmonics and gives `null`; that is correct. `timbre` is the first 24 cepstral
coefficients without c0: a gain-independent fingerprint. Two renders that sound alike have
similar vectors, so a script can rank similarity by distance.
