# Recipes

## After every build

```bash
./render | julia dipstik.jl - --f32 --sr=48000 --freqs=540,800 --strict --assert-no-clip --assert-no-dc=0.01
```

## Regression test against a golden render

```bash
./render | julia dipstik.jl - --f32 --reference=golden.wav --tolerance=5 --assert-cepstral=0.05
```

## Bypass and mute paths

```bash
./render --bypass | julia dipstik.jl - --f32 --expect-silence
```

## CI: no warnings allowed

```bash
./render | julia dipstik.jl - --f32 --freqs=540,800 --strict --warn-is-fail
```

## Parameter sweep with the score

```bash
for val in 0.1 0.2 0.3 0.4 0.5; do
  score=$(./render --param=$val | julia dipstik.jl - --f32 --score --json | jq .score)
  echo "$val: $score"
done
```

## Real recording vs model, one stage at a time

Cut the same event out of each (here the attack), bring them to the same pitch, then look
and measure. Measure two takes of the real instrument against each other first: that
distance is the floor to aim for.

```bash
julia dipstik.jl plot stft,wave,diff --out-dir=plots --numbered rec.wav@12.30 model.wav@0.50 --len=0.25 --win=8
julia dipstik.jl model_attack.wav --reference=rec_attack.wav --assert-cepstral=0.000001 --json | jq .
```

Julia starts slowly, so run several checks in parallel (about 6 at once).

## Faust

```bash
faust2sndfile myeffect.dsp
./myeffect                       # lists parameters: [ -group-param 0..1 ] ... infile outfile
mkdir -p sweep
for val in 0.3 0.5 0.7 0.9; do
  ./myeffect -gain-tight $val input.wav sweep/out_$val.wav
  julia dipstik.jl sweep/out_$val.wav --json | jq '{tight: '$val', centroid: .frequency_domain.spectral_centroid}'
done
julia dipstik.jl plot ltas --out=sweep/ltas.png input.wav sweep/out_*.wav
```

## Adding dipstik to a project

Clone it next to the project and call it by path, so the plots (in `src/`) and the Julia
project come along. The checks alone also work from a copied `dipstik.jl` if WAV and FFTW are
installed in the global Julia environment.

A section for the project's CLAUDE.md or README:

````markdown
## Audio checks (dipstik)

```bash
./render | julia ../dipstik/dipstik.jl - --f32 --freqs=FREQ1,FREQ2 --strict    # after every change
./render | julia ../dipstik/dipstik.jl - --f32 --reference=test/golden.wav      # regression
julia ../dipstik/dipstik.jl plot stft,diff --out-dir=plots ref.wav out.wav       # where it differs
```

Exit 0 = pass, 1 = fail. Full docs: ../dipstik/README.md
````

Copy or link `AGENTS.md` too: the README says what the flags do, AGENTS.md says when to run
it and how to act on the result.
