#!/usr/bin/env julia
# dipstik.jl - Audio analysis tool for DSP development
# Schema version: 1.2
#
# Usage:
#   julia dipstik.jl <file.wav> [options]
#   julia dipstik.jl - --f32 --sr=44100 [options]     # stdin
#   ./render | julia dipstik.jl - --f32 [options]     # pipeline
#
# Input formats:
#   file.wav              WAV file
#   file.f32 --f32        Raw 32-bit float
#   - --f32 --sr=44100    Stdin (f32 mono, must specify --sr)
#
# Options:
#   --verbose             Full analysis output (default: one-line summary)
#   --json                Output as JSON
#   --score               Include quality score (0.0-1.0) in output
#   --ffmpeg              Include ffmpeg astats cross-validation
#   --f32                 Input is raw 32-bit float (mono)
#   --channel=mid         Signal analysed in multichannel WAVs: left|right|mid|side (default: mid).
#                         DC, clipping and silence are always checked on every channel.
#   --sr=44100            Sample rate for raw input (default: 44100)
#   --max-duration=30     Max input duration in seconds (default: 30)
#   --warn-is-fail        Treat warnings as failures (exit 1)
#   --expect-silence      Expect silence (for bypass/mute testing)
#
# Frequency analysis:
#   --freqs=540,800       Expected frequencies to check
#   --strict              Fail if --freqs not found (exit 1)
#   --freq-tol=30         Frequency tolerance in Hz (default: 30)
#
# Per-partial tracking (STFT):
#   --partials                     Report per-partial decay for each --freqs target
#   --assert-partial-decay=f:a:b   Assert frequency f decays within a:b ms
#
# Assertions (exit 1 on failure):
#   --assert-decay=50:200   Decay time in range (ms)
#   --assert-end=400:500    Signal end time in range (ms)
#   --assert-peak=-12:0     Peak level in range (dBFS)
#   --assert-no-dc=0.01     DC offset below threshold
#   --assert-no-clip        No clipping
#   --assert-rms=MIN:MAX    RMS level in range (linear, for silence checks)
#   --assert-centroid=A:B   Spectral centroid in range (Hz)
#   --assert-pitch=A:B      Cepstral pitch (f0) in range (Hz)
#
# Reference comparison (time, level, centroid, top-peak presence, cepstral distance):
#   --reference=file.wav    Compare against reference file
#   --tolerance=10          Max % deviation, time metrics + centroid (default: 10)
#   --tolerance-db=1        Max dB deviation, level metrics (default: 1)
#   --assert-cepstral=N     Max cepstral distance vs reference (spectral shape)
#
# Comparison mode:
#   --compare <file1> <file2>   Compare two files
#
# Plots (loads CairoMakie, about 4 s): julia dipstik.jl plot stft,wave --out-dir=DIR file[@t0] ...
#   see src/plot.jl

pushfirst!(LOAD_PATH, @__DIR__)  # dipstik's own Project.toml (WAV, FFTW, CairoMakie)
using WAV
using FFTW
using Statistics
using Printf

# Shared thresholds (single source of truth so WARN text and JSON never disagree)
const CLIP_THRESHOLD  = 0.999   # |sample| at/above this counts as clipped
const DC_THRESHOLD    = 0.01    # |mean| above this flags a DC-offset problem
const SILENCE_RMS     = 0.001   # RMS below this counts as silence
const DEFAULT_FREQ_TOL = 30.0   # Hz, default --freq-tol
const ANALYSIS_WINDOW_S = 0.5   # seconds of audio (from attack) used for spectral analysis
const CEPSTRUM_NFFT   = 8192    # fixed FFT size so two files' cepstra are comparable
const CEPSTRUM_NCOEFF = 24      # low-quefrency coeffs (excl. c0) used for cepstral distance
const PITCH_FMIN      = 50.0    # Hz, low end of cepstral pitch search
const PITCH_FMAX      = 2000.0  # Hz, high end of cepstral pitch search
const CHANNELS        = ("left", "right", "mid", "side")
const CHANNEL_NAMES   = ("left", "right")  # names of WAV columns 1, 2; later columns are ch3, ch4, ...

function parse_args(args)
    opts = Dict(
        :file => nothing,
        :file2 => nothing,
        :compare => false,
        :freqs => Float64[],
        :strict => false,
        :freq_tol => DEFAULT_FREQ_TOL,
        :decay_db => -20.0,
        :end_db => -60.0,
        :max_freq => 5000.0,
        :json => false,
        :verbose => false,
        :ffmpeg => false,
        :f32 => false,
        :sr => 44100.0,
        :channel => "mid",
        :max_duration => 30.0,  # seconds, guard against huge streams
        :score => false,
        :warn_is_fail => false,
        :expect_silence => false,
        # Assertions
        :assert_decay => nothing,
        :assert_end => nothing,
        :assert_peak => nothing,
        :assert_no_dc => nothing,
        :assert_no_clip => false,
        :assert_rms => nothing,
        :assert_centroid => nothing,
        :assert_pitch => nothing,
        :assert_cepstral => nothing,   # max cepstral distance vs --reference
        # Per-partial tracking (STFT)
        :partials => false,
        :assert_partial_decay => Tuple{Float64,Float64,Float64}[],  # (freq, min_ms, max_ms)
        # Reference
        :reference => nothing,
        :tolerance => 10.0,
        :tolerance_db => 1.0
    )

    i = 1
    while i <= length(args)
        arg = args[i]
        if startswith(arg, "--freqs=")
            opts[:freqs] = parse.(Float64, split(arg[9:end], ","))
        elseif arg == "--strict"
            opts[:strict] = true
        elseif startswith(arg, "--freq-tol=")
            opts[:freq_tol] = parse(Float64, arg[12:end])
        elseif startswith(arg, "--decay-db=")
            opts[:decay_db] = parse(Float64, arg[12:end])
        elseif startswith(arg, "--end-db=")
            opts[:end_db] = parse(Float64, arg[10:end])
        elseif startswith(arg, "--max-freq=")
            opts[:max_freq] = parse(Float64, arg[12:end])
        elseif arg == "--json"
            opts[:json] = true
        elseif arg == "--verbose"
            opts[:verbose] = true
        elseif arg == "--ffmpeg"
            opts[:ffmpeg] = true
        elseif arg == "--score"
            opts[:score] = true
        elseif arg == "--warn-is-fail"
            opts[:warn_is_fail] = true
        elseif arg == "--expect-silence"
            opts[:expect_silence] = true
        elseif arg == "--f32"
            opts[:f32] = true
        elseif startswith(arg, "--channel=")
            opts[:channel] = arg[11:end]
            if !(opts[:channel] in CHANNELS)
                println(stderr, "Error: --channel must be one of $(join(CHANNELS, "|")), got $(opts[:channel])")
                exit(2)
            end
        elseif startswith(arg, "--sr=")
            opts[:sr] = parse(Float64, arg[6:end])
        elseif startswith(arg, "--max-duration=")
            opts[:max_duration] = parse(Float64, arg[16:end])
        elseif arg == "--compare"
            opts[:compare] = true
        elseif startswith(arg, "--assert-decay=")
            parts = split(arg[16:end], ":")
            opts[:assert_decay] = (parse(Float64, parts[1]), parse(Float64, parts[2]))
        elseif startswith(arg, "--assert-end=")
            parts = split(arg[14:end], ":")
            opts[:assert_end] = (parse(Float64, parts[1]), parse(Float64, parts[2]))
        elseif startswith(arg, "--assert-peak=")
            parts = split(arg[15:end], ":")
            opts[:assert_peak] = (parse(Float64, parts[1]), parse(Float64, parts[2]))
        elseif startswith(arg, "--assert-no-dc=")
            opts[:assert_no_dc] = parse(Float64, arg[16:end])
        elseif arg == "--assert-no-clip"
            opts[:assert_no_clip] = true
        elseif startswith(arg, "--assert-rms=")
            parts = split(arg[14:end], ":")
            opts[:assert_rms] = (parse(Float64, parts[1]), parse(Float64, parts[2]))
        elseif startswith(arg, "--assert-centroid=")
            parts = split(arg[19:end], ":")
            opts[:assert_centroid] = (parse(Float64, parts[1]), parse(Float64, parts[2]))
        elseif startswith(arg, "--assert-pitch=")
            parts = split(arg[16:end], ":")
            opts[:assert_pitch] = (parse(Float64, parts[1]), parse(Float64, parts[2]))
        elseif startswith(arg, "--assert-cepstral=")
            opts[:assert_cepstral] = parse(Float64, arg[19:end])
        elseif arg == "--partials"
            opts[:partials] = true
        elseif startswith(arg, "--assert-partial-decay=")
            parts = split(arg[24:end], ":")
            length(parts) == 3 || error("--assert-partial-decay expects freq:min_ms:max_ms")
            push!(opts[:assert_partial_decay],
                  (parse(Float64, parts[1]), parse(Float64, parts[2]), parse(Float64, parts[3])))
        elseif startswith(arg, "--reference=")
            opts[:reference] = arg[13:end]
        elseif startswith(arg, "--tolerance-db=")
            opts[:tolerance_db] = parse(Float64, arg[16:end])
        elseif startswith(arg, "--tolerance=")
            opts[:tolerance] = parse(Float64, arg[13:end])
        elseif !startswith(arg, "-") || arg == "-"
            if opts[:file] === nothing
                opts[:file] = arg
            elseif opts[:file2] === nothing
                opts[:file2] = arg
            end
        else
            # Unrecognized flag: fail loudly rather than silently ignore it.
            # An assertion tool must never "pass" because a typo'd flag did nothing.
            println(stderr, "Error: unknown option: $arg")
            exit(2)
        end
        i += 1
    end

    return opts
