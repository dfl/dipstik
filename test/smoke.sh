#!/usr/bin/env bash
# Smoke test for dipstik: exercises the tool against synthetic fixtures and
# checks status/exit codes. dipstik is a test oracle, so it needs its own tests.
#
#   ./test/smoke.sh          # runs everything, prints PASS/FAIL per case
set -u
cd "$(dirname "$0")/.."

DIP="julia --startup-file=no $PWD/dipstik.jl"
julia test/gen_fixtures.jl >/dev/null || { echo "fixture gen failed"; exit 1; }

pass=0; fail=0
# check <name> <expected_exit> <cmd...>
check() {
  local name="$1" want="$2"; shift 2
  local out; out="$("$@" 2>&1)"; local got=$?
  if [ "$got" -eq "$want" ]; then
    printf "  ok   %-40s (exit %d)\n" "$name" "$got"; pass=$((pass+1))
  else
    printf "  FAIL %-40s (exit %d, want %d)\n     %s\n" "$name" "$got" "$want" "$out"; fail=$((fail+1))
  fi
}

echo "dipstik smoke test"

# 440 Hz sine: present -> strict passes (exit 0)
check "sine 440 found (strict)"        0 $DIP test/sine_440.f32 --f32 --freqs=440 --strict
# Silence under --freqs --strict MUST fail (regression: used to silently pass)
check "silence fails strict 440"       1 $DIP test/silence.f32 --f32 --freqs=440 --strict
# Silence recognized by --expect-silence
check "silence expect-silence"         0 $DIP test/silence.f32 --f32 --expect-silence
# Clipped signal fails --assert-no-clip
check "clipped fails no-clip"          1 $DIP test/clipped.f32 --f32 --assert-no-clip
# Unknown flag is a usage error (exit 2), not a silent pass
check "unknown flag errors"            2 $DIP test/sine_440.f32 --f32 --assert-no-clipp
# Input errors exit 2, so CI can tell "no render" from "bad render"
check "missing file errors"            2 $DIP test/nope.f32 --f32
check "no input file errors"           2 $DIP --f32
check "missing reference errors"       2 $DIP test/sine_440w.wav --reference=test/nope.wav
check "compare needs two files"        2 $DIP --compare test/sine_440w.wav
# Empty stdin -> clean error, not a stack trace
check "empty stdin errors"             2 sh -c "printf '' | $DIP - --f32"
# Per-partial decay: 540 fast, 800 slow. 540 should decay quickly, 800 slowly.
check "partial 540 fast decay"         0 $DIP test/partials.f32 --f32 --assert-partial-decay=540:5:120
check "partial 800 slow decay"         0 $DIP test/partials.f32 --f32 --assert-partial-decay=800:150:1000
# 540 asserted to decay slowly -> should FAIL
check "partial 540 not slow (fails)"   1 $DIP test/partials.f32 --f32 --assert-partial-decay=540:300:900
# Spectral centroid: 440 Hz sine is narrowband, centroid sits near 440
check "centroid in band"               0 $DIP test/sine_440.f32 --f32 --assert-centroid=300:700
check "centroid out of band (fails)"   1 $DIP test/sine_440.f32 --f32 --assert-centroid=2000:5000
# Reference: identical file matches (time, level, centroid, peaks)
check "reference self matches"         0 $DIP test/sine_440w.wav --reference=test/sine_440w.wav
# Reference spectral: 440 vs 880 differ in peaks/centroid -> FAIL
check "reference spectral mismatch"    1 $DIP test/sine_440w.wav --reference=test/sine_880w.wav
# Cepstral pitch: 220 Hz harmonic tone -> f0 detected near 220
check "pitch in band (harmonic 220)"   0 $DIP test/harmonic_220.f32 --f32 --assert-pitch=205:235
check "pitch out of band (fails)"      1 $DIP test/harmonic_220.f32 --f32 --assert-pitch=400:500
# Cepstral distance: identical -> ~0 (passes); pitch-shifted -> larger (fails)
check "cepstral self ~0"               0 $DIP test/sine_440w.wav --reference=test/sine_440w.wav --assert-cepstral=0.05
check "cepstral shift fails"           1 $DIP test/sine_440w.wav --reference=test/sine_880w.wav --assert-cepstral=0.05

