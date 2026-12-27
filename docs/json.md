# JSON output (schema 1.2)

`--json` prints one object. Every field is always present; arrays may be empty and values may
be `null`:

- `score` is `null` without `--score`, `ffmpeg` is `null` without `--ffmpeg`
- `decay_time_ms` / `signal_end_ms` are `null` when no decay or end is found
- a `NOT_FOUND` frequency has `null` `found_hz`, `diff_hz` and `mag_db`
- `partial_tracking` is empty unless `--partials` or `--assert-partial-decay` is used
- `channels` is empty for mono input
- `reference` is `null` without `--reference`

Fields are only ever added. A breaking change bumps `schema_version`. 1.1 added
`n_channels`, `channel` and `channels`; 1.2 added `reference`.

```json
{
  "status": "PASS",
  "schema_version": "1.2",
  "file": "output.wav",
  "summary": "OK: 131Hz(+0.0dB) 261Hz(-6.8dB) peak=-0.4dB",
  "score": 0.989637,
  "ffmpeg": null,
  "n_channels": 2,
  "channel": "mid",
  "channels": [
    {"name": "left",  "peak_db": -0.43, "rms": 0.18, "rms_db": -15.0, "dc_offset": 6.4e-06, "n_clipped": 0},
    {"name": "right", "peak_db": -0.51, "rms": 0.17, "rms_db": -15.3, "dc_offset": 5.9e-06, "n_clipped": 0}
  ],
  "reference": {"file": "golden.wav", "sample_rate": 48000, "cepstral_distance": 0.0272, "peak_db": -17.8, "rms_db": -31.2},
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
    {"expected_hz": 999, "found_hz": null, "diff_hz": null, "mag_db": null, "status": "NOT_FOUND"}
  ],
  "partial_tracking": [
    {"freq_hz": 540, "present": true, "peak_time_ms": 12, "decay_time_ms": 116}
  ],
  "problems": [
    {"type": "dc_offset", "message": "DC offset (left): 0.0203", "diagnostic": "check highpass filter or integration"}
  ],
  "assertion_failures": [
    {"assertion": "assert_peak", "expected": [-60, -40], "actual": -0.428983, "message": "peak -0.4dB not in -60:-40"}
  ]
}
```

## Top level

| Field | Type | Notes |
|---|---|---|
| `status` | string | `"PASS"`, `"WARN"` or `"FAIL"` |
| `schema_version` | string | `"1.2"` |
| `file` | string | input path, or `"-"` for stdin |
| `summary` | string | the one-line summary |
| `score` | number or null | 0.0-1.0; `null` unless `--score` |
| `ffmpeg` | object or null | `null` unless `--ffmpeg` |
| `n_channels` | integer | channels in the input |
| `channel` | string | analysed signal: `"mono"`, or the `--channel` choice |
| `channels[]` | array | per-channel health (below); empty for mono |
| `reference` | object or null | with `--reference`: `file`, `sample_rate`, `cepstral_distance` (always computed when the sample rates match, `null` otherwise), and the reference's `peak_db` and `rms_db` |

## `channels[]`

`{ "name", "peak_db", "rms", "rms_db", "dc_offset", "n_clipped" }`. `name` is `"left"`,
`"right"`, then `"ch3"`, `"ch4"`, ...

## `time_domain` (the analysed signal)

| Field | Type | Notes |
|---|---|---|
| `peak_db` | number | peak level, dBFS |
| `peak_amplitude` | number | peak sample, linear, signed |
| `peak_time_ms` | number | time of the peak sample |
| `attack_time_ms` | number | first sample above 1% of the peak |
| `decay_time_ms` | number or null | envelope peak to -20 dB |
| `signal_end_ms` | number or null | time from file start the signal falls below -60 dB |
| `rms`, `rms_db` | number | RMS, linear and dBFS |
| `dc_offset` | number | mean sample value |
| `n_clipped` | integer | samples at or above 0.999 |

## `frequency_domain`

| Field | Type | Notes |
|---|---|---|
| `spectral_centroid` | number | Hz |
| `pitch_hz` | number or null | cepstral f0; `null` for a pure tone, noise, or inharmonic input |
| `timbre` | number[] | 24 low-quefrency cepstral coefficients (gain-independent fingerprint) |
| `top_peaks[]` | array | `{ "freq_hz", "mag_db" }`, loudest first |

## Other arrays

- `frequency_verification[]` (with `--freqs`): `{ "expected_hz", "found_hz", "diff_hz", "mag_db", "status" }`
- `partial_tracking[]`: `{ "freq_hz", "present", "peak_time_ms", "decay_time_ms" }`; `decay_time_ms` is `null` if the partial never falls 20 dB below its own peak, `present` is `false` if it has no energy
- `problems[]`: `{ "type", "message", "diagnostic" }`
- `assertion_failures[]`: `{ "assertion", "expected", "actual", "message" }`; `actual` may be `null`

## Enums

- `status`: `"PASS"`, `"WARN"`, `"FAIL"`
- `problems[].type`: `"dc_offset"`, `"clipping"`, `"silence"`, `"long_decay"`
- `frequency_verification[].status`: `"FOUND"`, `"NOT_FOUND"`
