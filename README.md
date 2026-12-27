# dipstik

Checks and comparison plots for audio that comes out of DSP code.

```bash
julia dipstik.jl out.wav --freqs=440 --strict          # is the output healthy, and is 440 Hz there?
julia dipstik.jl plot stft,diff --out-dir=plots ref.wav model.wav   # how does it differ from the reference?
```

## Why

When you change a synth, an effect or a physical model, you usually find out it broke by
listening. That works until it doesn't: the fault is in one channel, or 20 dB down, or only in
one note of a phrase, or your ears have adjusted after the fortieth render. dipstik is the
second pair of ears that does not get tired, and it is fast enough to run after every build.

It earns its keep in two ways.

**Checks catch the silly breakage before you listen.** Each run looks for DC offset, clipping,
silence and an envelope that never closes, on every channel, and can assert what you expect:
these frequencies are present, this partial dies within 120 ms, the peak stays under -1 dBFS,
the spectrum still looks like the golden render. Things it catches that ears and simple meters
miss:

- One channel clipping while the other is clean. In the test file the right channel has 11,820
  clipped samples, yet the downmix peaks at -2.5 dBFS and looks fine.
- A dead oscillator in a "is 440 Hz there" test. Silence has no peak to miss, so a naive check
  passes it; `--strict` fails it.
- Every partial still in place but their balance shifted. Peak and centroid checks pass; the
  cepstral distance to the reference does not.

Exit codes make it a test oracle: 0 pass, 1 fail, 2 usage error. It reads WAV files or raw
float samples piped straight from a renderer, so no temp files are needed.

**Plots show what a number can't.** A distance tells you that two sounds differ, not where. The
plots put a recording and one or more model renders side by side on the same scales: the
spectrogram, the waveforms, a map of where in time and frequency they differ, the spectral
envelope, and each harmonic's level over time. One example from modelling a fujara: a longer
hiss swell fixed the 2-8 kHz band on the meter, and only the spectrogram showed it had also
filled 8-16 kHz with a 0.2 s block of noise.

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
