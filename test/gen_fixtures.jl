#!/usr/bin/env julia
# Generate test fixtures for the smoke test. Mono, 44100 Hz.
using WAV
const SR = 44100
dir = @__DIR__

writef32(name, samples) = write(joinpath(dir, name), Vector{Float32}(samples))
writewav(name, samples) = wavwrite(Float64.(samples), joinpath(dir, name), Fs=SR)

t(n) = (0:n-1) ./ SR
n_half = SR ÷ 2                       # 0.5 s
n_one  = SR                           # 1.0 s

# 1. Steady 440 Hz sine at -6 dBFS (amp 0.5)
writef32("sine_440.f32", 0.5 .* sin.(2π * 440 .* t(n_half)))

# 2. Digital silence
writef32("silence.f32", zeros(n_half))

# 3. Clipped: 440 Hz at amp 1.5, hard-clipped to +/-1.0
writef32("clipped.f32", clamp.(1.5 .* sin.(2π * 440 .* t(n_half)), -1.0, 1.0))

# 4. Two partials with different decays: 540 Hz fast (tau 0.05s),
#    800 Hz slow (tau 0.4s), over 1 s.
tt = t(n_one)
fast = 0.5 .* exp.(-tt ./ 0.05) .* sin.(2π * 540 .* tt)
slow = 0.5 .* exp.(-tt ./ 0.40) .* sin.(2π * 800 .* tt)
writef32("partials.f32", fast .+ slow)

# Harmonic tone: 220 Hz fundamental + 5 harmonics. Cepstral pitch should find
# 220 Hz from the harmonic spacing (a pure sine has no harmonics, so no f0 peak).
harm = zeros(n_half)
for h in 1:6
    harm .+= (0.5 / h) .* sin.(2π * 220.0 * h .* t(n_half))
end
writef32("harmonic_220.f32", 0.4 .* harm ./ maximum(abs, harm))

# WAV fixtures for reference-comparison tests (--reference reads WAV).
writewav("sine_440w.wav", 0.5 .* sin.(2π * 440 .* t(n_half)))
writewav("sine_880w.wav", 0.5 .* sin.(2π * 880 .* t(n_half)))

println("wrote fixtures to $dir")

# Stereo fixtures (WAV, columns = L, R). The faults sit in one channel or cancel
# in the mid, so a left-only or downmix-only check passes them.
s440 = 0.5 .* sin.(2π * 440 .* t(n_half))
s880 = 0.5 .* sin.(2π * 880 .* t(n_half))
# Right channel clips, left is clean.
writewav("stereo_rclip.wav", hcat(s440, clamp.(1.5 .* sin.(2π * 440 .* t(n_half)), -1.0, 1.0)))
# Opposite DC in L and R: cancels in the mid.
writewav("stereo_dc.wav", hcat(s440 .+ 0.05, s440 .- 0.05))
# L = 440, R = 880, both clean.
writewav("stereo_440_880.wav", hcat(s440, s880))
# Right channel dead.
writewav("stereo_rsilent.wav", hcat(s440, zeros(n_half)))
# Dual mono: side is exactly silent.
writewav("stereo_dualmono.wav", hcat(s440, s440))
