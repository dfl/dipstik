# dipstik analysis functions: signal in, numbers out. No global sample rate, no file paths.
# Ported from rangiin_re/tools where noted; each has a test in test/analysis_test.jl.

using FFTW, Statistics

hann(n) = 0.5 .- 0.5 .* cos.(2π .* (0:n-1) ./ n)

# Hann-windowed STFT in dB, 0 dB at the loudest bin; hop = N/16 (as stft_ab.py).
# Returns frame times (s), bin frequencies (Hz), dB matrix [frame, bin].
function stft_db(x, sr, win_ms; hop_div=16, nfft_min=8192, normalize=true)
    n = max(32, round(Int, win_ms * sr / 1000))
    hop = max(1, n ÷ hop_div)
    nfft = max(nfft_min, nextpow(2, n))
    w = hann(n)
    xp = vcat(zeros(n ÷ 2), x, zeros(n))
    nfr = max(1, (length(xp) - n) ÷ hop + 1)
    buf = zeros(nfft)
    p = plan_rfft(buf)
    d = Matrix{Float32}(undef, nfr, nfft ÷ 2 + 1)
    for k in 1:nfr
        fill!(buf, 0)
        s = (k - 1) * hop
        @views buf[1:n] .= xp[s+1:s+n] .* w
        d[k, :] .= 20 .* log10.(abs.(p * buf) .+ 1e-9)
    end
    normalize && (d .-= maximum(d))
    t = ((0:nfr-1) .* hop) ./ sr
    f = collect((0:nfft÷2) .* (sr / nfft))
    return collect(t), f, d
end

# Max-pool frames so a matrix has at most `cols` rows (keeps transients visible in an image).
function pool_frames(t, d, cols; op=maximum)
    step = max(1, ceil(Int, size(d, 1) / cols))
    step == 1 && return t, d
    idx = 1:step:size(d, 1)
    dd = reduce(vcat, [op(d[i:min(i + step - 1, end), :], dims=1) for i in idx])
    return t[idx], dd
end

# Resample bins onto a log-frequency grid. op=maximum keeps peaks (pictures);
# op=power_mean_db averages power (differences). Returns log10(centre Hz), matrix.
power_mean_db(v; dims) = 10 .* log10.(mean(10 .^ (v ./ 10), dims=dims) .+ 1e-30)
function log_grid(f, d, fmin, fmax, nbins; op=maximum)
    edges = exp.(range(log(fmin), log(fmax), length=nbins + 1))
    out = Matrix{Float32}(undef, size(d, 1), nbins)
    for j in 1:nbins
        lo = min(searchsortedfirst(f, edges[j]), length(f))
        hi = min(max(lo, searchsortedlast(f, edges[j+1])), length(f))
        out[:, j] = op(@view(d[:, lo:hi]), dims=2)
    end
    return log10.(sqrt.(edges[1:end-1] .* edges[2:end])), out
end

# RMS over frames within 35 dB of the loudest 10 ms frame (level of the sounding part).
function gated_rms(x, sr)
    _, e = env_db(x, sr)
    keep = e .> maximum(e) - 35
    sqrt(mean(10 .^ (e[keep] ./ 10)))
end

# 10 ms RMS envelope in dB (5 ms hop): frame centre times, dB.
function env_db(x, sr; win_ms=10.0, hop_ms=5.0)
    n = max(1, round(Int, win_ms * sr / 1000)); h = max(1, round(Int, hop_ms * sr / 1000))
    length(x) < n && return [0.0], [-120.0]
    starts = 1:h:length(x)-n+1
    e = [20 * log10(sqrt(sum(abs2, @view x[s:s+n-1]) / n) + 1e-12) for s in starts]
    return (collect(starts) .- 1 .+ n / 2) ./ sr, e
end

# Long-term average spectrum in dB, skipping frames more than thr_db below the loudest
# (rangiin_re true_env.ltas). Returns bin frequencies, dB.
function ltas_db(x, sr; nfft=4096, thr_db=-35.0)
    w = hann(nfft); hop = nfft ÷ 4
    starts = 1:hop:max(1, length(x) - nfft)
    length(x) < nfft && (x = vcat(x, zeros(nfft - length(x))))
    e = [10 * log10(mean(abs2, @view(x[s:s+nfft-1]) .* w) + 1e-20) for s in starts]
    keep = e .> maximum(e) + thr_db
    p = plan_rfft(zeros(nfft))
    P = zeros(nfft ÷ 2 + 1)
    for (s, k) in zip(starts, keep)
        k && (P .+= abs2.(p * (x[s:s+nfft-1] .* w)))
    end
    P ./= max(1, count(keep))
    return collect((0:nfft÷2) .* (sr / nfft)), 10 .* log10.(P .+ 1e-20)
end

# Lifter order for the true envelope: half the period in samples (DSP.md rule 3).
envelope_order(sr, f0) = max(4, round(Int, sr / (2 * f0)))

# Röbel true envelope: lifter the log spectrum, keep max(L, envelope), repeat
# (rangiin_re true_env.true_envelope). L in dB on rfft bins; returns dB.
function true_envelope(L, order; iters=60)
    n = 2 * (length(L) - 1)
    A = copy(L); env = similar(L)
    for _ in 1:iters
        c = irfft(A, n)
        c[order+1:n-order] .= 0
        env = real.(rfft(c))
        A = max.(L, env)
    end
    return env
end

