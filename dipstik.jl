#!/usr/bin/env julia
# dipstik.jl - Audio analysis tool for DSP development
# Schema version: 1.0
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
# Assertions (exit 1 on failure):
#   --assert-decay=50:200   Decay time in range (ms)
#   --assert-end=400:500    Signal end time in range (ms)
#   --assert-peak=-12:0     Peak level in range (dBFS)
#   --assert-no-dc=0.01     DC offset below threshold
#   --assert-no-clip        No clipping
#   --assert-rms=MIN:MAX    RMS level in range (linear, for silence checks)
#
# Reference comparison:
#   --reference=file.wav    Compare against reference file
#   --tolerance=10          Max % deviation from reference (default: 10)
#
# Comparison mode:
#   --compare <file1> <file2>   Compare two files

using WAV
using FFTW
using Statistics
using Printf

function parse_args(args)
    opts = Dict(
        :file => nothing,
        :file2 => nothing,
        :compare => false,
        :freqs => Float64[],
        :strict => false,
        :freq_tol => 30.0,
        :decay_db => -20.0,
        :end_db => -60.0,
        :max_freq => 5000.0,
        :stft => false,
        :json => false,
        :verbose => false,
        :ffmpeg => false,
        :f32 => false,
        :sr => 44100.0,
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
        # Reference
        :reference => nothing,
        :tolerance => 10.0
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
        elseif arg == "--stft"
            opts[:stft] = true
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
        elseif startswith(arg, "--reference=")
            opts[:reference] = arg[13:end]
        elseif startswith(arg, "--tolerance=")
            opts[:tolerance] = parse(Float64, arg[13:end])
        elseif !startswith(arg, "-") || arg == "-"
            if opts[:file] === nothing
                opts[:file] = arg
            elseif opts[:file2] === nothing
                opts[:file2] = arg
            end
        end
        i += 1
    end

    return opts
end

# Load audio from file or stdin
function load_audio(opts)
    if opts[:file] == "-"
        # Read from stdin
        if !opts[:f32]
            error("Stdin requires --f32 flag")
        end
        data = read(stdin)
        samples = reinterpret(Float32, data)
        return Float64.(samples), opts[:sr]
    elseif opts[:f32]
        # Raw f32 file
        data = read(opts[:file])
        samples = reinterpret(Float32, data)
        return Float64.(samples), opts[:sr]
    else
        # WAV file
        samples, sr = wavread(opts[:file])
        return vec(Float64.(samples[:, 1])), sr
    end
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
                if j != i && x[j] >= x[i]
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

function detect_problems(samples, sr, time_results, freq_results, opts)
    problems = []

    dc_offset = mean(samples)
    if abs(dc_offset) > 0.01
        push!(problems, (
            type = "dc_offset",
            value = dc_offset,
            message = @sprintf("DC offset: %.4f", dc_offset),
            diagnostic = "check highpass filter or integration"
        ))
    end

    n_clipped = count(x -> abs(x) >= 0.999, samples)
    if n_clipped > 0
        push!(problems, (
            type = "clipping",
            value = n_clipped,
            message = @sprintf("Clipping: %d samples", n_clipped),
            diagnostic = "reduce output level"
        ))
    end

    rms = sqrt(mean(samples .^ 2))
    # Don't flag silence as a problem when --expect-silence is set
    if rms < 0.001 && !opts[:expect_silence]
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
function calculate_score(time_results, freq_results, freq_verification, problems, failures, opts)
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
    results["n_clipped"] = count(x -> abs(x) >= 0.999, samples)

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
    active_end = min(n_samples, attack_idx + Int(round(sr * 0.5)))
    active_samples = samples[active_start:active_end]

    nfft = max(8192, nextpow(2, length(active_samples)))
    padded = zeros(nfft)
    padded[1:length(active_samples)] = active_samples

    spectrum = abs.(fft(padded))
    freqs = (0:nfft-1) * sr / nfft

    freq_mask = freqs .< max_freq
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

function analyze_stft(samples, sr; attack_idx=1, freqs_to_track=Float64[])
    results = Dict{String,Any}()
    n_samples = length(samples)

    active_start = max(1, attack_idx - 100)
    active_end = min(n_samples, attack_idx + Int(round(sr * 0.5)))
    active_samples = samples[active_start:active_end]

    stft_window = 1024
    stft_hop = 256
    stft_nfft = 2048

    hann = 0.5 .- 0.5 .* cos.(2π .* (0:stft_window-1) ./ stft_window)

    n_frames = div(length(active_samples) - stft_window, stft_hop) + 1
    if n_frames < 1
        return results
    end

    stft_result = zeros(ComplexF64, stft_nfft, n_frames)

    for frame in 1:n_frames
        start_idx = (frame - 1) * stft_hop + 1
        end_idx = start_idx + stft_window - 1
        if end_idx <= length(active_samples)
            windowed = active_samples[start_idx:end_idx] .* hann
            padded_frame = zeros(stft_nfft)
            padded_frame[1:stft_window] = windowed
            stft_result[:, frame] = fft(padded_frame)
        end
    end

    stft_mag = 20 .* log10.(abs.(stft_result) .+ 1e-10)
    stft_freqs = (0:stft_nfft-1) * sr / stft_nfft
    stft_times = ((0:n_frames-1) .* stft_hop .+ active_start) ./ sr .* 1000

    if !isempty(freqs_to_track)
        tracked = Dict{Float64, Vector{Float64}}()
        for f in freqs_to_track
            freq_idx = argmin(abs.(stft_freqs .- f))
            tracked[f] = stft_mag[freq_idx, :]
        end
        results["tracked_frequencies"] = tracked
    end

    results["times_ms"] = stft_times
    results["frequencies"] = stft_freqs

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
        output = read(`sh -c "ffmpeg -hide_banner -i '$filepath' -af astats -f null - 2>&1"`, String)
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

function check_assertions(opts, time_results, freq_results, freq_verification, problems)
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
        if rms > 0.001
            push!(failures, (assertion="expect_silence", expected=0.001, actual=rms, message=@sprintf("expected silence, got RMS=%.4f", rms)))
        end
        peak = time_results["peak_amplitude_abs"]
        if peak > 0.01
            push!(failures, (assertion="expect_silence", expected=0.01, actual=peak, message=@sprintf("expected silence, got peak=%.4f", peak)))
        end
    end

    return failures
end

function check_reference(opts, time_results, freq_results)
    failures = []

    if opts[:reference] === nothing
        return failures
    end

    # Load reference
    ref_samples, ref_sr = wavread(opts[:reference])
    ref_samples = vec(Float64.(ref_samples[:, 1]))

    ref_time = analyze_time_domain(ref_samples, ref_sr, decay_db=opts[:decay_db], end_db=opts[:end_db])

    tol = opts[:tolerance] / 100.0

    # Compare key metrics
    metrics = [
        ("decay_time_ms", "decay"),
        ("signal_end_ms", "end"),
        ("peak_db", "peak"),
    ]

    for (key, name) in metrics
        actual = time_results[key]
        expected = ref_time[key]
        if actual !== nothing && expected !== nothing && expected != 0
            pct_diff = abs(actual - expected) / abs(expected) * 100
            if pct_diff > opts[:tolerance]
                push!(failures, (
                    assertion = "reference",
                    expected = expected,
                    actual = actual,
                    message = @sprintf("%s: %.1f vs ref %.1f (%.0f%% diff)", name, actual, expected, pct_diff)
                ))
            end
        end
    end

    return failures
end

function compare_files(file1, file2, opts)
    samples1, sr1 = opts[:f32] ? (let d=read(file1); (Float64.(reinterpret(Float32,d)), opts[:sr]) end) : (let (s,r)=wavread(file1); (vec(Float64.(s[:,1])),r) end)
    samples2, sr2 = opts[:f32] ? (let d=read(file2); (Float64.(reinterpret(Float32,d)), opts[:sr]) end) : (let (s,r)=wavread(file2); (vec(Float64.(s[:,1])),r) end)

    time1 = analyze_time_domain(samples1, sr1, decay_db=opts[:decay_db], end_db=opts[:end_db])
    time2 = analyze_time_domain(samples2, sr2, decay_db=opts[:decay_db], end_db=opts[:end_db])

    attack1 = Int(round(time1["attack_time_ms"] * sr1 / 1000))
    attack2 = Int(round(time2["attack_time_ms"] * sr2 / 1000))
    freq1 = analyze_frequency_domain(samples1, sr1, max_freq=opts[:max_freq], attack_idx=attack1)
    freq2 = analyze_frequency_domain(samples2, sr2, max_freq=opts[:max_freq], attack_idx=attack2)

    comparison = Dict{String,Any}("file1" => file1, "file2" => file2, "differences" => [])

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

function print_json(opts, time_results, freq_results, stft_results, freq_verification, problems, failures, score, ffmpeg_results=nothing, comparison=nothing)
    result = Dict{String,Any}()

    # Schema version for forward compatibility
    result["schema_version"] = "1.0"

    if comparison !== nothing
        result["comparison"] = comparison
        result["summary"] = isempty(comparison["differences"]) ? "IDENTICAL" : "DIFFERENT"
        result["status"] = isempty(comparison["differences"]) ? "PASS" : "FAIL"
        result["score"] = nothing  # N/A for comparison
    else
        summary_text, status = generate_summary(time_results, freq_results, freq_verification, problems, failures)

        result["file"] = opts[:file]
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

    function to_json(obj, indent=0)
        ind, ind1 = "  "^indent, "  "^(indent+1)
        if obj === nothing; return "null"
        elseif obj isa Bool; return obj ? "true" : "false"
        elseif obj isa Number; return (isnan(obj) || isinf(obj)) ? "null" : @sprintf("%.6g", obj)
        elseif obj isa AbstractString; return "\"" * replace(obj, "\"" => "\\\"") * "\""
        elseif obj isa Tuple; return "[" * join([to_json(x, indent+1) for x in obj], ", ") * "]"
        elseif obj isa AbstractVector; return isempty(obj) ? "[]" : "[\n" * join([ind1 * to_json(x, indent+1) for x in obj], ",\n") * "\n" * ind * "]"
        elseif obj isa AbstractDict; return isempty(obj) ? "{}" : "{\n" * join([ind1 * "\"$k\": " * to_json(v, indent+1) for (k,v) in obj], ",\n") * "\n" * ind * "}"
        else; return "\"" * string(obj) * "\""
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
  --json             JSON output (schema v1.0)
  --score            Include quality score (0.0-1.0)
  --ffmpeg           Include ffmpeg cross-validation
  --f32              Raw 32-bit float input
  --sr=44100         Sample rate for raw input
  --max-duration=30  Max input seconds (default: 30)
  --warn-is-fail     Treat warnings as failures (exit 1)
  --expect-silence   Expect silence (for bypass/mute tests)

Frequency:
  --freqs=f1,f2      Expected frequencies
  --strict           Fail if frequencies missing
  --freq-tol=30      Tolerance in Hz

Assertions:
  --assert-decay=a:b   Decay time range (ms)
  --assert-end=a:b     End time range (ms)
  --assert-peak=a:b    Peak level range (dBFS)
  --assert-no-dc=0.01  Max DC offset
  --assert-no-clip     No clipping
  --assert-rms=a:b     RMS level range (linear)

Reference:
  --reference=ref.wav  Compare to reference
  --tolerance=10       Max % deviation

Compare:
  --compare f1 f2      Compare two files

Exit codes: 0=PASS, 1=FAIL (or WARN with --warn-is-fail)""")
        return 0
    end

    opts = parse_args(ARGS)

    if opts[:compare]
        if opts[:file] === nothing || opts[:file2] === nothing
            println("Error: --compare needs two files")
            return 1
        end
        comparison = compare_files(opts[:file], opts[:file2], opts)
        print_comparison(comparison, opts)
        return isempty(comparison["differences"]) ? 0 : 1
    end

    if opts[:file] === nothing
        println("Error: No input file")
        return 1
    end

    if opts[:file] != "-" && !opts[:f32] && !isfile(opts[:file])
        println("Error: File not found: $(opts[:file])")
        return 1
    end

    samples, sr = load_audio(opts)

    # Guard against huge streams
    duration_s = length(samples) / sr
    if duration_s > opts[:max_duration]
        println(@sprintf("Error: Input too long (%.1fs > %.1fs max). Use --max-duration=N to increase.", duration_s, opts[:max_duration]))
        return 1
    end

    time_results = analyze_time_domain(samples, sr, decay_db=opts[:decay_db], end_db=opts[:end_db])
    attack_idx = max(1, Int(round(time_results["attack_time_ms"] * sr / 1000)))
    freq_results = analyze_frequency_domain(samples, sr, max_freq=opts[:max_freq], attack_idx=attack_idx)

    stft_results = Dict()
    if opts[:stft]
        stft_results = analyze_stft(samples, sr, attack_idx=attack_idx, freqs_to_track=opts[:freqs])
    end

    freq_verification = []
    if !isempty(opts[:freqs]) && !isempty(freq_results["peak_mags"])
        max_mag = maximum(freq_results["spectrum"])
        freq_verification = verify_frequencies(opts[:freqs], freq_results["peak_freqs"], freq_results["peak_mags"], max_mag, tolerance=opts[:freq_tol])
    end

    problems = detect_problems(samples, sr, time_results, freq_results, opts)
    failures = check_assertions(opts, time_results, freq_results, freq_verification, problems)

    # Reference comparison
    ref_failures = check_reference(opts, time_results, freq_results)
    append!(failures, ref_failures)

    ffmpeg_results = nothing
    if opts[:ffmpeg] && opts[:file] != "-"
        ffmpeg_results = analyze_ffmpeg(opts[:file])
    end

    # Calculate quality score
    score = calculate_score(time_results, freq_results, freq_verification, problems, failures, opts)

    # Generate summary and status
    summary_text, status = generate_summary(time_results, freq_results, freq_verification, problems, failures)

    # Output
    if opts[:json]
        print_json(opts, time_results, freq_results, stft_results, freq_verification, problems, failures, score, ffmpeg_results)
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

exit(main())
