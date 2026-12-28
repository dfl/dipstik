# dipstik layers: spectrogram layers and residue audio for an interactive A/B page (soundcheck's
# run page). Every file is aligned to the first and gain-matched, then drawn on one time/frequency
# grid with one dB scale, so the images can be swapped in place (blink) and compared cell by cell
# (changes). Loads no CairoMakie.
#
#   julia dipstik.jl layers --out-dir=DIR ref.wav a.wav[@t0] ... [--win=30 --floor=65 --dead=3]
#
# Writes into DIR:
#   layers.json             grid, per-file lag and gain, change shares, file names (see docs/layers.md)
#   <label>.png             each file, magma, 0 dB = loudest cell of the first file
#   changes-<label>.png     each file after the first against the first, five categories
#   <label>-residual.wav    renders that correlate > 0.9 with the first: sample-by-sample difference
#   <label>-lacks.wav       otherwise: what the first file has that this one lacks (spectral residue)
#   <label>-adds.wav        and what this one adds

using PNGFiles, ColorTypes, ColorSchemes, FixedPointNumbers, WAV, Printf
include(joinpath(@__DIR__, "load.jl"))

# Category names as nih-faust-jit's spectrogram comparison. Colours form one diverging scale:
# blue on the first file's side, orange on the other's, pale tints for the milder categories,
# grey in the middle (blue/orange stays distinct for most colour-blind readers).
const CHANGE_CATS = ["adds", "louder", "same", "quieter", "lacks"]
const CHANGE_RGB = Dict(
    "adds"    => (1.00, 0.52, 0.08),   # strong orange: energy where the first file has (almost) none
    "louder"  => (1.00, 0.78, 0.50),   # light orange
    "same"    => (0.55, 0.57, 0.60),   # grey, dimmed
    "quieter" => (0.55, 0.78, 1.00),   # light blue
    "lacks"   => (0.20, 0.55, 1.00))   # strong blue: the first file has energy this one lacks
const CHANGE_TEXT = Dict("adds" => "adds", "louder" => "louder", "same" => "same",
    "quieter" => "quieter", "lacks" => "lacks")

function layers_usage()
    println(stderr, """
Usage: julia dipstik.jl layers --out-dir=DIR first.wav other.wav[@t0] ...
  --len=S      seconds from each t0 (default: to the end)
  --win=30     STFT window ms
  --floor=65   dB range below the first file's loudest cell
  --dead=3     changes: differences within +-dB count as "same"
  --fmin=40 --fmax=16000 --rows=360 --cols=2400   grid (log frequency rows, time columns)
  --channel=mid  left|right|mid|side for stereo files""")
end

function parse_layers_args(args)
    o = Dict{Symbol,Any}(:files => String[], :out_dir => nothing, :len => 0.0, :win => 30.0, :floor => 65.0,
        :dead => 3.0, :fmin => 40.0, :fmax => 16000.0, :rows => 360, :cols => 2400, :channel => "mid")
    for a in args
        key, _, val = partition_arg(a)
        if key == "--out-dir"; o[:out_dir] = val
        elseif key in ("--len", "--win", "--floor", "--dead", "--fmin", "--fmax"); o[Symbol(key[3:end])] = parse(Float64, val)
        elseif key in ("--rows", "--cols"); o[Symbol(key[3:end])] = parse(Int, val)
        elseif key == "--channel"
            val in CHANNELS || (println(stderr, "Error: --channel must be one of $(join(CHANNELS, "|"))"); exit(2))
            o[:channel] = val
        elseif a in ("-h", "--help"); layers_usage(); exit(0)
        elseif startswith(a, "-"); println(stderr, "Error: unknown layers option: $a"); layers_usage(); exit(2)
        else push!(o[:files], a)
        end
    end
    isempty(o[:files]) && (println(stderr, "Error: no input files"); layers_usage(); exit(2))
    o[:out_dir] === nothing && (println(stderr, "Error: need --out-dir=DIR"); exit(2))
    return o
end

