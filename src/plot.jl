# dipstik plot: comparison plots. Included by dipstik.jl only for `dipstik.jl plot ...`, so the
# checks never load CairoMakie. Uses load_channels / select_channel from dipstik.jl.
#
#   julia dipstik.jl plot stft,wave --out-dir=DIR [--numbered] ref.wav a.wav b.wav[@t0] ...
#   julia dipstik.jl plot stft --out=x.png real.wav@12.3 model.wav@0.5 --len=1.5 --win=30 --f0=98.2
#
# Files are drawn in the order given (put the reference first); the label is the file name
# without extension. @t0 = seconds where that file's window starts.

using CairoMakie

const PLOT_KINDS = ["stft", "wave"]
const PLOT_NUMBER = Dict("stft" => 1, "wave" => 2, "diff" => 3, "ltas" => 4, "env" => 5)
const PLOT_MAX_W = 2200   # px; keeps images readable when opened as a picture
const ENV_COLOR = :darkorange
const WAVE_COLOR = "#2b6cb0"

function plot_usage()
    println(stderr, """
Usage: julia dipstik.jl plot <kind[,kind..]> (--out=FILE | --out-dir=DIR [--numbered]) file[@t0] ...
Kinds: $(join(PLOT_KINDS, ", "))
  --len=S        seconds from each t0 (default: to the end)
  --win=30       STFT window ms (5-10 clicks/attacks, 20-30 fast notes, 60+ single partials)
  --fmax=5000    top of the linear STFT panel (Hz)
  --floor=65     dB range below each file's loudest bin
  --f0=HZ[,HZ]   label the linear STFT axis in harmonics (one per file, last one repeats)
  --zoom=LEN@T   wave: add a zoomed column, LEN seconds from T
  --channel=mid  left|right|mid|side for stereo files""")
end

function parse_plot_args(args)
    o = Dict{Symbol,Any}(:kinds => String[], :files => String[], :out => nothing, :out_dir => nothing,
        :numbered => false, :len => 0.0, :win => 30.0, :fmax => 5000.0, :floor => 65.0, :f0 => Float64[],
        :zoom => nothing, :channel => "mid")
    isempty(args) && (plot_usage(); exit(2))
    o[:kinds] = String.(split(args[1], ","))
    for k in o[:kinds]
        k in PLOT_KINDS || (println(stderr, "Error: unknown plot kind: $k"); plot_usage(); exit(2))
    end
    for a in args[2:end]
        key, _, val = partition_arg(a)
        if key == "--out"; o[:out] = val
        elseif key == "--out-dir"; o[:out_dir] = val
        elseif a == "--numbered"; o[:numbered] = true
        elseif key == "--len"; o[:len] = parse(Float64, val)
        elseif key == "--win"; o[:win] = parse(Float64, val)
        elseif key == "--fmax"; o[:fmax] = parse(Float64, val)
        elseif key == "--floor"; o[:floor] = parse(Float64, val)
        elseif key == "--f0"; o[:f0] = parse.(Float64, split(val, ","))
        elseif key == "--zoom"
            l, _, t = rpartition_at(val)
            o[:zoom] = (parse(Float64, l), isempty(t) ? 0.0 : parse(Float64, t))
        elseif key == "--channel"
            val in CHANNELS || (println(stderr, "Error: --channel must be one of $(join(CHANNELS, "|"))"); exit(2))
            o[:channel] = val
        elseif startswith(a, "-"); println(stderr, "Error: unknown plot option: $a"); exit(2)
        else push!(o[:files], a)
        end
    end
    isempty(o[:files]) && (println(stderr, "Error: no input files"); exit(2))
    if o[:out] === nothing && o[:out_dir] === nothing
        println(stderr, "Error: need --out=FILE or --out-dir=DIR"); exit(2)
    end
    if o[:out] !== nothing && length(o[:kinds]) > 1
        println(stderr, "Error: --out takes one kind; use --out-dir for several"); exit(2)
    end
    return o
end

function partition_arg(a)
    i = findfirst('=', a)
    i === nothing ? (a, "", "") : (a[1:i-1], "=", a[i+1:end])
end

