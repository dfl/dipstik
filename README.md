# dipstik

Audio assertions for DSP development. Pipe in samples, get pass/fail + diagnostics.

**Channels.** For multichannel WAVs, DC offset, clipping and silence are checked on
every channel (JSON `channels`, problems and assertion messages name the channel), because a
downmix or a single channel hides a fault in the other. Everything else (frequencies, partials,
cepstrum, `--reference`, `--compare`) runs on one signal chosen with `--channel=left|right|mid|side`
(default `mid`); the reference uses the same choice. Raw `--f32` input is mono: deinterleave
stereo before piping it in.

## Installation

Requires Julia with `WAV` and `FFTW` packages:

```bash
julia -e 'using Pkg; Pkg.add(["WAV", "FFTW"])'
```

Optional: `ffmpeg` for `--ffmpeg` cross-validation.

## Quick Start

```bash
# Pipeline from renderer (no temp files)
./render | julia dipstik.jl - --f32 --freqs=540,800 --strict

# Validate a WAV file
julia dipstik.jl output.wav --freqs=440 --strict

# JSON output for parsing
julia dipstik.jl output.wav --json

# Quality score for optimization
./render | julia dipstik.jl - --f32 --score
```

## Output

**Default**: One-line summary
```
OK: 542Hz(-5.9dB) 803Hz(+0.0dB) decay=44ms end=429ms peak=-5.9dB
WARN: 803Hz 542Hz decay=44ms end=429ms peak=-5.9dB [dc_offset]
FAIL: missing 540Hz, end 892ms not in 400:500
```

**Exit codes**: 0 = PASS, 1 = FAIL, 2 = usage error (unknown flag / bad argument)

## Options

| Option | Description |
|--------|-------------|
| `--verbose` | Full analysis output |
| `--json` | Structured JSON output |
| `--score` | Include quality score (0.0-1.0) |
| `--f32` | Raw 32-bit float input (mono) |
| `--channel=mid` | Analysed signal for multichannel WAVs: `left`, `right`, `mid`, `side` |
| `--sr=N` | Sample rate for f32 (default: 44100) |
| `--max-duration=N` | Max input seconds (default: 30) |
| `--warn-is-fail` | Treat warnings as exit 1 |
| `--expect-silence` | Assert output is silent |
| `--ffmpeg` | Cross-validate with ffmpeg |

### Frequency Analysis

| Option | Description |
|--------|-------------|
| `--freqs=f1,f2` | Expected frequencies |
| `--strict` | Fail if frequencies missing |
| `--freq-tol=N` | Tolerance in Hz (default: 30) |

A single FFT at onset tells you *which* frequencies are present; `--strict` fails
if any expected frequency is missing — including when the output is silent, DC, or
noise (a dead oscillator does not pass).

### Per-Partial Tracking

A single onset FFT can't tell you how each partial *evolves*. Per-partial tracking
runs an STFT and measures each target frequency's decay independently — useful for
"does the fundamental ring while the upper partial dies?" checks.

| Option | Description |
|--------|-------------|
| `--partials` | Report per-partial decay for each `--freqs` target (adds `partial_tracking` to JSON) |
| `--assert-partial-decay=f:a:b` | Fail unless frequency `f` decays within `a:b` ms |

```bash
# fundamental should ring (slow), upper partial should die fast
./render | julia dipstik.jl - --f32 \
  --assert-partial-decay=540:150:900 --assert-partial-decay=1080:5:120
```

### Assertions

| Option | Fails when |
|--------|------------|
| `--assert-decay=a:b` | Decay time outside range (ms) |
| `--assert-end=a:b` | End time outside range (ms) |
| `--assert-peak=a:b` | Peak outside range (dBFS) |
| `--assert-no-dc=N` | DC offset exceeds threshold |
| `--assert-no-clip` | Any clipping detected |
| `--assert-rms=a:b` | RMS outside range (linear) |
| `--assert-centroid=a:b` | Spectral centroid outside range (Hz) — brightness check |
| `--assert-pitch=a:b` | Cepstral pitch f0 outside range (Hz), or no pitch detected |

### Reference Comparison

| Option | Description |
|--------|-------------|
| `--reference=file` | Compare against golden reference (WAV) |
| `--tolerance=N` | Max % deviation for time metrics + centroid (default: 10) |
| `--tolerance-db=N` | Max dB deviation for level metrics — peak/rms (default: 1) |
| `--assert-cepstral=N` | Max cepstral distance — overall spectral-shape difference |

The reference check compares several things, so a regression can't slip through by
matching only envelope and loudness:

- **time** — decay/end (percent, `--tolerance`)
- **level** — peak/rms (absolute dB, `--tolerance-db`; percent-of-a-dB is
  meaningless — it false-fails near 0 dBFS and is far too loose near −40 dB)
- **brightness** — spectral centroid (percent, `--tolerance`)
- **spectral content** — the reference's loudest partials must still appear in
  the output within `--freq-tol`, so a pitch-shift or missing harmonic fails