end

# Decode raw little-endian f32 bytes into Float64 samples, with clear errors
# instead of a bare reinterpret/parse stack trace on empty or truncated input.
function decode_f32(data)
    if isempty(data)
        error("empty input (no samples)")
    elseif length(data) % 4 != 0
        error("f32 input is $(length(data)) bytes, not a multiple of 4 (truncated?)")
    end
    return Float64.(reinterpret(Float32, data))
end

# Load samples from a path (WAV or raw f32). Shared by the main input and
# --compare so both paths get the same existence checks and f32 semantics.
# All channels as a samples x channels matrix.
function load_channels(path, opts)
    if !isfile(path)
        error("file not found: $path")
    end
    if opts[:f32]
        return reshape(decode_f32(read(path)), :, 1), opts[:sr]
    end
    samples, sr = wavread(path)
    if isempty(samples)
        error("empty WAV file: $path")
    end
    return Float64.(samples), sr
end

channel_name(i) = i <= length(CHANNEL_NAMES) ? CHANNEL_NAMES[i] : "ch$i"

# The signal that gets analysed. Mono files are used as they are, whatever --channel says.
function select_channel(m, which)
    size(m, 2) == 1 && return vec(m[:, 1])
    l, r = m[:, 1], m[:, 2]
    which == "left"  && return l
    which == "right" && return r
    which == "side"  && return (l .- r) ./ 2
    return vec(mean(m, dims=2))
end

function load_path(path, opts)
    m, sr = load_channels(path, opts)
    return select_channel(m, opts[:channel]), sr
end

# Per-channel health (DC, clipping, silence): a downmix or one channel hides a fault in
# the other (one clipped channel averages below the clip level, opposite DC cancels).
function analyze_channels(m, sr, opts)
    size(m, 2) == 1 && return []
    return [begin
        x = m[:, i]
        rms = sqrt(mean(x .^ 2))
        peak = maximum(abs.(x))
        Dict{String,Any}(
            "name" => channel_name(i),
            "dc_offset" => mean(x),
            "rms" => rms,
            "rms_db" => rms > 0 ? 20 * log10(rms) : -Inf,
            "peak_db" => peak > 0 ? 20 * log10(peak) : -Inf,
            "n_clipped" => count(v -> abs(v) >= CLIP_THRESHOLD, x),
        )
    end for i in 1:size(m, 2)]
end

function channel_problems(channels, opts)
    problems = []
    for c in channels
        n = c["name"]
        abs(c["dc_offset"]) > DC_THRESHOLD && push!(problems, (type="dc_offset", value=c["dc_offset"],
            message=@sprintf("DC offset (%s): %.4f", n, c["dc_offset"]), diagnostic="check highpass filter or integration"))
        c["n_clipped"] > 0 && push!(problems, (type="clipping", value=c["n_clipped"],
            message=@sprintf("Clipping (%s): %d samples", n, c["n_clipped"]), diagnostic="reduce output level"))
        c["rms"] < SILENCE_RMS && !opts[:expect_silence] && push!(problems, (type="silence", value=c["rms"],
            message=@sprintf("Near silence (%s): RMS=%.6f", n, c["rms"]), diagnostic="channel not reaching output"))
    end
    return problems
end

function channel_failures(channels, opts)
    failures = []
    for c in channels
        n = c["name"]
        if opts[:assert_no_clip] && c["n_clipped"] > 0
            push!(failures, (assertion="assert_no_clip", expected=0, actual=c["n_clipped"], message=@sprintf("%d clipped samples (%s)", c["n_clipped"], n)))
        end
        if opts[:assert_no_dc] !== nothing && abs(c["dc_offset"]) > opts[:assert_no_dc]
            push!(failures, (assertion="assert_no_dc", expected=opts[:assert_no_dc], actual=c["dc_offset"], message=@sprintf("DC %.4f (%s) > %.4f", c["dc_offset"], n, opts[:assert_no_dc])))
        end
    end
    return failures
end

# Load audio from file or stdin
function load_audio(opts)
    if opts[:file] == "-"
        if !opts[:f32]
            error("stdin requires --f32 flag")
        end
        # Bounded read: never buffer more than one sample past --max-duration, so a
        # runaway/never-closing renderer trips the duration check below instead of
        # exhausting memory. cap_bytes is a multiple of 4 to keep frames aligned.
        cap_bytes = (floor(Int, opts[:max_duration] * opts[:sr]) + 1) * 4
        return reshape(decode_f32(read(stdin, cap_bytes)), :, 1), opts[:sr]
    end
    return load_channels(opts[:file], opts)
end

function find_peaks(x; threshold_ratio=0.1, min_distance=5)
    peaks = Int[]
    if isempty(x) || maximum(x) == 0
        return peaks
    end
    peak_thresh = maximum(x) * threshold_ratio
    for i in (1 + min_distance):(length(x) - min_distance)
        if x[i] > peak_thresh
            is_peak = true
            for j in (i - min_distance):(i + min_distance)
                # Reject only if a neighbor is strictly higher, or an equal neighbor
                # sits to the left — so a flat plateau yields its first sample as the
                # peak instead of being dropped entirely.
                if j != i && (x[j] > x[i] || (x[j] == x[i] && j < i))
                    is_peak = false
                    break
                end
            end
            if is_peak
                push!(peaks, i)
            end
        end
    end
    return peaks
end

function find_nearest_peak(target, peak_freqs, peak_mags; threshold=30)
    if isempty(peak_freqs)
        return nothing, nothing, Inf
    end
    diffs = abs.(peak_freqs .- target)
    min_idx = argmin(diffs)
    if diffs[min_idx] < threshold
        return peak_freqs[min_idx], peak_mags[min_idx], diffs[min_idx]
    end
    return nothing, nothing, Inf
end