# Each file aligned to the first (positive lag: the file is late, file time = first time + lag)
# and gain-matched on gated RMS over the overlap. Returns (label, lag samples, gain dB, y).
function align_all(sigs)
    base = sigs[1]; n = length(base.x)
    map(enumerate(sigs)) do (j, s)
        s.sr == base.sr || error("layers needs equal sample rates: $(base.label) $(base.sr), $(s.label) $(s.sr)")
        j == 1 && return (label=s.label, lag=0, gain_db=0.0, y=Float64.(base.x), a=1, b=n)
        lag = align_lag(base.x, s.x, s.sr)
        y = shift_signal(s.x, lag, n)
        a = lag < 0 ? 1 - lag : 1
        b = min(n, length(s.x) - lag)
        b > a + 64 || error("$(s.label) and $(base.label) do not overlap after a $(lag)-sample shift")
        g = 20 * log10(gated_rms(base.x[a:b], s.sr) / (gated_rms(y[a:b], s.sr) + 1e-12))
        (label=s.label, lag=lag, gain_db=g, y=y .* 10^(g / 20), a=a, b=b)   # a:b = overlap in the first file's samples
    end
end

# dB grids [frame, row] on a shared log-frequency grid, 0 dB = loudest cell of the first file.
function layer_grids(ali, sr, o)
    fmax = min(o[:fmax], sr / 2 * 0.95)
    dur = length(ali[1].y) / sr
    cols = clamp(ceil(Int, dur / 0.005), 1, o[:cols])
    grids = map(ali) do a
        t, f, d = stft_db(a.y, sr, o[:win]; normalize=false)
        t, d = pool_frames(t, d, cols)
        lf, g = log_grid(f, d, o[:fmin], fmax, o[:rows])
        (t=t, lf=lf, g=g)
    end
    nf = minimum(size(g.g, 1) for g in grids)
    top = maximum(grids[1].g)
    G = [g.g[1:nf, :] .- top for g in grids]
    hop_s = length(grids[1].t) > 1 ? grids[1].t[2] - grids[1].t[1] : dur
    return (G=G, hop_s=hop_s, fmax=fmax, lf=grids[1].lf)
end

# [frame, row] -> image rows top = high frequency
to_image(M) = permutedims(M)[end:-1:1, :]

function layer_rgb(D, floor_db)
    cs = ColorSchemes.magma
    map(v -> RGB{N0f8}(get(cs, clamp((v + floor_db) / floor_db, 0, 1))), to_image(D))
end

box3(M) = [mean(@view M[max(1, i-1):min(end, i+1), max(1, j-1):min(end, j+1)]) for i in axes(M, 1), j in axes(M, 2)]

# Category per cell of Y (this file) against B (the first file), both dB re the first file's top.
function change_category(b, y, floor_db, dead)
    max(b, y) < -floor_db && return 0
    d = y - b
    abs(d) < dead && return 3
    d > 0 ? (b < -floor_db + 10 ? 1 : 2) : (y < -floor_db + 10 ? 5 : 4)
end

# Residue audio -> the categories it contains, for the highlighted ("focus") images.
const FOCUS = Dict("lacks" => [4, 5], "adds" => [1, 2], "both" => [1, 2, 4, 5], "residual" => [1, 2, 4, 5])

# `focus`: category numbers to keep bright; every other sounding cell is drawn faint.
function change_cell(b, y, floor_db, dead; focus=nothing)
    c = change_category(b, y, floor_db, dead)
    c == 0 && return RGB{N0f8}(0, 0, 0)
    v = (max(b, y) + floor_db) / floor_db
    grey = CHANGE_RGB["same"]
    focus !== nothing && !(c in focus) && return RGB{N0f8}((clamp.(grey .* 0.12v, 0, 1))...)
    c == 3 && return RGB{N0f8}((clamp.(grey .* (0.12 + 0.45v), 0, 1))...)   # same: dim, so colour stands out
    col = CHANGE_RGB[CHANGE_CATS[c]]
    focus !== nothing && return RGB{N0f8}((clamp.(col .* (0.55 + 0.45v), 0, 1))...)   # highlighted: full colour
    w = 0.6 + 0.4 * min(1.0, (abs(y - b) - dead) / 9)   # at least 60% colour once past the dead zone
    RGB{N0f8}((clamp.((grey .* 0.5 .* (1 - w) .+ col .* w) .* (0.35 + 0.65v), 0, 1))...)
