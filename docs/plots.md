# Plots

```bash
julia dipstik.jl plot <kind[,kind..]> (--out=FILE | --out-dir=DIR [--numbered]) file[@t0] ...
```

Files are drawn in the order given; put the reference (the recording) first, because `diff`
and `ltas` compare every other file with the first one. `@t0` is where that file's window
starts, in seconds, so the same event can be lined up in each. The label is the file name
without extension. Several kinds in one call share the startup cost (CairoMakie loads in
about 4 s); the checks never load it.

`--numbered` names the files `01-stft.png` ... `07-changes.png`, in the order you would usually
look at them. Stereo files are drawn from `--channel` (default `mid`).

| Option | Used by | Meaning |
|---|---|---|
| `--len=S` | all | seconds from each t0 (default: to the end) |
| `--win=30` | stft, diff | STFT window in ms: 5-10 for clicks and attacks, 20-30 for fast notes, 60+ to see single partials of a low tone |
| `--fmax=5000` | stft | top of the linear panel, Hz |
| `--floor=65` | stft, diff, env | dB range shown below the loudest point |
| `--f0=HZ[,HZ..]` | stft, ltas, env | fundamental, one per file (the last repeats) |
| `--zoom=LEN@T` | wave | add a zoomed column, LEN seconds from T |
| `--range=20` | diff | colour range, +-dB |
| `--no-align` | diff | skip the cross-correlation alignment |
| `--nh=6` | env | number of harmonics |
| `--dead=3` | changes | differences within +-dB count as "same" |
| `--axes-dir=DIR` | all | also write `DIR/<image>.json`: pixel box and time range of each time axis, so a page can draw a playhead over the PNG |

The examples below come from two synthetic notes made by `docs/make_examples.jl`: a "ref" at
220 Hz with a formant near 1.2 kHz and a little noise, and a "model" that starts 15 ms late,
is brighter (formant near 2 kHz), has a third harmonic that rings longer, and no noise.

## stft: side-by-side spectrogram

![stft](img/stft.png)

One column per file, same dB scale, each file 0 dB at its own loudest bin. Linear frequency on
top (in harmonics when `--f0` is given), log frequency below. This is the first plot to open:
partial structure, noise between partials, the attack, ringing and decay all show here, and
most scalar metrics miss at least one of them.

Here: the model's upper harmonics start stronger (brighter), and its 3rd harmonic is still
going at 1.5 s while the reference's has faded.

## wave: stacked waveforms

![wave](img/wave.png)

Waveforms on one time axis and one amplitude scale, reference on top, with the 10 ms RMS
level in dB in orange (right axis, 60 dB range). For level, attack shape, cut-offs and
timing. `--zoom` adds a close-up column; the grey band on the left marks where it is.

Here: the zoom shows the model starting 15 ms late with the same waveform shape.

## diff: where the files differ

![diff](img/diff.png)

Each file minus the first, in dB: red where it is louder than the reference, blue where it is
quieter. Before subtracting, each file is shifted to line up with the reference
(cross-correlation of the RMS envelopes, refined on the waveform when the two really
correlate) and gain-matched on loud frames. Power is averaged into 1/12-octave cells; grey
cells are below the floor in both files. The title gives the shift and the gain. The lower
panel is the median difference per frequency, over the frames where the cell has data.

Use it to find *where* in time and frequency a change landed, then go back to `stft` to see
*what* it is. Fine detail between partials is noisy by nature when comparing a recording
with a model; trust broad red or blue regions, not single cells.

Here: the shift is found as 15.0 ms; the 3rd harmonic (660 Hz) turns red over time (it decays
more slowly), and the upper harmonics are red from the start, rising with frequency (brighter).

## ltas: spectral envelope

![ltas](img/ltas.png)