# Derive WARN-level "problems" from the already-computed time-domain metrics, so
# these numbers can never drift from what analyze_time_domain / the JSON report.
# Real cepstrum of a fixed-size analysis frame from the attack region:
# ifft(log|fft|). Fixed nfft means two files (same sr) yield index-comparable
# cepstra for cepstral distance. Returns nothing if there isn't enough signal.
function compute_cepstrum(samples, sr; attack_idx=1)
    n = length(samples)
    s = max(1, attack_idx - 100)
    e = min(n, s + Int(round(sr * ANALYSIS_WINDOW_S)))
    frame = @view samples[s:e]
    L = length(frame)
    if L < 8
        return nothing
    end
    w = 0.5 .- 0.5 .* cos.(2π .* (0:L-1) ./ L)
    padded = zeros(CEPSTRUM_NFFT)
    padded[1:min(L, CEPSTRUM_NFFT)] = (frame .* w)[1:min(L, CEPSTRUM_NFFT)]
    spectrum = abs.(fft(padded))
    return real.(ifft(log.(spectrum .+ 1e-10)))
end

# Fundamental frequency from the cepstrum's quefrency peak. Robust to a weak or
# missing fundamental (where spectral peak-picking finds only harmonics).
# Returns nothing when no quefrency peak clearly stands out (noise/silence).
function cepstral_pitch(cep, sr; fmin=PITCH_FMIN, fmax=PITCH_FMAX)
    cep === nothing && return nothing
    qmin = max(2, floor(Int, sr / fmax))
    qmax = min(length(cep) ÷ 2, ceil(Int, sr / fmin))
    qmax <= qmin && return nothing
    seg = @view cep[qmin:qmax]
    pk = argmax(seg)
    peakval = seg[pk]
    # Require the peak to stand clear of the segment mean, else it's not a pitch.
    mean_abs = sum(abs, seg) / length(seg)
    if peakval <= 0 || peakval < 4 * mean_abs
        return nothing
    end
    return sr / (qmin + pk - 1)
end

# Euclidean distance over low-quefrency cepstral coeffs (excluding c0, which is
# overall gain). A single scalar capturing spectral-shape difference — the
# rigorous complement to peak-presence checks in --reference.
function cepstral_distance(cep1, cep2; ncoeff=CEPSTRUM_NCOEFF)
    (cep1 === nothing || cep2 === nothing) && return nothing
    k = min(ncoeff, length(cep1) ÷ 2 - 1, length(cep2) ÷ 2 - 1)
    k < 1 && return nothing
    d = 0.0
    for i in 2:(k + 1)   # index 1 == c0 (energy); skip it
        d += (cep1[i] - cep2[i])^2
    end
    return sqrt(d)
end

# Low-quefrency cepstral coefficients (excluding c0/energy) as a compact,
# gain-invariant timbre fingerprint — two renders that "sound alike" have
# similar vectors. Emitted in JSON for external similarity comparisons.
function timbre_fingerprint(cep; ncoeff=CEPSTRUM_NCOEFF)
    cep === nothing && return Float64[]
    k = min(ncoeff, length(cep) ÷ 2 - 1)
    k < 1 && return Float64[]
    return collect(cep[2:(k + 1)])
end

function detect_problems(time_results, opts)
    problems = []

    dc_offset = time_results["dc_offset"]
    if abs(dc_offset) > DC_THRESHOLD
        push!(problems, (
            type = "dc_offset",
            value = dc_offset,
            message = @sprintf("DC offset: %.4f", dc_offset),
            diagnostic = "check highpass filter or integration"
        ))
    end

    n_clipped = time_results["n_clipped"]
    if n_clipped > 0
        push!(problems, (
            type = "clipping",
            value = n_clipped,
            message = @sprintf("Clipping: %d samples", n_clipped),
            diagnostic = "reduce output level"
        ))
    end

    rms = time_results["rms"]
    # Don't flag silence as a problem when --expect-silence is set
    if rms < SILENCE_RMS && !opts[:expect_silence]
        push!(problems, (
            type = "silence",
            value = rms,
            message = @sprintf("Near silence: RMS=%.6f", rms),
            diagnostic = "signal not reaching output"
        ))
    end

    if time_results["signal_end_ms"] !== nothing && time_results["signal_end_ms"] > 1000
        push!(problems, (
            type = "long_decay",
            value = time_results["signal_end_ms"],
            message = @sprintf("Long decay: %.0fms", time_results["signal_end_ms"]),
            diagnostic = "envelope not closing"
        ))
    end

    return problems
end

# Calculate quality score (0.0-1.0) for agent optimization loops
function calculate_score(time_results, freq_verification, problems, failures, opts)
    score = 1.0

    # Penalties for failures (major impact)
    score -= length(failures) * 0.2

    # Penalties for problems (moderate impact)
    for p in problems
        if p.type == "clipping"
            score -= 0.15
        elseif p.type == "dc_offset"
            score -= 0.1
        elseif p.type == "silence"
            score -= 0.2
        elseif p.type == "long_decay"
            score -= 0.05
        end
    end

    # Reward for frequency matches
    if !isempty(freq_verification)
        n_found = count(v -> v.status == "FOUND", freq_verification)
        n_total = length(freq_verification)
        freq_score = n_found / n_total
        # Bonus for close matches
        for v in freq_verification
            if v.status == "FOUND" && v.diff_hz !== nothing
                # Closer match = higher bonus (up to 0.02 per freq)
                closeness = max(0, 1 - v.diff_hz / opts[:freq_tol])
                score += closeness * 0.02
            end
        end
        score = score * (0.5 + 0.5 * freq_score)  # freq match affects 50% of score
    end

    # Small penalty for very low or very high peak levels
    peak_db = time_results["peak_db"]
    if peak_db < -20
        score -= 0.05
    elseif peak_db > -1
        score -= 0.05  # close to clipping
    end

    return clamp(score, 0.0, 1.0)
end

function analyze_time_domain(samples, sr; decay_db=-20, end_db=-60)
    results = Dict{String,Any}()
    n_samples = length(samples)

    results["dc_offset"] = mean(samples)
    results["rms"] = sqrt(mean(samples .^ 2))
    results["rms_db"] = results["rms"] > 0 ? 20 * log10(results["rms"]) : -Inf
    results["crest_factor"] = results["rms"] > 0 ? maximum(abs.(samples)) / results["rms"] : 0
    results["n_clipped"] = count(x -> abs(x) >= CLIP_THRESHOLD, samples)

    threshold = 0.01 * maximum(abs.(samples))
    attack_idx = findfirst(x -> abs(x) > threshold, samples)
    attack_idx = attack_idx === nothing ? 1 : attack_idx
    results["attack_time_ms"] = attack_idx / sr * 1000

    peak_idx = argmax(abs.(samples))
    results["peak_time_ms"] = peak_idx / sr * 1000
    results["peak_amplitude"] = samples[peak_idx]
    results["peak_amplitude_abs"] = abs(samples[peak_idx])
    results["peak_db"] = results["peak_amplitude_abs"] > 0 ? 20 * log10(results["peak_amplitude_abs"]) : -Inf

    window_size = max(1, Int(round(sr * 0.005)))
    hop_size = max(1, Int(round(sr * 0.001)))

    envelope = Float64[]
    envelope_times = Float64[]
    for i in 1:hop_size:(n_samples - window_size)
        window = samples[i:i+window_size-1]
        rms = sqrt(mean(window .^ 2))
        push!(envelope, rms)
        push!(envelope_times, i / sr * 1000)
    end

    if !isempty(envelope)
        env_peak_idx = argmax(envelope)
        env_peak = envelope[env_peak_idx]

        target_level = env_peak * 10^(decay_db/20)
        decay_idx = findfirst(x -> x < target_level, envelope[env_peak_idx:end])
        results["decay_time_ms"] = decay_idx !== nothing ? (decay_idx - 1) * (hop_size / sr) * 1000 : nothing

        end_level = env_peak * 10^(end_db/20)
        end_idx = findfirst(x -> x < end_level, envelope[env_peak_idx:end])
        results["signal_end_ms"] = end_idx !== nothing ? envelope_times[env_peak_idx] + (end_idx - 1) * (hop_size / sr) * 1000 : nothing

        results["envelope"] = envelope
        results["envelope_times"] = envelope_times
    else
        results["decay_time_ms"] = nothing
        results["signal_end_ms"] = nothing
    end

    return results
