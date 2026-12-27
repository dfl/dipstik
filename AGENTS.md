# dipstik Agent Instructions

You have access to the tool `dipstik` (dipstik.jl) for validating audio output from DSP code.

## When to Use

- **Always** run dipstik after modifying audio code
- **Always** run dipstik before declaring a task complete
- Use it to validate renders, compare outputs, and diagnose issues

## How to Invoke

```bash
# Pipeline mode (preferred - no temp files)
./render | julia dipstik.jl - --f32 --freqs=EXPECTED_FREQS --strict

# File mode
julia dipstik.jl output.wav --freqs=EXPECTED_FREQS --strict
```

## Interpreting Results

### Exit Codes

| Code | Meaning | Action |
|------|---------|--------|
| 0 | PASS | Continue |
| 1 | FAIL | Fix the issue before proceeding |
| 2 | Could not run (bad flag, missing or empty input) | Fix the command or the renderer |

### Status Values (in JSON)

| Status | Meaning |
|--------|---------|
| `PASS` | All checks passed |
| `WARN` | Problems detected but no assertion failures |
| `FAIL` | One or more assertions failed |

Use `--warn-is-fail` when any audio smell is unacceptable.

### Problem Types → Code Issues

| `problems[].type` | Likely Code Issue |
|-------------------|-------------------|
| `dc_offset` | Missing highpass filter, integration accumulating, feedback loop |
| `clipping` | Output gain too high, saturation not bounded |
| `silence` | Signal not reaching output, oscillator not running, trigger not firing |
| `long_decay` | Envelope not closing, gate not working, feedback sustaining |

### Missing Frequencies

If `frequency_verification[].status == "NOT_FOUND"`:
- Oscillator not running at that frequency
- Filter cutting the frequency
- Wrong tuning / sample rate mismatch

## Decision Rules

1. If `status == "FAIL"`: The change broke something. Investigate `assertion_failures`.

2. If `status == "WARN"`: Audio smells detected. Check `problems` array. Consider if acceptable.

3. If `status == "PASS"`: Audio is healthy. Proceed.

4. If `score < 0.8` (when using `--score`): Quality degraded. Investigate even if passing.

## Optimization Loops

When tuning parameters, use `--score` to get a scalar quality metric:

```bash
./render --param=VALUE | julia dipstik.jl - --f32 --freqs=540,800 --score --json
```

Parse `score` (0.0-1.0) to hill-climb toward better audio behavior.

## Testing Bypass/Mute States

```bash
./render --bypass | julia dipstik.jl - --f32 --expect-silence
```

This asserts the output is near-zero (RMS < 0.001, peak < 0.01).

## JSON

Every field is always present (values may be `null`). Field by field: [docs/json.md](docs/json.md).
Check `status`, then `assertion_failures`, then `problems`; for stereo, `channels` names the
channel at fault.

## Key Flags

| Flag | Use When |
|------|----------|
| `--strict` | Frequencies must be present |
| `--warn-is-fail` | Any warning should fail CI |
| `--expect-silence` | Testing bypass/mute paths |
| `--score` | Optimizing parameters |
| `--reference=file.wav` | Regression testing against golden |

## Stereo

Stereo WAVs: DC, clipping and silence are checked per channel (`channels` in the JSON);
the analysis runs on `--channel=mid` by default (`left|right|mid|side`), reference included.
Use `--channel=left`/`right` when one side carries the instrument and the other the room.

## Comparing with a reference: look, then measure

When the job is to make a model sound like a recording (or one variant like another), a
passing check is not enough and a distance is not a diagnosis. Plot first, open the PNG, and
write down what differs with times, frequencies and dB before changing anything:

```bash
julia dipstik.jl plot stft,wave,diff,ltas --out-dir=plots --numbered rec.wav@12.3 model.wav --len=1.5 --f0=293.7
```

- `stft` first: partials, noise, attack, decay. `diff` shows where the change landed,
  `changes` what the model adds and lacks at full resolution (its legend gives shares and
  bands), `ltas` answers body / EQ questions, `env --f0=...` answers decay questions.
- Re-plot the same view after every change. A metric on one band can improve while another
  band gets worse, and only the picture shows it.
- Cepstral distances (JSON `reference.cepstral_distance`) can rise while the picture gets
  closer. Report both when they disagree.

Details and examples: [docs/plots.md](docs/plots.md).