- **spectral shape** *(opt-in, `--assert-cepstral=N`)* — cepstral distance, a
  single scalar over the log-spectrum. Catches *rebalancing* the peak/centroid
  checks miss (all partials still present, but their relative levels shifted).
  ~0 for identical audio; a 440→880 Hz shift measures ≈0.3. Less self-explanatory
  than the peak checks, so it's additive, not a replacement — you still get
  `peak 880Hz missing` alongside the distance number.

Reference files are read as WAV; cepstral distance requires matching sample rates.

## Auto-Detected Problems

| Problem | Diagnostic |
|---------|------------|
| `dc_offset` | Check highpass filter or integration |
| `clipping` | Reduce output level |
| `silence` | Signal not reaching output |
| `long_decay` | Envelope not closing |

## JSON Schema (v1.0)

All fields are always present (arrays may be empty). Values may be `null` (e.g.
`score` is `null` without `--score`; `ffmpeg` is `null` without `--ffmpeg`;
`decay_time_ms`/`signal_end_ms` are `null` when no decay/end is detected; a
`NOT_FOUND` frequency has `null` `found_hz`/`diff_hz`/`mag_db`). `partial_tracking`
is an empty array unless `--partials`/`--assert-partial-decay` is used.

```json
{
  "status": "PASS",
  "schema_version": "1.0",
  "file": "output.wav",
  "summary": "OK: 131Hz(+0.0dB) 261Hz(-6.8dB) peak=-0.4dB",
  "score": 0.989637,
  "ffmpeg": null,
  "time_domain": {
    "peak_db": -0.428983,
    "peak_amplitude": -0.951811,
    "peak_time_ms": 4.12698,
    "attack_time_ms": 0.657596,
    "decay_time_ms": null,
    "signal_end_ms": null,
    "rms": 0.177114,
    "rms_db": -15.0349,
    "dc_offset": 6.39159e-06,
    "n_clipped": 0
  },
  "frequency_domain": {
    "spectral_centroid": 1023.83,
    "pitch_hz": 130.5,
    "timbre": [0.42, -0.13, 0.08, "..."],
    "top_peaks": [
      {"freq_hz": 130.545, "mag_db": 0},
      {"freq_hz": 261.09,  "mag_db": -6.75442}
    ]
  },
  "frequency_verification": [
    {"expected_hz": 131, "found_hz": 130.545, "diff_hz": 0.454956, "mag_db": 0, "status": "FOUND"},
    {"expected_hz": 999, "found_hz": null,    "diff_hz": null,     "mag_db": null, "status": "NOT_FOUND"}
  ],
  "partial_tracking": [
    {"freq_hz": 540, "present": true, "peak_time_ms": 12, "decay_time_ms": 116},
    {"freq_hz": 800, "present": true, "peak_time_ms": 12, "decay_time_ms": 923}
  ],
  "problems": [
    {"type": "dc_offset", "message": "DC offset: 0.0203", "diagnostic": "check highpass filter or integration"}
  ],
  "assertion_failures": [
    {"assertion": "assert_peak", "expected": [-60, -40], "actual": -0.428983, "message": "peak -0.4dB not in -60:-40"}
  ]
}
```

### Field reference

**Top level**

| Field | Type | Notes |
|-------|------|-------|
| `status` | string | `"PASS"` \| `"WARN"` \| `"FAIL"` |
| `schema_version` | string | `"1.0"` |
| `file` | string | Input path, or `"-"` for stdin |
| `summary` | string | The one-line human summary |
| `score` | number \| null | Quality 0.0–1.0; `null` unless `--score` |
| `ffmpeg` | object \| null | Cross-validation; `null` unless `--ffmpeg` |

**`time_domain`**

| Field | Type | Notes |
|-------|------|-------|
| `peak_db` | number | Peak level, dBFS |
| `peak_amplitude` | number | Peak sample value, linear (signed) |
| `peak_time_ms` | number | Time of the peak sample |
| `attack_time_ms` | number | Onset — first sample above 1% of the peak |
| `decay_time_ms` | number \| null | Time from envelope peak to −20 dB; `null` if never reached |
| `signal_end_ms` | number \| null | Absolute time (from file start) the signal falls below −60 dB; `null` if never |
| `rms` | number | RMS, linear |
| `rms_db` | number | RMS, dBFS |
| `dc_offset` | number | Mean sample offset |
| `n_clipped` | integer | Count of clipped samples |

**`frequency_domain`**

| Field | Type | Notes |
|-------|------|-------|
| `spectral_centroid` | number | Hz |
| `pitch_hz` | number \| null | Cepstral f0; `null` for inharmonic/pure-tone/noise input (see below) |
| `timbre` | number[] | Low-quefrency cepstral coefficients — a gain-invariant timbre fingerprint |
| `top_peaks[]` | array | `{ "freq_hz": number, "mag_db": number }`, loudest first |