end

function analyze_frequency_domain(samples, sr; max_freq=5000, attack_idx=1)
    results = Dict{String,Any}()
    n_samples = length(samples)

    active_start = max(1, attack_idx - 100)
    active_end = min(n_samples, attack_idx + Int(round(sr * ANALYSIS_WINDOW_S)))
    active_samples = samples[active_start:active_end]

    nfft = max(8192, nextpow(2, length(active_samples)))
    padded = zeros(nfft)
    padded[1:length(active_samples)] = active_samples

    spectrum = abs.(fft(padded))
    freqs = (0:nfft-1) * sr / nfft

    # Clamp to Nyquist so a --max-freq above sr/2 can't admit negative-frequency
    # mirror bins (which would show up as phantom peaks).
    freq_mask = freqs .< min(max_freq, sr / 2)
    spectrum_pos = spectrum[freq_mask]
    freqs_pos = freqs[freq_mask]

    if sum(spectrum_pos) > 0
        results["spectral_centroid"] = sum(freqs_pos .* spectrum_pos) / sum(spectrum_pos)
    else
        results["spectral_centroid"] = 0.0
    end

    peaks = find_peaks(spectrum_pos, threshold_ratio=0.05)
    peak_freqs = freqs_pos[peaks]
    peak_mags = spectrum_pos[peaks]

    if !isempty(peak_mags)
        sorted_idx = sortperm(peak_mags, rev=true)
        max_mag = maximum(spectrum_pos)
        results["peaks"] = [(
            freq = peak_freqs[idx],
            mag_db = 20 * log10(peak_mags[idx] / max_mag)
        ) for idx in sorted_idx[1:min(10, length(sorted_idx))]]
    else
        results["peaks"] = []
    end

    results["spectrum"] = spectrum_pos
    results["frequencies"] = freqs_pos
    results["peak_freqs"] = peak_freqs
    results["peak_mags"] = peak_mags

    return results
end

# Track how each requested partial evolves over time. A single FFT at onset
# (analyze_frequency_domain) tells you *which* frequencies are present; this
# tells you how each one *decays*, which is the interesting question for
# drum/synth work ("does the 540Hz fundamental ring while the 800Hz partial
# dies?"). For each target frequency we extract its magnitude envelope across
# STFT frames and measure a per-partial decay time relative to that partial's
# own peak.
function analyze_stft(samples, sr; attack_idx=1, freqs_to_track=Float64[], decay_db=-20.0)
    results = Dict{String,Any}()
    results["partials"] = []
    isempty(freqs_to_track) && return results

    # Track over the whole tail from attack onward — decay routinely extends
    # past the 0.5s spectral window, so we deliberately don't clip it here.
    active_start = max(1, attack_idx - 100)
    active = samples[active_start:end]

    win = 1024
    hop = 256
    nfft = 2048

    n_frames = div(length(active) - win, hop) + 1
    if n_frames < 2
        return results  # not enough signal to describe an envelope
    end

    hann = 0.5 .- 0.5 .* cos.(2π .* (0:win-1) ./ win)
    stft_freqs = (0:nfft-1) .* sr ./ nfft
    # ms from start of file at the center of each frame
    frame_times = [(active_start - 1 + (frame - 1) * hop + win / 2) / sr * 1000 for frame in 1:n_frames]

    # Compute each frame's magnitude spectrum once, sampling only the bins we need.
    bins = [argmin(abs.(stft_freqs .- f)) for f in freqs_to_track]
    envs = [zeros(n_frames) for _ in freqs_to_track]
    for frame in 1:n_frames
        s = (frame - 1) * hop + 1
        windowed = active[s:s+win-1] .* hann
        mag = abs.(fft(vcat(windowed, zeros(nfft - win))))
        for (k, b) in enumerate(bins)
            envs[k][frame] = mag[b]
        end
    end

    partials = []
    for (k, f) in enumerate(freqs_to_track)
        env = envs[k]
        peak_idx = argmax(env)
        peak_val = env[peak_idx]
        present = peak_val > 0
        peak_time_ms = frame_times[peak_idx]
        # Time from this partial's peak until it falls decay_db below that peak.
        decay_time_ms = nothing
        if present
            target = peak_val * 10^(decay_db / 20)
            di = findfirst(x -> x < target, @view env[peak_idx:end])
            if di !== nothing
                decay_time_ms = frame_times[peak_idx + di - 1] - peak_time_ms
            end
        end
        push!(partials, (
            freq = f,
            present = present,
            peak_time_ms = peak_time_ms,
            decay_time_ms = decay_time_ms,   # nothing = never decayed below threshold
        ))
    end

    results["partials"] = partials
    return results
end

function analyze_ffmpeg(filepath)
    results = Dict{String,Any}()

    if filepath == "-"
        results["error"] = "ffmpeg not supported with stdin"
        return results
    end

    try
        run(pipeline(`which ffmpeg`, stdout=devnull, stderr=devnull))
    catch
        results["error"] = "ffmpeg not found"
        return results
    end

    output = ""
    try
        # Backtick interpolation passes $filepath as a single argument with no shell
        # parsing — no quoting/injection risk from odd filenames. astats writes to
        # stderr, so merge both streams into one pipe and read it.
        cmd = `ffmpeg -hide_banner -i $filepath -af astats -f null -`
        pipe = Pipe()
        proc = run(pipeline(ignorestatus(cmd), stdout=pipe, stderr=pipe), wait=false)
        close(pipe.in)
        output = read(pipe, String)
        wait(proc)
    catch e
        results["error"] = "ffmpeg failed"
        return results
    end

    overall_idx = findfirst("Overall", output)
    if overall_idx === nothing
        results["error"] = "Could not parse ffmpeg output"
        return results
    end
    output = output[first(overall_idx):end]

    patterns = [
        ("dc_offset", r"DC offset:\s*([-\d.eE+]+)"),
        ("peak_level_db", r"Peak level dB:\s*([-\d.eE+]+)"),
        ("rms_level_db", r"RMS level dB:\s*([-\d.eE+]+)"),
        ("crest_factor", r"Crest factor:\s*([-\d.eE+]+)"),
        ("flat_factor", r"Flat factor:\s*([-\d.eE+]+)"),
        ("dynamic_range", r"Dynamic range:\s*([-\d.eE+]+)"),
        ("entropy", r"Entropy:\s*([-\d.eE+]+)"),
    ]

    for (key, pattern) in patterns
        m = match(pattern, output)
        if m !== nothing
            val = tryparse(Float64, m.captures[1])
            if val !== nothing && !isinf(val) && !isnan(val)
                results[key] = val
            end
        end
    end

    return results
end

function verify_frequencies(expected_freqs, peak_freqs, peak_mags, max_mag; tolerance=30)
    results = []
    for target in expected_freqs
        found, mag, diff = find_nearest_peak(target, peak_freqs, peak_mags, threshold=tolerance)
        if found !== nothing
            push!(results, (
                expected = target,
                found = found,
                diff_hz = diff,
                mag_db = 20 * log10(mag / max_mag),
                status = "FOUND"
            ))
        else
            push!(results, (
                expected = target,
                found = nothing,
                diff_hz = nothing,
                mag_db = nothing,
                status = "NOT_FOUND"
            ))
        end
    end
    return results
end