# c[k] = sum_i a[i] b[i+k] for k in -maxlag:maxlag, by FFT.
function xcorr_lags(a, b, maxlag)
    n = nextpow(2, length(a) + length(b))
    A = rfft(vcat(a, zeros(n - length(a)))); B = rfft(vcat(b, zeros(n - length(b))))
    c = irfft(conj.(A) .* B, n)
    lags = -maxlag:maxlag
    return lags, [k >= 0 ? c[k+1] : c[n+k+1] for k in lags]
end

# Delay of y against x in samples (positive: y is late), within +-max_lag seconds.
# Coarse match on 10 ms RMS envelopes (robust for real vs model, whose phases never agree);
# then a waveform cross-correlation within +-2 envelope hops, kept only if the waveforms
# really correlate (normalised peak > min_corr), as for two renders of the same score.
function align_lag(x, y, sr; max_lag=0.5, min_corr=0.5)
    h = max(1, round(Int, 0.005 * sr))
    _, ex = env_db(x, sr); _, ey = env_db(y, sr)
    lin(e) = (v = 10 .^ (e ./ 20); v .- mean(v))
    m = min(length(ex), length(ey))
    lags, c = xcorr_lags(lin(ex)[1:m], lin(ey)[1:m], max(1, round(Int, max_lag * sr / h)))
    coarse = lags[argmax(c)] * h
    wl, wc = xcorr_lags(x, y, round(Int, max_lag * sr) + 2h)
    sel = abs.(wl .- coarse) .<= 2h
    k = argmax(wc .* sel .- 1e30 .* .!sel)
    norm = sqrt(sum(abs2, x) * sum(abs2, y)) + 1e-30
    return wc[k] / norm > min_corr ? wl[k] : coarse
end

# Shift y by lag samples (positive lag: drop y's first `lag` samples), zero-padded to length n.
function shift_signal(y, lag, n)
    z = lag >= 0 ? y[min(lag + 1, end + 1):end] : vcat(zeros(-lag), y)
    length(z) >= n ? z[1:n] : vcat(z, zeros(n - length(z)))
end

# Level of harmonics 1..nh in dB (sine amplitude A reads 20 log10 A): per frame, the peak
# within +-tol_cents of k f0, so vibrato inside the band does not change the level
# (rangiin_re fable2_flicker). Returns frame centre times, matrix [frame, harmonic].
function harmonic_tracks(x, sr, f0; nh=8, win=0.06, hop=0.01, tol_cents=40.0, nfft=32768)
    n = round(Int, win * sr); h = max(1, round(Int, hop * sr))
    w = hann(n); g = sum(w) / 2
    nfft = max(nfft, nextpow(2, n))
    starts = 1:h:max(1, length(x) - n + 1)
    fq = (0:nfft÷2) .* (sr / nfft)
    bands = [(searchsortedfirst(fq, k * f0 * 2^(-tol_cents / 1200)), searchsortedlast(fq, k * f0 * 2^(tol_cents / 1200))) for k in 1:nh]
    p = plan_rfft(zeros(nfft)); buf = zeros(nfft)
    L = fill(-120.0, length(starts), nh)
    for (i, s) in enumerate(starts)
        fill!(buf, 0)
        seg = @view x[s:min(s + n - 1, end)]
        @views buf[1:length(seg)] .= seg .* w[1:length(seg)]
        X = abs.(p * buf)
        for (k, (lo, hi)) in enumerate(bands)
            hi >= lo && hi <= length(X) && (L[i, k] = 20 * log10(maximum(@view X[lo:hi]) / g + 1e-12))
        end
    end
    return (collect(starts) .- 1 .+ n / 2) ./ sr, L
end

# Decay rate in dB/s per harmonic: straight-line fit from each track's peak onward, using
# only points within range_db of the peak (rangiin_re fit_string_decay.decay_rates).
function decay_rates(t, L; range_db=45.0)
    map(1:size(L, 2)) do k
        v = L[:, k]; i0 = argmax(v)
        idx = [i for i in i0:length(v) if v[i] > v[i0] - range_db]
        length(idx) < 4 && return NaN
        tt = t[idx]; vv = v[idx]
        tm = mean(tt)
        sum((tt .- tm) .* (vv .- mean(vv))) / sum(abs2, tt .- tm)
    end
end

# Two renders that should be (nearly) sample-identical: align, subtract, measure.
# No gain matching: a level change is a real difference here. Returns lag (samples, y late),
# waveform correlation, residual RMS and peak in dB re x, `identical`, the residual and the
# overlap range [a, b] in x's samples.
function residual_stats(x, y, sr; max_lag=0.5)
    lag = align_lag(x, y, sr; max_lag=max_lag)
    ys = shift_signal(y, lag, length(x))
    a = lag < 0 ? 1 - lag : 1
    b = min(length(x), length(y) - lag)
    b > a || error("no overlap after a $(lag)-sample shift")
    xo = x[a:b]; yo = ys[a:b]
    r = yo .- xo
    rmsx = sqrt(mean(abs2, xo)) + 1e-30
    pkx = maximum(abs, xo) + 1e-30
    corr = sum(xo .* yo) / (sqrt(sum(abs2, xo) * sum(abs2, yo)) + 1e-30)
    identical = all(iszero, r)
    rms_db = identical ? -Inf : 20 * log10(sqrt(mean(abs2, r)) / rmsx)
    peak_db = identical ? -Inf : 20 * log10(maximum(abs, r) / pkx)
    return (lag=lag, corr=corr, rms_db=rms_db, peak_db=peak_db, identical=identical, residual=r, a=a, b=b)
end