end

# `ov` = (a, b overlap in samples, hop_s, sr, margin s): cells outside it (zero padding from the shift) are
# left out, so the padded end does not show as "lacks".
function changes(B, Y, lf, floor_db, dead; ov=nothing)
    B = copy(B); Y = copy(Y)
    if ov !== nothing
        (a, b, hop_s, sr, margin) = ov   # margin: half a window, whose frames straddle the cut
        out = [!((a - 1) / sr + margin <= (k - 1) * hop_s <= (b - 1) / sr - margin) for k in axes(B, 1)]
        B[out, :] .= -300; Y[out, :] .= -300
    end
    Bs, Ys = box3(B), box3(Y)
    img = to_image([change_cell(Bs[i, j], Ys[i, j], floor_db, dead) for i in axes(Bs, 1), j in axes(Bs, 2)])
    focus = Dict(name => to_image([change_cell(Bs[i, j], Ys[i, j], floor_db, dead; focus=f) for i in axes(Bs, 1), j in axes(Bs, 2)])
                 for (name, f) in FOCUS)
    cats = [change_category(Bs[i, j], Ys[i, j], floor_db, dead) for i in axes(Bs, 1), j in axes(Bs, 2)]
    sounding = count(>(0), cats)
    shares = Dict{String,Any}()
    for (k, name) in enumerate(CHANGE_CATS)
        m = cats .== k
        n = count(m)
        # where most of it is: the frequency row range holding the middle half of the cells
        rows = [j for i in axes(m, 1), j in axes(m, 2) if m[i, j]]
        band = n == 0 ? nothing : [round(10^lf[clamp(round(Int, quantile(rows, q)), 1, length(lf))]) for q in (0.25, 0.75)]
        shares[name] = Dict("share" => sounding == 0 ? 0.0 : round(n / sounding, digits=3), "band_hz" => band)
    end
    return img, shares, focus
end

# Complex STFT / ISTFT (Hann, hop N/4) for the spectral residue.
function cstft(x, n, hop)
    w = hann(n); nfr = max(1, cld(length(x) + n, hop))
    xp = vcat(zeros(n), x, zeros(2n))
    p = plan_rfft(zeros(n))
    reduce(hcat, [p * (xp[(k-1)*hop+1:(k-1)*hop+n] .* w) for k in 1:nfr])
end

function cistft(S, n, hop, len)
    w = hann(n); nfr = size(S, 2)
    y = zeros((nfr - 1) * hop + n); ws = zeros(length(y))
    for k in 1:nfr
        r = (k-1)*hop+1:(k-1)*hop+n
        y[r] .+= irfft(S[:, k], n) .* w
        ws[r] .+= w .^ 2
    end
    y ./= max.(ws, 1e-8)
    return y[n+1:min(end, n + len)]
end

function write_audio(path, x, sr)
    wavwrite(reshape(Float64.(x), :, 1), path; Fs=sr, nbits=24, compression=WAV.WAVE_FORMAT_PCM)
end

function residue(base, s, a, sr, dir)
    r = residual_stats(base.x, s.x, sr)
    n = length(base.x)
    if r.corr > 0.9
        x = zeros(n); x[r.a:r.b] .= r.residual
        pk = maximum(abs, x)
        g = pk > 0 ? -1 - 20 * log10(pk) : 0.0
        f = "$(a.label)-residual.wav"
        write_audio(joinpath(dir, f), x .* 10^(g / 20), sr)
        return Dict("kind" => "sample", "corr" => round(r.corr, digits=5), "gain_db" => round(g, digits=1),
            "rms_db" => round(r.rms_db, digits=1), "files" => [Dict("name" => "residual", "file" => f)])
    end
    nn = nextpow(2, round(Int, 0.046 * sr)); hop = nn ÷ 4
    B = cstft(Float64.(base.x), nn, hop); Y = cstft(a.y, nn, hop)
    m = min(size(B, 2), size(Y, 2)); B = B[:, 1:m]; Y = Y[:, 1:m]
    unit(z) = z / (abs(z) + 1e-12)
    lacks = cistft(max.(abs.(B) .- abs.(Y), 0) .* unit.(B), nn, hop, n)
    adds = cistft(max.(abs.(Y) .- abs.(B), 0) .* unit.(Y), nn, hop, n)
    both = lacks .+ adds
    pk = max(maximum(abs, lacks), maximum(abs, adds), maximum(abs, both))   # one gain for all three
    g = pk > 0 ? -3 - 20 * log10(pk) : 0.0
    files = []
    for (name, x) in (("lacks", lacks), ("adds", adds), ("both", both))
        f = "$(a.label)-$name.wav"
        write_audio(joinpath(dir, f), x .* 10^(g / 20), sr)
        push!(files, Dict("name" => name, "file" => f))
    end
    return Dict("kind" => "spectral", "corr" => round(r.corr, digits=5), "gain_db" => round(g, digits=1), "files" => files)