function check_assertions(opts, time_results, freq_results, freq_verification, stft_results)
    failures = []

    # Strict frequency check
    if opts[:strict] && !isempty(opts[:freqs])
        for v in freq_verification
            if v.status == "NOT_FOUND"
                push!(failures, (
                    assertion = "freqs",
                    expected = v.expected,
                    actual = nothing,
                    message = @sprintf("missing %.0fHz", v.expected)
                ))
            end
        end
    end

    if opts[:assert_decay] !== nothing
        min_d, max_d = opts[:assert_decay]
        actual = time_results["decay_time_ms"]
        if actual === nothing
            push!(failures, (assertion="assert_decay", expected=(min_d,max_d), actual=nothing, message="decay not measurable"))
        elseif actual < min_d || actual > max_d
            push!(failures, (assertion="assert_decay", expected=(min_d,max_d), actual=actual, message=@sprintf("decay %.0fms not in %.0f:%.0f", actual, min_d, max_d)))
        end
    end

    if opts[:assert_end] !== nothing
        min_e, max_e = opts[:assert_end]
        actual = time_results["signal_end_ms"]
        if actual === nothing
            push!(failures, (assertion="assert_end", expected=(min_e,max_e), actual=nothing, message="end not measurable"))
        elseif actual < min_e || actual > max_e
            push!(failures, (assertion="assert_end", expected=(min_e,max_e), actual=actual, message=@sprintf("end %.0fms not in %.0f:%.0f", actual, min_e, max_e)))
        end
    end

    if opts[:assert_peak] !== nothing
        min_p, max_p = opts[:assert_peak]
        actual = time_results["peak_db"]
        if actual < min_p || actual > max_p
            push!(failures, (assertion="assert_peak", expected=(min_p,max_p), actual=actual, message=@sprintf("peak %.1fdB not in %.0f:%.0f", actual, min_p, max_p)))
        end
    end

    if opts[:assert_no_dc] !== nothing
        actual = abs(time_results["dc_offset"])
        if actual > opts[:assert_no_dc]
            push!(failures, (assertion="assert_no_dc", expected=opts[:assert_no_dc], actual=actual, message=@sprintf("DC %.4f > %.4f", actual, opts[:assert_no_dc])))
        end
    end

    if opts[:assert_no_clip] && time_results["n_clipped"] > 0
        push!(failures, (assertion="assert_no_clip", expected=0, actual=time_results["n_clipped"], message=@sprintf("%d clipped", time_results["n_clipped"])))
    end

    # Assert RMS in range (useful with --expect-silence)
    if opts[:assert_rms] !== nothing
        min_r, max_r = opts[:assert_rms]
        actual = time_results["rms"]
        if actual < min_r || actual > max_r
            push!(failures, (assertion="assert_rms", expected=(min_r,max_r), actual=actual, message=@sprintf("RMS %.6f not in %.6f:%.6f", actual, min_r, max_r)))
        end
    end

    # Expect silence mode: signal should be near-zero
    if opts[:expect_silence]
        rms = time_results["rms"]
        if rms > SILENCE_RMS
            push!(failures, (assertion="expect_silence", expected=SILENCE_RMS, actual=rms, message=@sprintf("expected silence, got RMS=%.4f", rms)))
        end
        peak = time_results["peak_amplitude_abs"]
        if peak > DC_THRESHOLD
            push!(failures, (assertion="expect_silence", expected=DC_THRESHOLD, actual=peak, message=@sprintf("expected silence, got peak=%.4f", peak)))
        end
    end

    # Absolute brightness check: spectral centroid must sit in [min,max] Hz.
    if opts[:assert_centroid] !== nothing
        min_c, max_c = opts[:assert_centroid]
        actual = freq_results["spectral_centroid"]
        if actual < min_c || actual > max_c
            push!(failures, (assertion="assert_centroid", expected=(min_c,max_c), actual=actual, message=@sprintf("centroid %.0fHz not in %.0f:%.0f", actual, min_c, max_c)))
        end
    end

    # Pitch (cepstral f0) must sit in [min,max] Hz.
    if opts[:assert_pitch] !== nothing
        min_p, max_p = opts[:assert_pitch]
        actual = get(freq_results, "pitch_hz", nothing)
        if actual === nothing
            push!(failures, (assertion="assert_pitch", expected=(min_p,max_p), actual=nothing, message="no pitch detected"))
        elseif actual < min_p || actual > max_p
            push!(failures, (assertion="assert_pitch", expected=(min_p,max_p), actual=actual, message=@sprintf("pitch %.0fHz not in %.0f:%.0f", actual, min_p, max_p)))
        end
    end

    # Per-partial decay: each tracked partial must decay within [min,max] ms.
    partials = get(stft_results, "partials", [])
    for (f, min_d, max_d) in opts[:assert_partial_decay]
        p = nothing
        for cand in partials
            if cand.freq == f
                p = cand
                break
            end
        end
        if p === nothing || !p.present
            push!(failures, (assertion="assert_partial_decay", expected=(min_d,max_d), actual=nothing, message=@sprintf("%.0fHz partial absent", f)))
        elseif p.decay_time_ms === nothing
            push!(failures, (assertion="assert_partial_decay", expected=(min_d,max_d), actual=nothing, message=@sprintf("%.0fHz partial never decayed", f)))
        elseif p.decay_time_ms < min_d || p.decay_time_ms > max_d
            push!(failures, (assertion="assert_partial_decay", expected=(min_d,max_d), actual=p.decay_time_ms, message=@sprintf("%.0fHz decay %.0fms not in %.0f:%.0f", f, p.decay_time_ms, min_d, max_d)))
        end
    end

    return failures
end

function check_reference(opts, time_results, freq_results, output_cep, output_sr)
    failures = []

    if opts[:reference] === nothing
        return failures
    end

    if !isfile(opts[:reference])
        error("reference file not found: $(opts[:reference])")
    end

    ref_m, ref_sr = wavread(opts[:reference])
    ref_samples = select_channel(Float64.(ref_m), opts[:channel])
    ref_time = analyze_time_domain(ref_samples, ref_sr, decay_db=opts[:decay_db], end_db=opts[:end_db])

    # Time metrics compare by percent (--tolerance); level metrics compare by
    # absolute dB (--tolerance-db). Percent-of-a-dB-value is meaningless — near
    # 0dBFS it false-fails, near -40dB it's absurdly permissive.
    time_metrics = [("decay_time_ms", "decay", "ms"), ("signal_end_ms", "end", "ms")]
    for (key, name, unit) in time_metrics
        actual = time_results[key]
        expected = ref_time[key]
        if actual !== nothing && expected !== nothing && expected != 0
            pct_diff = abs(actual - expected) / abs(expected) * 100
            if pct_diff > opts[:tolerance]
                push!(failures, (
                    assertion = "reference",
                    expected = expected,
                    actual = actual,
                    message = @sprintf("%s: %.1f%s vs ref %.1f%s (%.0f%% diff)", name, actual, unit, expected, unit, pct_diff)
                ))
            end
        end
    end

    db_metrics = [("peak_db", "peak"), ("rms_db", "rms")]
    for (key, name) in db_metrics
        actual = time_results[key]
        expected = ref_time[key]
        if actual !== nothing && expected !== nothing && isfinite(actual) && isfinite(expected)
            db_diff = abs(actual - expected)
            if db_diff > opts[:tolerance_db]
                push!(failures, (
                    assertion = "reference",
                    expected = expected,
                    actual = actual,
                    message = @sprintf("%s: %.1fdB vs ref %.1fdB (%.1fdB diff)", name, actual, expected, db_diff)
                ))
            end
        end
    end

    # Spectral regression: time/level checks alone would pass a pitch-shifted or
    # rebalanced output, so also require the reference's loudest partials to still
    # be present (within --freq-tol) and overall brightness (centroid) to be close.
    ref_attack = max(1, Int(round(ref_time["attack_time_ms"] * ref_sr / 1000)))
    ref_freq = analyze_frequency_domain(ref_samples, ref_sr, max_freq=opts[:max_freq], attack_idx=ref_attack)

    rc = ref_freq["spectral_centroid"]
    ac = freq_results["spectral_centroid"]
    if rc > 0
        pct = abs(ac - rc) / rc * 100
        if pct > opts[:tolerance]
            push!(failures, (
                assertion = "reference",
                expected = rc,
                actual = ac,
                message = @sprintf("centroid: %.0fHz vs ref %.0fHz (%.0f%% diff)", ac, rc, pct)
            ))
        end
    end

    ref_peaks = ref_freq["peak_freqs"]
    if !isempty(ref_peaks)
        order = sortperm(ref_freq["peak_mags"], rev=true)
        for pf in ref_peaks[order[1:min(3, length(order))]]
            _, _, d = find_nearest_peak(pf, freq_results["peak_freqs"], freq_results["peak_mags"], threshold=opts[:freq_tol])
            if !isfinite(d)
                push!(failures, (
                    assertion = "reference",
                    expected = pf,
                    actual = nothing,
                    message = @sprintf("peak %.0fHz present in ref, missing in output", pf)
                ))
            end
        end
    end

    # Cepstral distance: a single scalar capturing overall spectral-shape
    # difference (catches rebalancing that peak-presence misses). Opt-in via
    # --assert-cepstral=MAX. Requires matching sample rates to be index-comparable.
    # Report the distance whenever a reference is given (JSON `reference`), assert only on request.
    ref_dist = nothing
    if output_sr == ref_sr
        ref_attack_c = max(1, Int(round(ref_time["attack_time_ms"] * ref_sr / 1000)))
        ref_dist = cepstral_distance(output_cep, compute_cepstrum(ref_samples, ref_sr, attack_idx=ref_attack_c))
    end
    opts[:ref_info] = Dict{String,Any}("file" => opts[:reference], "sample_rate" => ref_sr, "cepstral_distance" => ref_dist,
        "peak_db" => ref_time["peak_db"], "rms_db" => ref_time["rms_db"])

    if opts[:assert_cepstral] !== nothing
        if output_sr != ref_sr
            push!(failures, (assertion="assert_cepstral", expected=opts[:assert_cepstral], actual=nothing, message=@sprintf("cepstral distance needs matching sr (%.0f vs %.0f)", output_sr, ref_sr)))
        else
            ref_attack_cep = max(1, Int(round(ref_time["attack_time_ms"] * ref_sr / 1000)))
            ref_cep = compute_cepstrum(ref_samples, ref_sr, attack_idx=ref_attack_cep)
            dist = cepstral_distance(output_cep, ref_cep)
            if dist === nothing
                push!(failures, (assertion="assert_cepstral", expected=opts[:assert_cepstral], actual=nothing, message="cepstral distance not computable"))
            elseif dist > opts[:assert_cepstral]
                push!(failures, (assertion="assert_cepstral", expected=opts[:assert_cepstral], actual=dist, message=@sprintf("cepstral distance %.3f > %.3f", dist, opts[:assert_cepstral])))
            end
        end
    end

    return failures