`pitch_hz` comes from the cepstrum's quefrency peak, which recovers the fundamental
from **harmonic spacing** — robust even when the fundamental itself is weak or
missing. A pure sine has no harmonics, so it yields `null` (that's correct, not a
bug). `timbre` is the first 24 cepstral coefficients (excluding c0/energy); two
renders that "sound alike" have similar vectors, so an external tool can rank
similarity by Euclidean distance without dipstik prescribing a threshold.

**`frequency_verification[]`** (present when `--freqs` given) — `{ "expected_hz", "found_hz", "diff_hz", "mag_db", "status" }`, where `found_hz`/`diff_hz`/`mag_db` are `null` for `NOT_FOUND`.

**`partial_tracking[]`** (populated only with `--partials` / `--assert-partial-decay`, empty otherwise) — `{ "freq_hz", "present", "peak_time_ms", "decay_time_ms" }`. `decay_time_ms` is `null` if the partial never decays below −20 dB from its own peak; `present` is `false` if the frequency has no energy.

**`problems[]`** — `{ "type", "message", "diagnostic" }`, auto-detected audio smells.

**`assertion_failures[]`** — `{ "assertion", "expected", "actual", "message" }`, one per failed assertion (`actual` may be `null`, e.g. a missing frequency).

### Enums

- `status`: `"PASS"` | `"WARN"` | `"FAIL"`
- `problems[].type`: `"dc_offset"` | `"clipping"` | `"silence"` | `"long_decay"`
- `frequency_verification[].status`: `"FOUND"` | `"NOT_FOUND"`

### Stability

Fields are additive-only. Breaking changes bump `schema_version`.

## For AI Agents

See [AGENTS.md](AGENTS.md) for reasoning instructions on how to interpret results and diagnose issues.

Key decision rules:
1. `status == "FAIL"` → Fix before proceeding
2. `status == "WARN"` → Check `problems` array, assess if acceptable
3. `status == "PASS"` → Audio is healthy
4. `score < 0.8` → Quality degraded, investigate

## Example Workflows

```bash
# Render and validate
./render | julia dipstik.jl - --f32 --freqs=540,800 --strict --assert-end=400:500

# Regression test against golden
./render | julia dipstik.jl - --f32 --reference=golden.wav --tolerance=5

# Test bypass/mute path
./render --bypass | julia dipstik.jl - --f32 --expect-silence

# CI with strict warnings
./render | julia dipstik.jl - --f32 --freqs=540,800 --strict --warn-is-fail

# Parameter optimization loop
for val in 0.1 0.2 0.3 0.4 0.5; do
  score=$(./render --param=$val | julia dipstik.jl - --f32 --score --json | jq .score)
  echo "$val: $score"
done
```

### Faust Integration

```bash
# Compile DSP to executable
faust2sndfile myeffect.dsp

# Check available parameters
./myeffect
# Output: [ -group-param 0..1 ] ... infile outfile

# Process audio with parameters
./myeffect -gain-drive 0.7 -eq-freq 800 input.wav output.wav

# Spectral comparison across parameter sweep
for val in 0.3 0.5 0.7 0.9; do
  ./myeffect -gain-tight $val input.wav /tmp/out_$val.wav
  julia dipstik.jl /tmp/out_$val.wav --json | \
    jq '{tight: '$val', centroid: .frequency_domain.spectral_centroid}'
done

# Compare input vs output spectral balance
julia dipstik.jl input.wav --json | jq '.frequency_domain.top_peaks[:3]'
julia dipstik.jl output.wav --json | jq '.frequency_domain.top_peaks[:3]'
```

## Integration

Copy `dipstik.jl` to your project's test directory.

### For Humans: Add to CLAUDE.md

```markdown
## Audio Validation (dipstik)

The project includes `test/dipstik.jl` for audio validation.

### Quick Commands

\`\`\`bash
# Render and validate (pipeline, no temp files)
./render | julia test/dipstik.jl - --f32 --freqs=FREQ1,FREQ2 --strict

# Compare to golden reference
./render | julia test/dipstik.jl - --f32 --reference=test/golden.wav

# Test bypass/mute path
./render --bypass | julia test/dipstik.jl - --f32 --expect-silence
\`\`\`

### Exit Codes
- 0 = PASS
- 1 = FAIL

See the dipstik README for full documentation.
```

### For Agents: Add AGENTS.md

Copy `AGENTS.md` alongside the tool. This tells agents **how to reason** about audio issues, not just how to invoke the tool.

Key difference:
- `README.md` = Reference documentation (what flags exist)
- `AGENTS.md` = Reasoning instructions (when to use, how to interpret)

## Testing

dipstik is a test oracle, so it has its own smoke test. It synthesizes fixtures
(sine, silence, clipped, multi-partial decay) and checks status/exit codes:

```bash
./test/smoke.sh
```

## License

MIT
