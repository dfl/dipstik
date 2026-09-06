#!/usr/bin/env bash
# Smoke test for dipstik: exercises the tool against synthetic fixtures and
# checks status/exit codes. dipstik is a test oracle, so it needs its own tests.
#
#   ./test/smoke.sh          # runs everything, prints PASS/FAIL per case
set -u
cd "$(dirname "$0")/.."

DIP="julia dipstik.jl"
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
# Missing file -> clean error exit 1
check "missing file errors"            1 $DIP test/nope.f32 --f32
# Empty stdin -> clean error, not a stack trace
check "empty stdin errors"             1 sh -c "printf '' | $DIP - --f32"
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

echo "----"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