end

function compare_files(file1, file2, opts)
    samples1, sr1 = load_path(file1, opts)
    samples2, sr2 = load_path(file2, opts)

    time1 = analyze_time_domain(samples1, sr1, decay_db=opts[:decay_db], end_db=opts[:end_db])
    time2 = analyze_time_domain(samples2, sr2, decay_db=opts[:decay_db], end_db=opts[:end_db])

    attack1 = Int(round(time1["attack_time_ms"] * sr1 / 1000))
    attack2 = Int(round(time2["attack_time_ms"] * sr2 / 1000))
    freq1 = analyze_frequency_domain(samples1, sr1, max_freq=opts[:max_freq], attack_idx=attack1)
    freq2 = analyze_frequency_domain(samples2, sr2, max_freq=opts[:max_freq], attack_idx=attack2)

    comparison = Dict{String,Any}("file1" => file1, "file2" => file2, "differences" => [])

    # Time-domain metrics across differing sample rates aren't comparable; flag it.
    if sr1 != sr2
        push!(comparison["differences"], Dict("metric"=>"sample_rate", "file1"=>sr1, "file2"=>sr2, "diff"=>sr2-sr1, "unit"=>"Hz"))
    end

    metrics = [("peak_db", "dB", 0.5), ("rms_db", "dB", 0.5), ("decay_time_ms", "ms", 10.0), ("signal_end_ms", "ms", 20.0), ("dc_offset", "", 0.005)]

    for (metric, unit, threshold) in metrics
        v1, v2 = get(time1, metric, nothing), get(time2, metric, nothing)
        if v1 !== nothing && v2 !== nothing && abs(v2 - v1) > threshold
            push!(comparison["differences"], Dict("metric"=>metric, "file1"=>v1, "file2"=>v2, "diff"=>v2-v1, "unit"=>unit))
        end
    end

    comparison["peaks_file1"] = [(p.freq, p.mag_db) for p in freq1["peaks"][1:min(3, length(freq1["peaks"]))]]
    comparison["peaks_file2"] = [(p.freq, p.mag_db) for p in freq2["peaks"][1:min(3, length(freq2["peaks"]))]]

    return comparison
end

# Returns (summary_string, status) where status is "PASS" | "WARN" | "FAIL"
function generate_summary(time_results, freq_results, freq_verification, problems, failures)
    parts = String[]

    if !isempty(freq_verification)
        for v in freq_verification
            if v.status == "FOUND"
                push!(parts, @sprintf("%.0fHz(%+.1fdB)", v.found, v.mag_db))
            else
                push!(parts, @sprintf("%.0fHz(MISSING)", v.expected))
            end
        end
    elseif !isempty(freq_results["peaks"])
        for p in freq_results["peaks"][1:min(2, length(freq_results["peaks"]))]
            push!(parts, @sprintf("%.0fHz", p.freq))
        end
    end

    if time_results["decay_time_ms"] !== nothing
        push!(parts, @sprintf("decay=%.0fms", time_results["decay_time_ms"]))
    end
    if time_results["signal_end_ms"] !== nothing
        push!(parts, @sprintf("end=%.0fms", time_results["signal_end_ms"]))
    end
    push!(parts, @sprintf("peak=%.1fdB", time_results["peak_db"]))

    if !isempty(failures)
        return ("FAIL: " * join([f.message for f in failures], ", "), "FAIL")
    elseif !isempty(problems)
        return ("WARN: " * join(parts, " ") * " [" * join([p.type for p in problems], ",") * "]", "WARN")
    else
        return ("OK: " * join(parts, " "), "PASS")
    end
end

