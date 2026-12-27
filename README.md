# dipstik

**Ears for your agents.**

Checks and comparison plots for audio that comes out of DSP code.

```bash
julia dipstik.jl out.wav --freqs=440 --strict          # is the output healthy, and is 440 Hz there?
julia dipstik.jl plot stft,diff --out-dir=plots ref.wav model.wav   # how does it differ from the reference?
```

## What it does

It measures a sound: pitch, the partials (the individual frequencies in a note) and how fast
each one fades, peak and RMS level, DC offset, brightness (spectral centroid), where the sound
ends, and how far its overall tone is from a reference recording. It reads a WAV file or raw
float samples piped from your renderer, and prints one line or full JSON.

Any measurement can become a pass/fail test, for example `--freqs=540,800 --strict`,
`--assert-peak=-12:-3`, or `--reference=golden.wav --assert-cepstral=0.05`. Exit code 0 is
pass, 1 is fail, 2 means it could not run (a bad flag or a missing file).

With no flags it still warns about DC offset (the waveform sits off-centre), clipping and
silence on each channel, and about a note that never dies away. Warnings exit 0 unless you add
`--warn-is-fail`.

It also plots a reference next to one or more renders, on the same scales: spectrogram,
waveform, a map of where and when they differ, what each render adds and lacks cell by cell,
the average spectrum over the whole note (LTAS), and the level of each harmonic over time. This is the main tool for modelling a known
sound, such as an instrument, a hardware unit or a recording.

## Install

Julia 1.10 or newer. From the repo:

```bash
julia --project=. -e 'import Pkg; Pkg.instantiate()'
```

This installs WAV and FFTW for the checks and CairoMakie for the plots (about 100 s the first
time, mostly precompiling CairoMakie). The checks never load CairoMakie, so they run in a few
seconds. `ffmpeg` is optional, for `--ffmpeg` cross-checks.

## Examples

```bash
# 1. Model a known sound: plot the recording (first) against your renders
julia dipstik.jl plot stft,wave,diff,ltas --out-dir=plots --numbered rec.wav@12.3 a.wav b.wav --len=1.5 --f0=293.7

# 2. Check a render after every build: one line, OK or WARN
julia dipstik.jl out.wav
#   OK: 542Hz 803Hz decay=44ms end=429ms peak=-5.9dB

# 3. Test what you expect, straight from a renderer, no temp files
./render | julia dipstik.jl - --f32 --sr=48000 --freqs=540,800 --strict --assert-no-clip

# 4. Regression test in CI: fail if the tone drifts from a golden render
julia dipstik.jl out.wav --reference=golden.wav --assert-cepstral=0.05

# 5. Test a bypass or mute path: fail unless the output is silent
./render --bypass | julia dipstik.jl - --f32 --expect-silence

# 6. Sweep a parameter: --score gives a 0-1 quality number to compare
./render --param=0.3 | julia dipstik.jl - --f32 --score --json | jq .score

# 7. JSON for scripts, and a pass/fail check an AI agent can run after changing DSP code
julia dipstik.jl out.wav --json | jq .status
```

## Documentation

| | |
|---|---|
| [docs/checks.md](docs/checks.md) | every check and assertion, reference comparison, stereo, auto-detected problems |
| [docs/plots.md](docs/plots.md) | the plots, with examples and what to look for in each |
| [docs/layers.md](docs/layers.md) | `layers`: registered spectrograms and residue audio for an interactive A/B page |
| [docs/json.md](docs/json.md) | JSON output, field by field (schema 1.2) |
| [docs/recipes.md](docs/recipes.md) | CI, regression tests, parameter sweeps, Faust, adding dipstik to a project |
| [AGENTS.md](AGENTS.md) | for AI agents: when to run it and how to act on the result |

## Tests

```bash
./test/smoke.sh                                          # checks and plots on synthetic fixtures
julia --project=. test/analysis_test.jl                  # analysis functions against known answers
julia --project=. test/layers_test.jl                    # changes categories, JSON writer
```

## License

MIT
