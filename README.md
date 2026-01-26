# dipstik

Audio assertions for DSP development. Pipe in samples, get pass/fail + diagnostics.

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

**Exit codes**: 0 = PASS, 1 = FAIL

## Options

| Option | Description |
|--------|-------------|
| `--verbose` | Full analysis output |
| `--json` | Structured JSON output |
| `--score` | Include quality score (0.0-1.0) |
| `--f32` | Raw 32-bit float input |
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

### Assertions

| Option | Fails when |
|--------|------------|
| `--assert-decay=a:b` | Decay time outside range (ms) |
| `--assert-end=a:b` | End time outside range (ms) |
| `--assert-peak=a:b` | Peak outside range (dBFS) |
| `--assert-no-dc=N` | DC offset exceeds threshold |
| `--assert-no-clip` | Any clipping detected |
| `--assert-rms=a:b` | RMS outside range (linear) |

### Reference Comparison

| Option | Description |
|--------|-------------|
| `--reference=file` | Compare against golden reference |
| `--tolerance=N` | Max % deviation (default: 10) |

## Auto-Detected Problems

| Problem | Diagnostic |
|---------|------------|
| `dc_offset` | Check highpass filter or integration |
| `clipping` | Reduce output level |
| `silence` | Signal not reaching output |
| `long_decay` | Envelope not closing |

## JSON Schema (v1.0)

All fields always present. Values may be `null`.

```json
{
  "schema_version": "1.0",
  "status": "PASS",
  "score": 0.95,
  "summary": "OK: ...",
  "time_domain": {
    "peak_db": -5.9,
    "decay_time_ms": 44,
    "signal_end_ms": 429,
    "dc_offset": 0.0,
    "n_clipped": 0,
    "rms": 0.023
  },
  "frequency_domain": {
    "spectral_centroid": 1018,
    "top_peaks": [{"freq_hz": 803, "mag_db": 0}]
  },
  "frequency_verification": [
    {"expected_hz": 540, "found_hz": 542, "status": "FOUND"}
  ],
  "problems": [],
  "assertion_failures": []
}
```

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

## License

MIT