function print_json(opts, time_results, freq_results, stft_results, freq_verification, problems, failures, score, ffmpeg_results=nothing, comparison=nothing, channels=[])
    result = Dict{String,Any}()

    # Schema version for forward compatibility
    result["schema_version"] = "1.2"

    if comparison !== nothing
        result["comparison"] = comparison
        result["summary"] = isempty(comparison["differences"]) ? "IDENTICAL" : "DIFFERENT"
        result["status"] = isempty(comparison["differences"]) ? "PASS" : "FAIL"
        result["score"] = nothing  # N/A for comparison
    else
        summary_text, status = generate_summary(time_results, freq_results, freq_verification, problems, failures)

        result["file"] = opts[:file]
        result["n_channels"] = max(1, length(channels))
        result["channel"] = isempty(channels) ? "mono" : opts[:channel]
        result["channels"] = channels
        result["reference"] = get(opts, :ref_info, nothing)
        result["status"] = status  # "PASS" | "WARN" | "FAIL"
        result["summary"] = summary_text
        result["score"] = opts[:score] ? score : nothing

        # Time domain (all fields guaranteed)
        result["time_domain"] = Dict(
            "attack_time_ms" => time_results["attack_time_ms"],
            "peak_time_ms" => time_results["peak_time_ms"],
            "peak_amplitude" => time_results["peak_amplitude"],
            "peak_db" => time_results["peak_db"],
            "decay_time_ms" => time_results["decay_time_ms"],  # may be null
            "signal_end_ms" => time_results["signal_end_ms"],  # may be null
            "rms" => time_results["rms"],
            "rms_db" => time_results["rms_db"],
            "dc_offset" => time_results["dc_offset"],
            "n_clipped" => time_results["n_clipped"]
        )

        # Frequency domain (all fields guaranteed)
        result["frequency_domain"] = Dict(
            "spectral_centroid" => freq_results["spectral_centroid"],
            "pitch_hz" => get(freq_results, "pitch_hz", nothing),   # cepstral f0; null if none
            "timbre" => get(freq_results, "timbre", Float64[]),     # cepstral fingerprint
            "top_peaks" => [Dict("freq_hz" => p.freq, "mag_db" => p.mag_db) for p in freq_results["peaks"]]
        )

        # Frequency verification (always present, may be empty array)
        result["frequency_verification"] = [Dict(
            "expected_hz" => v.expected,
            "found_hz" => v.found,      # null if not found
            "diff_hz" => v.diff_hz,     # null if not found
            "mag_db" => v.mag_db,       # null if not found
            "status" => v.status        # "FOUND" | "NOT_FOUND"
        ) for v in freq_verification]

        # Per-partial tracking (present only when --partials / --assert-partial-decay used)
        result["partial_tracking"] = [Dict(
            "freq_hz" => p.freq,
            "present" => p.present,
            "peak_time_ms" => p.peak_time_ms,
            "decay_time_ms" => p.decay_time_ms   # null if it never decayed below threshold
        ) for p in get(stft_results, "partials", [])]

        # Problems (always present, may be empty array)
        # problem.type enum: "dc_offset" | "clipping" | "silence" | "long_decay"
        result["problems"] = [Dict(
            "type" => p.type,
            "message" => p.message,
            "diagnostic" => p.diagnostic
        ) for p in problems]

        # Assertion failures (always present, may be empty array)
        result["assertion_failures"] = [Dict(
            "assertion" => f.assertion,
            "expected" => f.expected,
            "actual" => f.actual,
            "message" => f.message
        ) for f in failures]

        # Optional ffmpeg results
        result["ffmpeg"] = ffmpeg_results
    end

    # Escape a string per JSON rules: backslash first, then quote, then control
    # chars. Getting this wrong (e.g. a filename with a backslash or newline)
    # emits invalid JSON and breaks the jq pipelines this output is meant for.
    json_escape(s) = begin
        s = replace(s, "\\" => "\\\\")
        s = replace(s, "\"" => "\\\"")
        s = replace(s, "\n" => "\\n")
        s = replace(s, "\r" => "\\r")
        s = replace(s, "\t" => "\\t")
        s
    end
    function to_json(obj, indent=0)
        ind, ind1 = "  "^indent, "  "^(indent+1)
        if obj === nothing; return "null"
        elseif obj isa Bool; return obj ? "true" : "false"
        elseif obj isa Number; return (isnan(obj) || isinf(obj)) ? "null" : @sprintf("%.6g", obj)
        elseif obj isa AbstractString; return "\"" * json_escape(obj) * "\""
        elseif obj isa Tuple; return "[" * join([to_json(x, indent+1) for x in obj], ", ") * "]"
        elseif obj isa AbstractVector; return isempty(obj) ? "[]" : "[\n" * join([ind1 * to_json(x, indent+1) for x in obj], ",\n") * "\n" * ind * "]"
        elseif obj isa AbstractDict; return isempty(obj) ? "{}" : "{\n" * join([ind1 * "\"" * json_escape(string(k)) * "\": " * to_json(v, indent+1) for (k,v) in obj], ",\n") * "\n" * ind * "}"
        else; return "\"" * json_escape(string(obj)) * "\""
        end
    end
    println(to_json(result))
end

function print_verbose(time_results, freq_results, stft_results, freq_verification, problems, failures, score, ffmpeg_results, opts)
    summary_text, status = generate_summary(time_results, freq_results, freq_verification, problems, failures)

    println("=" ^ 60)
    println("AUDIO ANALYSIS: $(opts[:file])")
    println("=" ^ 60)
    println("\nSUMMARY: $summary_text")
    if opts[:score]
        println("SCORE: $(@sprintf("%.2f", score))")
    end
    println()

    if !isempty(problems)
        println("PROBLEMS")
        println("-" ^ 40)
        for p in problems
            println("  $(p.message) → $(p.diagnostic)")
        end
        println()
    end

    if !isempty(failures)
        println("FAILURES")
        println("-" ^ 40)
        for f in failures
            println("  $(f.message)")
        end
        println()
    end

    println("TIME DOMAIN")
    println("-" ^ 40)
    println("  Peak:    $(@sprintf("%.1f", time_results["peak_db"])) dBFS")
    println("  RMS:     $(@sprintf("%.1f", time_results["rms_db"])) dBFS")
    println("  DC:      $(@sprintf("%.5f", time_results["dc_offset"]))")
    dt = time_results["decay_time_ms"]
    println("  Decay:   $(dt !== nothing ? @sprintf("%.0f ms", dt) : "N/A")")
    se = time_results["signal_end_ms"]
    println("  End:     $(se !== nothing ? @sprintf("%.0f ms", se) : "N/A")")
    println()

    println("FREQUENCY DOMAIN")
    println("-" ^ 40)
    println("  Centroid: $(@sprintf("%.0f", freq_results["spectral_centroid"])) Hz")
    let p = get(freq_results, "pitch_hz", nothing)
        println("  Pitch:    $(p !== nothing ? @sprintf("%.0f Hz", p) : "N/A")")
    end
    println("  Top peaks:")
    for (i, p) in enumerate(freq_results["peaks"][1:min(5, length(freq_results["peaks"]))])
        println("    $(@sprintf("%7.1f", p.freq)) Hz  $(@sprintf("%+6.1f", p.mag_db)) dB")
    end

    if !isempty(freq_verification)
        println("\n  Frequency check:")
        for v in freq_verification
            if v.status == "FOUND"
                println("    $(@sprintf("%.0f", v.expected)) Hz → $(@sprintf("%.1f", v.found)) Hz ✓")
            else
                println("    $(@sprintf("%.0f", v.expected)) Hz → NOT FOUND ✗")
            end
        end
    end

    partials = get(stft_results, "partials", [])
    if !isempty(partials)
        println("\nPARTIAL TRACKING")
        println("-" ^ 40)
        for p in partials
            if !p.present
                println("  $(@sprintf("%7.1f", p.freq)) Hz  absent")
            else
                dt = p.decay_time_ms !== nothing ? @sprintf("decay=%.0fms", p.decay_time_ms) : "no decay"
                println("  $(@sprintf("%7.1f", p.freq)) Hz  peak@$(@sprintf("%.0f", p.peak_time_ms))ms  $dt")
            end
        end
    end

    if ffmpeg_results !== nothing && !isempty(ffmpeg_results) && !haskey(ffmpeg_results, "error")
        println("\nFFMPEG ASTATS")
        println("-" ^ 40)
        haskey(ffmpeg_results, "peak_level_db") && println("  Peak: $(@sprintf("%.1f", ffmpeg_results["peak_level_db"])) dB")
        haskey(ffmpeg_results, "rms_level_db") && println("  RMS:  $(@sprintf("%.1f", ffmpeg_results["rms_level_db"])) dB")
    end

    println("\n" * "=" ^ 60)
end

function print_comparison(comparison, opts)
    if opts[:json]
        print_json(opts, Dict(), Dict(), Dict(), [], [], [], 0.0, nothing, comparison)
        return
    end

    println("COMPARISON: $(comparison["file1"]) vs $(comparison["file2"])")
    if isempty(comparison["differences"])
        println("  No significant differences")
    else
        for d in comparison["differences"]
            println("  $(d["metric"]): $(d["file1"]) → $(d["file2"]) (Δ$(d["diff"]))")
        end
    end
end