end

hexcol(c) = "#" * join(string(round(Int, 255v), base=16, pad=2) for v in c)

function compute_layers(sigs, o)
    sr = sigs[1].sr
    ali = align_all(sigs)
    L = layer_grids(ali, sr, o)
    return (ali=ali, L=L, sr=sr)
end

function layers_main(args)
    o = parse_layers_args(args)
    try
        sigs = [load_for_plot(f, o) for f in o[:files]]
        dir = o[:out_dir]; mkpath(dir)
        (; ali, L, sr) = compute_layers(sigs, o)
        files = []
        for (j, a) in enumerate(ali)
            img = "$(a.label).png"
            PNGFiles.save(joinpath(dir, img), layer_rgb(L.G[j], o[:floor]))
            e = Dict{String,Any}("label" => a.label, "image" => img, "lag_s" => a.lag / sr,
                "gain_db" => round(a.gain_db, digits=2), "t0" => sigs[j].t0, "changes" => nothing, "residue" => nothing)
            if j > 1
                cimg, shares, focus = changes(L.G[1], L.G[j], L.lf, o[:floor], o[:dead]; ov=(a.a, a.b, L.hop_s, sr, o[:win] / 2000))
                e["changes"] = "changes-$(a.label).png"
                e["change_shares"] = shares
                PNGFiles.save(joinpath(dir, e["changes"]), cimg)
                e["residue"] = residue(sigs[1], sigs[j], a, sr, dir)
                # the changes picture with only what each residue file contains kept bright
                for r in e["residue"]["files"]
                    r["image"] = "changes-$(a.label)-$(r["name"]).png"
                    PNGFiles.save(joinpath(dir, r["image"]), focus[r["name"]])
                end
            end
            push!(files, e)
        end
        meta = Dict{String,Any}("schema" => 1, "base" => ali[1].label, "sample_rate" => sr,
            "duration" => length(ali[1].y) / sr, "win_ms" => o[:win], "hop_s" => L.hop_s, "n_frames" => size(L.G[1], 1),
            "f_min" => o[:fmin], "f_max" => L.fmax, "n_rows" => o[:rows], "scale" => "log",
            "floor_db" => o[:floor], "dead_db" => o[:dead],
            "colors" => Dict(k => hexcol(v) for (k, v) in CHANGE_RGB), "files" => files)
        open(joinpath(dir, "layers.json"), "w") do io
            write(io, json_string(meta))
        end
        println(joinpath(dir, "layers.json"))
        return 0
    catch e
        println(stderr, "Error (layers): " * (e isa ErrorException ? e.msg : sprint(showerror, e)))
        return 1
    end
end

# Minimal JSON for Dict / Vector / String / Number / Bool / nothing.
function json_string(x)
    x === nothing && return "null"
    x isa Bool && return string(x)
    x isa Integer && return string(x)
    x isa AbstractFloat && return isfinite(x) ? string(round(x, sigdigits=7)) : "null"
    x isa AbstractString && return "\"" * escape_string(x) * "\""
    x isa AbstractDict && return "{" * join(("\"$(escape_string(string(k)))\": " * json_string(v) for (k, v) in sort(collect(x), by=first)), ", ") * "}"
    x isa Union{AbstractVector,Tuple} && return "[" * join((json_string(v) for v in x), ", ") * "]"
    error("json: cannot encode $(typeof(x))")
end
