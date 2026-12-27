# Regenerates the example plots in docs/img from two synthetic notes:
#   julia --startup-file=no --project=. docs/make_examples.jl
# "ref": 220 Hz, formant near 1.2 kHz, upper partials die faster, a little noise.
# "model": the same note 15 ms late, brighter (formant near 2 kHz), h3 rings longer, no noise.
using WAV
const SR = 48000
t = collect(0:round(Int, 1.6SR)-1) ./ SR
function note(; formant, delay=0.0, h3tau=0.25, noise=0.0, seed=1)
    x = zeros(length(t))
    for k in 1:30
        f = 220k; f < SR / 2 || break
        amp = 10^((-12 * log2(1 + (f / formant)^2)) / 20)
        tau = k == 3 ? h3tau : 0.9 / k^0.7
        tt = max.(t .- delay, 0)
        att = min.(tt ./ 0.01, 1.0)
        x .+= amp .* att .* exp.(-tt ./ tau) .* sin.(2π * f .* tt .+ k) .* (t .>= delay)
    end
    s = UInt32(seed); r = zeros(length(t))
    for i in eachindex(r)   # tiny LCG so the example needs no Random dependency
        s = s * UInt32(1664525) + UInt32(1013904223); r[i] = Float64(s) / typemax(UInt32) - 0.5
    end
    x .+= noise .* r .* exp.(-t ./ 0.6)
    x ./ maximum(abs, x) .* 0.5
end
dir = joinpath(@__DIR__, "img")
src = mktempdir()
ref = joinpath(src, "ref.wav"); model = joinpath(src, "model.wav")
wavwrite(note(formant=1200, noise=0.004), ref, Fs=SR)
wavwrite(note(formant=2000, delay=0.015, h3tau=0.6), model, Fs=SR)
# a "refactor" of ref that should not change the sound: the same note stored as 16-bit
wavwrite(note(formant=1200, noise=0.004), joinpath(src, "ref16.wav"), Fs=SR, nbits=16, compression=WAV.WAVE_FORMAT_PCM)
wavwrite(note(formant=1200, noise=0.004), ref, Fs=SR, nbits=32, compression=WAV.WAVE_FORMAT_IEEE_FLOAT)
dip = joinpath(@__DIR__, "..", "dipstik.jl")
run(`julia --startup-file=no $dip plot stft,wave,diff,ltas,env --out-dir=$dir ref.wav model.wav --f0=220 --win=40 --fmax=4000 --zoom=0.05@0.0` |> x -> setenv(x; dir=src))
run(setenv(`julia --startup-file=no $dip plot residual --out-dir=$dir ref.wav ref16.wav`; dir=src))
run(setenv(`julia --startup-file=no $dip plot changes --out-dir=$dir ref.wav model.wav --win=40`; dir=src))