function main()
    if length(ARGS) < 1
        println("""
dipstik (dipstik.jl) - Audio analysis for DSP development

Usage:
  julia dipstik.jl <file.wav> [options]
  julia dipstik.jl - --f32 --sr=44100    # stdin
  ./render | julia dipstik.jl - --f32    # pipeline

Options:
  --verbose          Full output (default: one-line summary)
  --json             JSON output (schema v1.2)
  --score            Include quality score (0.0-1.0)
  --ffmpeg           Include ffmpeg cross-validation
  --f32              Raw 32-bit float input (mono)
  --channel=mid      Analysed signal for stereo WAVs: left|right|mid|side; DC, clip, silence checked per channel
  --sr=44100         Sample rate for raw input
  --max-duration=30  Max input seconds (default: 30)
  --warn-is-fail     Treat warnings as failures (exit 1)
  --expect-silence   Expect silence (for bypass/mute tests)

Frequency:
  --freqs=f1,f2      Expected frequencies
  --strict           Fail if frequencies missing
  --freq-tol=30      Tolerance in Hz

Per-partial tracking (STFT):
  --partials                    Report per-partial decay for each --freqs target
  --assert-partial-decay=f:a:b  Assert freq f decays within a:b ms

Assertions:
  --assert-decay=a:b   Decay time range (ms)
  --assert-end=a:b     End time range (ms)
  --assert-peak=a:b    Peak level range (dBFS)
  --assert-no-dc=0.01  Max DC offset
  --assert-no-clip     No clipping
  --assert-rms=a:b     RMS level range (linear)
  --assert-centroid=a:b  Spectral centroid range (Hz)
  --assert-pitch=a:b   Cepstral pitch (f0) range (Hz)

Reference:
  --reference=ref.wav  Compare to reference (time, level, centroid, top peaks)
  --tolerance=10       Max % deviation (time metrics + centroid)
  --tolerance-db=1     Max dB deviation (level metrics)
  --assert-cepstral=N  Max cepstral distance vs reference (spectral-shape)

Compare:
  --compare f1 f2      Compare two files

Plots:
  julia dipstik.jl plot stft,wave --out-dir=DIR [--numbered] file[@t0] ...   (see src/plot.jl)

Exit codes: 0=PASS, 1=FAIL (or WARN with --warn-is-fail), 2=bad flag or input""")
        return 0
    end

    opts = parse_args(ARGS)

    if opts[:compare]
        if opts[:file] === nothing || opts[:file2] === nothing
            println(stderr, "Error: --compare needs two files")
            return 2
        end
        comparison = try
            compare_files(opts[:file], opts[:file2], opts)
        catch e
            println(stderr, "Error: " * (e isa ErrorException ? e.msg : sprint(showerror, e)))
            return 2
        end
        print_comparison(comparison, opts)
        return isempty(comparison["differences"]) ? 0 : 1
    end

    if opts[:file] === nothing
        println(stderr, "Error: No input file")
        return 2
    end

    chans, sr = try
        load_audio(opts)
    catch e
        println(stderr, "Error: " * (e isa ErrorException ? e.msg : sprint(showerror, e)))
        return 2
    end

    samples = select_channel(chans, opts[:channel])
    channels = analyze_channels(chans, sr, opts)

    # Guard against huge streams
    duration_s = length(samples) / sr
    if duration_s > opts[:max_duration]
        println(stderr, @sprintf("Error: Input too long (%.1fs > %.1fs max). Use --max-duration=N to increase.", duration_s, opts[:max_duration]))
        return 2
    end

    time_results = analyze_time_domain(samples, sr, decay_db=opts[:decay_db], end_db=opts[:end_db])
    attack_idx = max(1, Int(round(time_results["attack_time_ms"] * sr / 1000)))
    freq_results = analyze_frequency_domain(samples, sr, max_freq=opts[:max_freq], attack_idx=attack_idx)

    # Cepstrum-derived fields: pitch (quefrency peak) and a timbre fingerprint.
    output_cep = compute_cepstrum(samples, sr, attack_idx=attack_idx)
    freq_results["pitch_hz"] = cepstral_pitch(output_cep, sr)
    freq_results["timbre"] = timbre_fingerprint(output_cep)

    # Per-partial tracking runs only when requested (--partials) or when a
    # per-partial assertion needs it. Track the union of --freqs and any
    # asserted partial frequencies.
    track_freqs = Float64[]
    opts[:partials] && append!(track_freqs, opts[:freqs])
    for (f, _, _) in opts[:assert_partial_decay]
        push!(track_freqs, f)
    end
    track_freqs = unique(track_freqs)
    stft_results = Dict{String,Any}("partials" => [])
    if !isempty(track_freqs)
        stft_results = analyze_stft(samples, sr, attack_idx=attack_idx, freqs_to_track=track_freqs, decay_db=opts[:decay_db])
    end

    freq_verification = []
    if !isempty(opts[:freqs])
        # Always verify when frequencies are requested, even if the spectrum has
        # no peaks (silence / DC / broadband noise) — verify_frequencies reports
        # those as NOT_FOUND so --strict can fail. Skipping here would silently
        # pass the worst-case output.
        max_mag = isempty(freq_results["spectrum"]) ? 1.0 : maximum(freq_results["spectrum"])
        max_mag = max_mag > 0 ? max_mag : 1.0
        freq_verification = verify_frequencies(opts[:freqs], freq_results["peak_freqs"], freq_results["peak_mags"], max_mag, tolerance=opts[:freq_tol])
    end

    problems = detect_problems(time_results, opts)
    failures = check_assertions(opts, time_results, freq_results, freq_verification, stft_results)
    if !isempty(channels)
        # Per-channel checks replace the analysed signal's DC / clip / silence ones
        # (a silent mid with live channels, i.e. cancellation, is kept).
        silent_mid = any(p -> p.type == "silence", problems) && all(c -> c["rms"] >= SILENCE_RMS, channels)
        problems = filter(p -> !(p.type in ("dc_offset", "clipping", "silence")), problems)
        silent_mid && push!(problems, (type="silence", value=time_results["rms"],
            message=@sprintf("Near silence (%s) while channels are live: they cancel", opts[:channel]), diagnostic="polarity or phase between channels"))
        append!(problems, channel_problems(channels, opts))
        failures = filter(f -> !(f.assertion in ("assert_no_clip", "assert_no_dc")), failures)
        append!(failures, channel_failures(channels, opts))
    end

    # Reference comparison
    ref_failures = try
        check_reference(opts, time_results, freq_results, output_cep, sr)
    catch e
        println(stderr, "Error: " * (e isa ErrorException ? e.msg : sprint(showerror, e)))
        return 2
    end
    append!(failures, ref_failures)

    ffmpeg_results = nothing
    if opts[:ffmpeg] && opts[:file] != "-"
        ffmpeg_results = analyze_ffmpeg(opts[:file])
    end

    # Calculate quality score
    score = calculate_score(time_results, freq_verification, problems, failures, opts)

    # Generate summary and status
    summary_text, status = generate_summary(time_results, freq_results, freq_verification, problems, failures)

    # Output
    if opts[:json]
        print_json(opts, time_results, freq_results, stft_results, freq_verification, problems, failures, score, ffmpeg_results, nothing, channels)
    elseif opts[:verbose]
        print_verbose(time_results, freq_results, stft_results, freq_verification, problems, failures, score, ffmpeg_results, opts)
    else
        # One-line summary (default)
        if opts[:score]
            println("$summary_text [score=$(@sprintf("%.2f", score))]")
        else
            println(summary_text)
        end
    end

    # Exit code: failures always fail, warnings fail if --warn-is-fail
    if !isempty(failures)
        return 1
    elseif opts[:warn_is_fail] && !isempty(problems)
        return 1
    else
        return 0
    end
end

if !isempty(ARGS) && ARGS[1] == "layers"
    include(joinpath(@__DIR__, "src", "layers.jl"))
    exit(Base.invokelatest(layers_main, ARGS[2:end]))
end
if !isempty(ARGS) && ARGS[1] == "plot"
    include(joinpath(@__DIR__, "src", "plot.jl"))
    exit(Base.invokelatest(plot_main, ARGS[2:end]))
end
exit(main())