The long-term average spectrum of each file (thin; frames more than 35 dB below the loudest
are skipped) and its true envelope (thick: iterative cepstral smoothing that rides on the
harmonic peaks, lifter at half the period of f0). The envelope is drawn from 0.8 f0 up,
because below the fundamental there are no harmonics to follow. Curves are offset so the
envelopes agree on average over 200-2000 Hz. The lower panel is each envelope minus the first.

For "is the body, brightness or EQ right?" questions. If the difference curve is the same
for several notes, it is a body or EQ issue and can be fixed with a filter. If it changes from
note to note, it comes from the excitation or the string (pluck point, bow, losses), and EQ
would only hide it. When `--f0` is missing, the cepstral pitch of each file is used and the
legend says "estimated".

Here: the model is up to 14 dB brighter towards 5 kHz; the reference's noise floor (about
-72 dB) shows above the last harmonic, and the noise-free model drops out of the plot there.

## env: harmonic levels over time

![env](img/env.png)

The level of harmonics 1 to `--nh` over time (60 ms window, 10 ms hop; per frame, the peak
within +-40 cents of k f0, so vibrato does not change the reading). Colour is the harmonic,
line style is the file. Needs `--f0`. The table below gives each harmonic's decay rate in
dB/s, fitted from its peak while it stays within 45 dB of it. The rates are meaningful for a
single note; across a phrase they fit whatever note happens to hold the peak.

For decay and level questions: which partial rings too long, which starts too loud.

Here: h3 decays at -14 dB/s in the model against -35 dB/s in the reference; every other
harmonic agrees.

## residual: what changed, sample by sample

![residual](img/residual.png)

Each file minus the first, sample by sample, after alignment and **without** gain matching (a
level change is a real difference here). Top: the residual waveform. Below: its STFT in dB
relative to the first file's loudest bin, so the colours say how far below the signal the
difference sits. The title gives the shift in samples, the residual RMS and peak in dB
relative to the first file, and the waveform correlation.

Only meaningful for two renders that should be (nearly) identical: a refactor, a bug fix, an
optimisation, a change of sample format. A recording and a model never line up in phase, so
for them use `diff`; the title says so when the correlation is below 0.9.

Here: the reference stored as 16-bit. The residual is quantisation noise at about half a
16-bit step, flat across the spectrum, and correlation 1.00000. "bit-identical after the
shift" is printed when nothing changed at all.

## changes: what each file adds and lacks, cell by cell

![changes](img/changes.png)

Each file against the first on one time/frequency grid, after the same alignment and gain match
as `diff`, but at full resolution (no 1/12-octave averaging), so partial positions, vibrato,
onsets and the noise between partials keep their shape. Every cell gets one of five colours,
with brightness following the level:

| colour | category | meaning |
|---|---|---|
| strong orange | adds | energy where the first file has almost none (within 10 dB of the floor) |
| light orange | louder | louder than the first file by more than `--dead` dB |
| grey | same | within +-`--dead` dB (default 3) |
| light blue | quieter | quieter by more than `--dead` dB |
| strong blue | lacks | the first file has energy here that this file almost lacks |

The names follow the spectrogram comparison in nih-faust-jit. The colours are one scale: blue
on the first file's side, orange on the other's, light for the milder categories, grey in the
middle, so the eye reads "which side" first and "how much" second. The
legend gives each category's share of the sounding cells and the frequency band holding the
middle half of it.

Here: the model's third harmonic (660 Hz) is louder from 0.1 s on (light orange) and keeps ringing
after the reference's has died away, so it turns strong orange ("adds") from about 1.45 s. Its brighter
formant adds upper harmonics (strong orange, 1-6 kHz) in the first 0.3 s. The fundamental and the
low harmonics are grey: unchanged within 3 dB. The reference's noise is below the -65 dB floor,
so it does not show as "lacks". Cells outside the overlap (the 15 ms shift pads the end) are
left out.

The same grid drives `dipstik.jl layers` ([layers.md](layers.md)), which writes the images and
residue audio for an interactive A/B page.