function rpartition_at(s)
    i = findlast('@', s)
    i === nothing ? (s, "", "") : (s[1:i-1], "@", s[i+1:end])
end

# path[@t0] -> (label, mono signal from t0 for len seconds, sr, t0)
function load_for_plot(spec, o)
    path, at, t = rpartition_at(spec)
    if isempty(at) || !occursin(r"^[0-9]*\.?[0-9]+$", t)
        path, t = spec, ""
    end
    t0 = isempty(t) ? 0.0 : parse(Float64, t)
    m, sr = load_channels(path, Dict(:f32 => false))
    x = select_channel(m, o[:channel])
    a = clamp(floor(Int, t0 * sr) + 1, 1, length(x))
    b = o[:len] > 0 ? min(length(x), a + floor(Int, o[:len] * sr) - 1) : length(x)
    label = splitext(basename(path))[1]
    return (label=label, x=x[a:b], sr=Float64(sr), t0=t0)
end

# Hann-windowed STFT in dB, 0 dB at the loudest bin. Hop = N/16 as in stft_ab.py.
function stft_db(x, sr, win_ms)
    n = max(32, round(Int, win_ms * sr / 1000))
    hop = max(1, n ÷ 16)
    nfft = max(8192, nextpow(2, n))
    w = 0.5 .- 0.5 .* cos.(2π .* (0:n-1) ./ n)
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
    d .-= maximum(d)
    t = ((0:nfr-1) .* hop) ./ sr
    f = (0:nfft÷2) .* (sr / nfft)
    return t, collect(f), d
end

# Max-pool frames so the image has at most `cols` columns (keeps transients visible).
function pool_frames(t, d, cols)
    step = max(1, ceil(Int, size(d, 1) / cols))
    step == 1 && return t, d
    idx = 1:step:size(d, 1)
    dd = reduce(vcat, [maximum(d[i:min(i + step - 1, end), :], dims=1) for i in idx])
    return t[idx], dd
end

# Resample bins onto a log-frequency grid (max over the bins each cell covers).
function log_grid(f, d, fmin, fmax, nbins)
    edges = exp.(range(log(fmin), log(fmax), length=nbins + 1))
    out = Matrix{Float32}(undef, size(d, 1), nbins)
    for j in 1:nbins
        lo = searchsortedfirst(f, edges[j])
        hi = max(lo, searchsortedlast(f, edges[j+1]))
        lo = min(lo, length(f)); hi = min(hi, length(f))
        out[:, j] = maximum(@view(d[:, lo:hi]), dims=2)
    end
    centers = sqrt.(edges[1:end-1] .* edges[2:end])
    return log10.(centers), out
end

function plot_stft(sigs, out, o)
    n = length(sigs)
    colw = min(620, PLOT_MAX_W ÷ n)
    fig = Figure(size=(colw * n, 950), fontsize=14)
    for (j, s) in enumerate(sigs)
        t, f, d = stft_db(s.x, s.sr, o[:win])
        t, d = pool_frames(t, d, 1200)
        h = isempty(o[:f0]) ? 1.0 : o[:f0][min(j, end)]
        m = f .<= o[:fmax]
        title = "$(s.label) @$(round(s.t0, digits=3)) s, $(o[:win]) ms" * (h != 1.0 ? ", harmonics of $h Hz" : "")
        ax = Axis(fig[1, j], title=title, ylabel=h != 1.0 ? "harmonic" : "Hz")
        heatmap!(ax, t, f[m] ./ h, d[:, m], colormap=:magma, colorrange=(-o[:floor], 0))
        lf, ld = log_grid(f, d, 30.0, s.sr / 2, 320)
        ticks = filter(v -> 30 <= v <= s.sr / 2, [50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000])
        ax2 = Axis(fig[2, j], xlabel="s", ylabel="Hz (log)",
            yticks=(log10.(ticks), [v >= 1000 ? "$(v ÷ 1000)k" : "$v" for v in ticks]))
        heatmap!(ax2, t, lf, ld, colormap=:magma, colorrange=(-o[:floor], 0))
        linkxaxes!(ax, ax2)
    end
    rowsize!(fig.layout, 2, Relative(0.32))
    Label(fig[0, :], "STFT, each file 0 dB at its loudest bin, floor -$(o[:floor]) dB", fontsize=16)
    save(out, fig, px_per_unit=1)
