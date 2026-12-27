# Unit tests for src/analysis.jl on synthetic signals with known answers.
#   julia --startup-file=no --project=. test/analysis_test.jl
pushfirst!(LOAD_PATH, joinpath(@__DIR__, ".."))
using Test, Statistics
include(joinpath(@__DIR__, "..", "src", "analysis.jl"))

const SR = 48000.0
tt(d) = collect(0:round(Int, d * SR)-1) ./ SR

# Harmonic tone with a formant: harmonic k of f0 has amplitude from a smooth envelope.
formant_db(f) = -12 * log2(1 + (f / 1500)^2)   # -12 dB per octave above 1.5 kHz
function harmonic_tone(f0, d; nh=40)
    t = tt(d); x = zeros(length(t))
    for k in 1:nh
        f = k * f0; f < SR / 2 || break
        x .+= 10^(formant_db(f) / 20) .* sin.(2π * f .* t .+ k)
    end
    x ./ maximum(abs, x) .* 0.5
end

@testset "stft_db" begin
    t, f, d = stft_db(0.5 .* sin.(2π * 1000 .* tt(0.5)), SR, 30)
    @test maximum(d) == 0
    @test abs(f[argmax(vec(maximum(d, dims=1)))] - 1000) < 10
    @test t[end] <= 0.5 + 0.03
end

@testset "ltas gates silent frames" begin
    x = vcat(harmonic_tone(200, 1.0), zeros(round(Int, 2SR)))
    f, L = ltas_db(x, SR)
    f2, L2 = ltas_db(harmonic_tone(200, 1.0), SR)
    i = argmin(abs.(f .- 200))
    @test abs(L[i] - L2[i]) < 1.0   # silence did not pull the average down
end

@testset "true envelope follows the formant" begin
    f0 = 150.0
    f, L = ltas_db(harmonic_tone(f0, 1.0), SR)
    E = true_envelope(L, envelope_order(SR, f0))
    # envelope shape between harmonics 2 and 30 matches the formant within 2 dB (after level offset)
    ks = 2:30
    got = [E[argmin(abs.(f .- k * f0))] for k in ks]
    want = formant_db.(ks .* f0)
    @test maximum(abs.((got .- mean(got)) .- (want .- mean(want)))) < 2.0
    @test all(E .>= L .- 0.5)   # an upper envelope: never far below the spectrum
end

@testset "align_lag recovers a delay" begin
    x = harmonic_tone(220, 1.0) .* exp.(-tt(1.0) ./ 0.3)
    x[1:2400] .= 0; x[2401:2401+240] .*= range(0, 1, length=241)
    for d in (-0.0371, 0.0, 0.1234)
        n = round(Int, d * SR)
        y = n >= 0 ? vcat(zeros(n), x)[1:length(x)] : vcat(x[1-n:end], zeros(-n))
        @test abs(align_lag(x, y, SR) - n) <= 2
    end
end

@testset "harmonic tracks and decay rates" begin
    t = tt(1.0)
    x = 0.5 .* exp.(-t ./ 0.05) .* sin.(2π * 540 .* t) .+ 0.5 .* exp.(-t ./ 0.4) .* sin.(2π * 1080 .* t)
    tr, L = harmonic_tracks(x, SR, 540.0; nh=2)
    @test size(L) == (length(tr), 2)
    r = decay_rates(tr, L)
    @test isapprox(r[1], -20 / log(10) / 0.05, rtol=0.1)   # -173.7 dB/s
    @test isapprox(r[2], -20 / log(10) / 0.4, rtol=0.1)    # -21.7 dB/s
end

@testset "harmonic tracks follow vibrato within tolerance" begin
    t = tt(1.0)
    ph = 2π .* cumsum(300 .* 2 .^ (30 / 1200 .* sin.(2π * 5 .* t))) ./ SR   # +-30 cents at 5 Hz
    x = 0.5 .* sin.(ph)
    tr, L = harmonic_tracks(x, SR, 300.0; nh=1, tol_cents=50)
    @test std(L[5:end-5, 1]) < 1.0   # level stays put while the pitch moves
end

@testset "log grid" begin
    f = collect(range(0, SR / 2, length=4097)); d = zeros(Float32, 3, 4097)
    lf, ld = log_grid(f, d, 30.0, SR / 2, 100)
    @test length(lf) == 100 && size(ld) == (3, 100)
    @test issorted(lf)
end

@testset "residual_stats" begin
    x = 0.5 .* sin.(2π * 440 .* tt(0.5))
    r = residual_stats(x, x, SR)
    @test r.identical && r.lag == 0
    y = vcat(zeros(37), x .+ 1e-3 .* sin.(2π * 3000 .* tt(0.5)))[1:length(x)]
    r = residual_stats(x, y, SR)
    @test r.lag == 37
    @test r.corr > 0.99
    @test isapprox(r.rms_db, 20 * log10(1e-3 / 0.5), atol=1.5)   # -54 dB re x
end
