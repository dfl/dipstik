# layers

```bash
julia dipstik.jl layers --out-dir=DIR first.wav other.wav[@t0] ... [--win=30 --floor=65 --dead=3]
```

Writes what an interactive A/B page needs to switch between files in place: every file aligned
to the first, gain-matched, and drawn on one time/frequency grid with one dB scale, so the
images line up pixel for pixel. Loads no CairoMakie (about 1 s to start). soundcheck runs it on
every `soundcheck plot` with two or more files and builds its Compare panel from the output.

| File | What |
|---|---|
| `<label>.png` | each file, magma, 0 dB = the first file's loudest cell; columns = time, rows = log frequency, high at the top, no axes |
| `changes-<label>.png` | each later file against the first, in the five categories of the `changes` plot ([plots.md](plots.md)) |
| `<label>-residual.wav` | if the file correlates > 0.9 with the first (two renders of one score): the sample-by-sample difference, raised to -1 dBFS peak |
| `<label>-lacks.wav`, `-adds.wav`, `-both.wav` | otherwise: spectral residue (46 ms STFT). "lacks" keeps the first file's energy where it exceeds this file's, "adds" the reverse, "both" is their sum; all raised by the same gain, loudest to -3 dBFS peak |
| `changes-<label>-lacks.png`, `-adds.png`, `-both.png` (or `-residual.png`) | the changes picture with only what that residue file contains kept bright (lacks: lacks + quieter; adds: adds + louder; both: every change), the rest faint |
| `layers.json` | everything a page needs to map pixels and time (below) |

Residue audio is 24-bit PCM, so every browser plays it.

## layers.json

| Field | Meaning |
|---|---|
| `base` | label of the first file |
| `duration`, `sample_rate` | of the first file |
| `hop_s`, `n_frames` | image column `k` (from 0) starts at `k * hop_s` seconds in the first file's time |
| `f_min`, `f_max`, `n_rows`, `scale` | image rows are log-spaced from `f_min` (bottom) to `f_max` (top) |
| `floor_db`, `dead_db`, `win_ms` | the settings used |
| `colors` | hex colour of each changes category |
| `files[]` | per file: `label`, `image`, `changes`, `lag_s`, `gain_db`, `t0`, `change_shares`, `residue` |

`lag_s` is positive when the file is late: time in the file = time in the first file + `lag_s`.
`gain_db` is the gain that matched it to the first file. `change_shares[cat]` holds `share` (of
the sounding cells) and `band_hz` (the band holding the middle half of that category's cells).
`residue` holds `kind` (`sample` or `spectral`), `corr`, `gain_db` (how much the residue was
raised) and `files[]` with `name`, `file` and `image` (the highlighted changes picture).