end

function env_db(x, sr; win_ms=10.0, hop_ms=5.0)
    n = max(1, round(Int, win_ms * sr / 1000)); h = max(1, round(Int, hop_ms * sr / 1000))
    length(x) < n && return [0.0], [-120.0]
    starts = 1:h:length(x)-n+1
    e = [20 * log10(sqrt(sum(abs2, @view x[s:s+n-1]) / n) + 1e-12) for s in starts]
    return (collect(starts) .- 1 .+ n / 2) ./ sr, e
end

# Min/max per block, so long files draw as a filled band at the right peak level.
function minmax_band(x, sr, cols)
    b = max(1, length(x) ÷ cols)
    b == 1 && return (collect(0:length(x)-1) ./ sr, x, x)
    idx = 1:b:length(x)
    lo = [minimum(@view x[i:min(i + b - 1, end)]) for i in idx]
    hi = [maximum(@view x[i:min(i + b - 1, end)]) for i in idx]
    return (collect(idx) .- 1) ./ sr, lo, hi
end

function plot_wave(sigs, out, o)
    n = length(sigs); zoom = o[:zoom]; cols = zoom === nothing ? 1 : 2
    fig = Figure(size=(1200 + 700 * (cols - 1), 190 * n + 110), fontsize=14)
    peak = maximum(maximum(abs, s.x) for s in sigs); peak = peak > 0 ? peak : 1.0
    pdb = 20 * log10(peak)
    tmax = maximum(length(s.x) / s.sr for s in sigs)
    for (i, s) in enumerate(sigs)
        te, e = env_db(s.x, s.sr)
        for c in 1:cols
            last = i == n
            ax = Axis(fig[i, c], ylabel=c == 1 ? s.label : "", ylabelsize=16, xlabel=last ? "s" : "",
                xticklabelsvisible=last, limits=(nothing, (-1.05peak, 1.05peak)))
            ae = Axis(fig[i, c], yaxisposition=:right, ylabel=c == cols ? "RMS dB" : "",
                ylabelcolor=ENV_COLOR, limits=(nothing, (pdb - 60, pdb + 3)), xticklabelsvisible=false)
            hidespines!(ae); hidexdecorations!(ae)
            linkxaxes!(ax, ae)
            if c == 1
                t, lo, hi = minmax_band(s.x, s.sr, 3000)
                band!(ax, t, lo, hi, color=WAVE_COLOR)
                xlims!(ax, 0, tmax)
                zoom !== nothing && vspan!(ax, zoom[2], zoom[2] + zoom[1], color=(:black, 0.08))
            else
                a = clamp(floor(Int, zoom[2] * s.sr) + 1, 1, length(s.x))
                b = clamp(floor(Int, (zoom[2] + zoom[1]) * s.sr), a, length(s.x))
                lines!(ax, collect(a-1:b-1) ./ s.sr, s.x[a:b], color=WAVE_COLOR, linewidth=0.8)
                xlims!(ax, zoom[2], zoom[2] + zoom[1])
            end
            lines!(ae, te, e, color=ENV_COLOR, linewidth=1.2)
        end
    end
    Label(fig[0, :], "waveforms, same scale (peak $(round(pdb, digits=1)) dBFS); orange: 10 ms RMS, 60 dB range", fontsize=16)
    save(out, fig, px_per_unit=1)
end

function plot_main(args)
    o = parse_plot_args(args)
    sigs = try
        [load_for_plot(f, o) for f in o[:files]]
    catch e
        println(stderr, "Error: " * (e isa ErrorException ? e.msg : sprint(showerror, e)))
        return 1
    end
    o[:out_dir] !== nothing && mkpath(o[:out_dir])
    for k in o[:kinds]
        name = o[:numbered] ? @sprintf("%02d-%s.png", PLOT_NUMBER[k], k) : "$k.png"
        out = o[:out] !== nothing ? o[:out] : joinpath(o[:out_dir], name)
        k == "stft" && plot_stft(sigs, out, o)
        k == "wave" && plot_wave(sigs, out, o)
        println(out)
    end
    return 0
end