# Stereo: health checks run on every channel
check "stereo right clip fails no-clip"  1 $DIP test/stereo_rclip.wav --assert-no-clip
check "stereo opposite DC fails no-dc"   1 $DIP test/stereo_dc.wav --assert-no-dc=0.01
check "stereo clean passes no-clip/dc"   0 $DIP test/stereo_440_880.wav --assert-no-clip --assert-no-dc=0.01
check "stereo dead right warns (fail)"   1 $DIP test/stereo_rsilent.wav --warn-is-fail
check "stereo clean no warning"          0 $DIP test/stereo_440_880.wav --warn-is-fail
# Stereo: --channel picks the analysed signal (default mid)
check "channel left has 440"             0 $DIP test/stereo_440_880.wav --channel=left --freqs=440 --strict
check "channel left lacks 880"           1 $DIP test/stereo_440_880.wav --channel=left --freqs=880 --strict
check "channel right has 880"            0 $DIP test/stereo_440_880.wav --channel=right --freqs=880 --strict
check "channel mid has both"             0 $DIP test/stereo_440_880.wav --freqs=440,880 --strict
check "channel side of dual-mono silent" 0 $DIP test/stereo_dualmono.wav --channel=side --expect-silence --assert-rms=0:0.001
check "bad channel is usage error"       2 $DIP test/stereo_440_880.wav --channel=centre
check "reference uses same channel"      0 $DIP test/sine_880w.wav --reference=test/stereo_440_880.wav --channel=right --assert-cepstral=0.05
check "json lists channels"              0 sh -c "$DIP test/stereo_rclip.wav --json | grep -q '\"n_channels\": 2'"

# Reference info in JSON: the cepstral distance is reported without asserting it
check "json reports cepstral distance"   0 sh -c "$DIP test/sine_440w.wav --reference=test/sine_880w.wav --json | grep -q '\"cepstral_distance\": 0\.[0-9]'"
check "json reference null without ref"  0 sh -c "$DIP test/sine_440w.wav --json | grep -q '\"reference\": null'"

# Plots
PD=$(mktemp -d)
check "plot stft+wave numbered"          0 sh -c "$DIP plot stft,wave --out-dir=$PD --numbered test/sine_440w.wav test/stereo_440_880.wav@0.1 --f0=440 --zoom=0.02@0.1 && test -s $PD/01-stft.png && test -s $PD/02-wave.png"
check "plot single --out"                0 sh -c "$DIP plot stft --out=$PD/x.png test/sine_440w.wav --len=0.3 --win=10 --channel=right && test -s $PD/x.png"
check "plot run from another dir"        0 sh -c "cd / && $DIP plot wave --out=$PD/y.png $PWD/test/sine_440w.wav >/dev/null"
check "plot unknown kind is usage error" 2 $DIP plot spectro --out=$PD/z.png test/sine_440w.wav
check "plot --out with two kinds errors" 2 $DIP plot stft,wave --out=$PD/z.png test/sine_440w.wav
check "plot missing file errors"         2 $DIP plot stft --out=$PD/z.png test/nope.wav
check "plot diff,ltas,env"               0 sh -c "$DIP plot diff,ltas,env --out-dir=$PD --numbered test/sine_440w.wav test/stereo_440_880.wav --f0=440 && test -s $PD/03-diff.png && test -s $PD/04-ltas.png && test -s $PD/05-env.png"
check "plot env without f0 errors"       2 $DIP plot env --out=$PD/z.png test/sine_440w.wav
check "plot diff with one file errors"   2 $DIP plot diff --out=$PD/z.png test/sine_440w.wav
check "plot residual"                    0 sh -c "$DIP plot residual --out=$PD/r.png test/sine_440w.wav test/sine_440w.wav test/stereo_440_880.wav && test -s $PD/r.png"
check "plot residual with one file errors" 2 $DIP plot residual --out=$PD/z.png test/sine_440w.wav
check "plot changes"                     0 sh -c "$DIP plot changes --out=$PD/c.png test/sine_440w.wav test/sine_880w.wav && test -s $PD/c.png"
check "plot --out creates the folder"    0 sh -c "$DIP plot wave --out=$PD/new/dir/w.png test/sine_440w.wav && test -s $PD/new/dir/w.png"
check "plot --axes-dir writes time axes" 0 sh -c "$DIP plot stft --out-dir=$PD/ax --axes-dir=$PD/ax/axes test/sine_440w.wav test/sine_880w.wav && grep -q '\"t1\"' $PD/ax/axes/stft.png.json"

# layers: registered images, changes, residue audio, JSON for a page
check "layers writes json, images, residue" 0 sh -c "$DIP layers --out-dir=$PD/L test/sine_440w.wav test/sine_880w.wav && test -s $PD/L/sine_440w.png && test -s $PD/L/changes-sine_880w.png && test -s $PD/L/sine_880w-lacks.wav && test -s $PD/L/changes-sine_880w-lacks.png && test -s $PD/L/changes-sine_880w-adds.png && test -s $PD/L/sine_880w-both.wav && test -s $PD/L/changes-sine_880w-both.png && grep -q '\"change_shares\"' $PD/L/layers.json"
check "layers on a copy gives a sample residual" 0 sh -c "$DIP layers --out-dir=$PD/L2 test/sine_440w.wav test/sine_440w.wav && grep -q '\"kind\": \"sample\"' $PD/L2/layers.json"
check "layers needs --out-dir"           2 $DIP layers test/sine_440w.wav
check "analysis unit tests"              0 julia --startup-file=no --project=$PWD $PWD/test/analysis_test.jl
rm -rf "$PD"

echo "----"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
