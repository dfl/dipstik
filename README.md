# dipstik

Checks and comparison plots for audio that comes out of DSP code.

```bash
julia dipstik.jl out.wav --freqs=440 --strict          # is the output healthy, and is 440 Hz there?
julia dipstik.jl plot stft,diff --out-dir=plots ref.wav model.wav   # how does it differ from the reference?
```

## What it does

**Measure.** Pitch, partials and their decay, peak, RMS, DC, spectral centroid, end of the
envelope, and spectral distance to a reference. Input is a WAV file or raw float samples piped
from a renderer; output is a one-line summary or full JSON.

**Assert.** Turn any measurement into pass/fail: `--freqs=540,800 --strict`, `--assert-peak`,
`--assert-partial-decay`, `--assert-cepstral` with `--reference`. Exit 0 is pass, 1 is fail,
2 is a usage error.

**Warn.** Out of the box it flags DC offset, clipping, silence and an envelope that never
closes, per channel, as warnings. Add `--warn-is-fail` to make them fail.

**Plots.** Puts a reference recording and one or more renders side by side on the same scales:
spectrogram, waveform, time-frequency difference map, long-term spectrum (LTAS), and
per-harmonic level over time.

## Use cases

- Modelling a known sound (an instrument, a hardware unit, a recording): plot the model
  against the reference, see where in time and frequency they differ, and measure the gap
  with `--reference` and `--assert-cepstral`
- Smoke-test a synth, effect or physical model after every build
- Regression tests in CI against golden renders
- Test bypass and mute paths (`--expect-silence`)
- Parameter sweeps and tuning, using `--score` as a 0-1 metric
- A test oracle for AI agents changing DSP code (see [AGENTS.md](AGENTS.md))

## Install

Julia 1.10 or newer. From the repo:

```bash
julia --project=. -e 'import Pkg; Pkg.instantiate()'
```

This installs WAV and FFTW for the checks and CairoMakie for the plots (about 100 s the first
time, mostly precompiling CairoMakie). The checks never load CairoMakie, so they stay fast
(about 1 s). `ffmpeg` is optional, for `--ffmpeg` cross-checks.

## Five things to do with it

```bash
# 1. Check a render: one line, exit code 0 / 1
julia dipstik.jl out.wav
#   OK: 542Hz 803Hz decay=44ms end=429ms peak=-5.9dB

# 2. Assert what you expect, straight from a renderer
./render | julia dipstik.jl - --f32 --sr=48000 --freqs=540,800 --strict --assert-no-clip

# 3. Compare with a golden render, including spectral shape
julia dipstik.jl out.wav --reference=golden.wav --assert-cepstral=0.05

# 4. Plot a recording against model renders (reference first)
julia dipstik.jl plot stft,wave,diff,ltas --out-dir=plots --numbered rec.wav@12.3 a.wav b.wav --len=1.5 --f0=293.7

# 5. Machine-readable output for scripts and agents
julia dipstik.jl out.wav --json | jq .status
```

## Documentation

| | |
|---|---|
| [docs/checks.md](docs/checks.md) | every check and assertion, reference comparison, stereo, auto-detected problems |
| [docs/plots.md](docs/plots.md) | the five plots, with examples and what to look for in each |
| [docs/json.md](docs/json.md) | JSON output, field by field (schema 1.1) |
| [docs/recipes.md](docs/recipes.md) | CI, regression tests, parameter sweeps, Faust, adding dipstik to a project |
| [AGENTS.md](AGENTS.md) | for AI agents: when to run it and how to act on the result |

## Tests

```bash
./test/smoke.sh                                          # checks and plots on synthetic fixtures
julia --project=. test/analysis_test.jl                  # analysis functions against known answers
```

## License

MIT
