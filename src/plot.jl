# dipstik plot: comparison plots. Included by dipstik.jl only for `dipstik.jl plot ...`, so the
# checks never load CairoMakie. Uses load_channels / select_channel / cepstrum code from dipstik.jl
# and the functions in analysis.jl.
#
#   julia dipstik.jl plot stft,wave,diff,ltas,env --out-dir=DIR [--numbered] ref.wav a.wav b.wav[@t0] ...
#   julia dipstik.jl plot stft --out=x.png real.wav@12.3 model.wav@0.5 --len=1.5 --win=30 --f0=98.2
#
# Files are drawn in the order given (put the reference first; diff and ltas compare every file
# with the first); the label is the file name without extension. @t0 = start in seconds.

using CairoMakie
include(joinpath(@__DIR__, "layers.jl"))   # also brings load.jl and analysis.jl

const PLOT_KINDS = ["stft", "wave", "diff", "ltas", "env", "residual", "changes"]
const PLOT_NUMBER = Dict("stft" => 1, "wave" => 2, "diff" => 3, "ltas" => 4, "env" => 5, "residual" => 6, "changes" => 7)
const PLOT_MAX_W = 2200   # px; keeps images readable when opened as a picture
const ENV_COLOR = :darkorange
const WAVE_COLOR = "#2b6cb0"
const FILE_STYLES = [:solid, :dash, :dot, :dashdot, :dashdotdot]
const FILE_COLORS = Makie.wong_colors()
const HZ_TICKS = [50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000]

# Axes with time on x, recorded while a figure is built so --axes-dir can tell a page where they are.
const TIME_AXES = Any[]
time_axis!(ax, label) = (push!(TIME_AXES, (ax, label)); ax)

function write_axes_json(path, png)
    isempty(TIME_AXES) && return
    fig = TIME_AXES[1][1].parent
    W, H = fig.scene.viewport[].widths
    rows = map(TIME_AXES) do (ax, label)
        vp = ax.scene.viewport[]; lim = ax.finallimits[]
        x, y = vp.origin; w, h = vp.widths
        Dict{String,Any}("file" => label, "x" => x, "y" => H - y - h, "w" => w, "h" => h,
            "t0" => lim.origin[1], "t1" => lim.origin[1] + lim.widths[1])
    end
    open(path, "w") do io
        write(io, json_string(Dict{String,Any}("image" => png, "width" => W, "height" => H, "axes" => rows)))
    end
end

hz_label(v) = v >= 1000 ? "$(v ÷ 1000)k" : "$v"
log_ticks(lo, hi) = (t = filter(v -> lo <= v <= hi, HZ_TICKS); (log10.(t), hz_label.(t)))

function plot_usage()
    println(stderr, """
Usage: julia dipstik.jl plot <kind[,kind..]> (--out=FILE | --out-dir=DIR [--numbered]) file[@t0] ...
Kinds: stft (side-by-side STFT), wave (stacked waveforms), diff (each file minus the first, dB,
       aligned and gain-matched), ltas (long-term spectrum + true envelope, difference to the first),
       env (harmonic levels vs time; needs --f0), residual (each file minus the first,
       sample by sample, for renders that should be nearly identical), changes (each file against
       the first in five categories: adds, louder, same, quieter, lacks)
  --len=S        seconds from each t0 (default: to the end)
  --win=30       STFT window ms (5-10 clicks/attacks, 20-30 fast notes, 60+ single partials)
  --fmax=5000    top of the linear STFT panel (Hz)
  --floor=65     dB range below each file's loudest bin (stft, diff mask, env)
  --f0=HZ[,HZ]   fundamental per file (last one repeats): stft axis in harmonics, ltas lifter, env
  --zoom=LEN@T   wave: add a zoomed column, LEN seconds from T
  --range=20     diff: colour range +-dB
  --no-align     diff: do not align by cross-correlation
  --nh=6         env: number of harmonics
  --dead=3       changes: differences within +-dB count as "same"
  --axes-dir=DIR also write DIR/<image>.json: pixel box and time range of every time axis
  --channel=mid  left|right|mid|side for stereo files""")
end

function parse_plot_args(args)
    o = Dict{Symbol,Any}(:kinds => String[], :files => String[], :out => nothing, :out_dir => nothing,
        :numbered => false, :len => 0.0, :win => 30.0, :fmax => 5000.0, :floor => 65.0, :f0 => Float64[],
        :zoom => nothing, :channel => "mid", :range => 20.0, :align => true, :nh => 6, :dead => 3.0, :axes_dir => nothing)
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
        elseif a == "--no-align"; o[:align] = false
        elseif key == "--len"; o[:len] = parse(Float64, val)
        elseif key == "--win"; o[:win] = parse(Float64, val)
        elseif key == "--fmax"; o[:fmax] = parse(Float64, val)
        elseif key == "--floor"; o[:floor] = parse(Float64, val)
        elseif key == "--range"; o[:range] = parse(Float64, val)
        elseif key == "--nh"; o[:nh] = parse(Int, val)
        elseif key == "--dead"; o[:dead] = parse(Float64, val)
        elseif key == "--axes-dir"; o[:axes_dir] = val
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
    if "env" in o[:kinds] && isempty(o[:f0])
        println(stderr, "Error: env needs --f0"); exit(2)
    end
    for k in ("diff", "residual", "changes")
        if k in o[:kinds] && length(o[:files]) < 2
            println(stderr, "Error: $k needs at least two files"); exit(2)
        end
    end
    return o
end


f0_for(o, j) = isempty(o[:f0]) ? nothing : o[:f0][min(j, end)]


function plot_stft(sigs, out, o)
    n = length(sigs)
    colw = min(620, PLOT_MAX_W ÷ n)
    fig = Figure(size=(colw * n, 950), fontsize=14)
    for (j, s) in enumerate(sigs)
        t, f, d = stft_db(s.x, s.sr, o[:win])
        t, d = pool_frames(t, d, 1200)
        h = something(f0_for(o, j), 1.0)
        m = f .<= o[:fmax]
        title = "$(s.label) @$(round(s.t0, digits=3)) s, $(o[:win]) ms" * (h != 1.0 ? ", harmonics of $h Hz" : "")
        ax = time_axis!(Axis(fig[1, j], title=title, ylabel=h != 1.0 ? "harmonic" : "Hz"), s.label)
        heatmap!(ax, t, f[m] ./ h, d[:, m], colormap=:magma, colorrange=(-o[:floor], 0))
        lf, ld = log_grid(f, d, 30.0, s.sr / 2, 320)
        ax2 = time_axis!(Axis(fig[2, j], xlabel="s", ylabel="Hz (log)", yticks=log_ticks(30, s.sr / 2)), s.label)
        heatmap!(ax2, t, lf, ld, colormap=:magma, colorrange=(-o[:floor], 0))
        linkxaxes!(ax, ax2)
    end
    rowsize!(fig.layout, 2, Relative(0.32))
    Label(fig[0, :], "STFT, each file 0 dB at its loudest bin, floor -$(o[:floor]) dB", fontsize=16)
    save(out, fig, px_per_unit=1)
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
            ax = time_axis!(Axis(fig[i, c], ylabel=c == 1 ? s.label : "", ylabelsize=16, xlabel=last ? "s" : "",
                xticklabelsvisible=last, limits=(nothing, (-1.05peak, 1.05peak))), s.label)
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

# RMS over frames within 35 dB of the loudest, so silence does not set the gain.

# Each file minus the first: aligned (cross-correlation), gain-matched (gated RMS), STFT power
# averaged on a 1/12-octave grid; cells where both are below the floor are left blank.
function plot_diff(sigs, out, o)
    base = sigs[1]; others = sigs[2:end]; n = length(others)
    colw = min(700, PLOT_MAX_W ÷ n)
    fig = Figure(size=(colw * n + 90, 900), fontsize=14)
    fhi = base.sr / 2 * 0.95
    nb = round(Int, 12 * log2(fhi / 30))
    hm = nothing
    for (j, s) in enumerate(others)
        s.sr == base.sr || error("diff needs equal sample rates: $(base.label) $(base.sr), $(s.label) $(s.sr)")
        lag = o[:align] ? align_lag(base.x, s.x, s.sr) : 0
        y = shift_signal(s.x, lag, length(base.x))
        # compare only where both files have audio (the shift pads with zeros)
        a = lag < 0 ? 1 - lag : 1
        b = min(length(base.x), length(s.x) - lag)
        b > a + 64 || error("$(s.label) and $(base.label) do not overlap after a $(lag)-sample shift")
        xb = base.x[a:b]; y = y[a:b]
        g = 20 * log10(gated_rms(xb, base.sr) / (gated_rms(y, s.sr) + 1e-12))
        y = y .* 10^(g / 20)
        tb, fb, db = stft_db(xb, base.sr, o[:win]; normalize=false)
        tb = tb .+ (a - 1) / base.sr
        lfb, gb = log_grid(fb, db, 30.0, fhi, nb; op=power_mean_db)
        _, fy, dy = stft_db(y, s.sr, o[:win]; normalize=false)
        _, gy = log_grid(fy, dy, 30.0, fhi, nb; op=power_mean_db)
        top = max(maximum(gb), maximum(gy))
        d = Float32.(gy .- gb)
        d[(gb .< top - o[:floor]) .& (gy .< top - o[:floor])] .= NaN32
        t, dp = pool_frames(tb, d, 800; op=(v; dims) -> mapslices(c -> (q = filter(!isnan, c); isempty(q) ? NaN32 : mean(q)), v, dims=dims))
        title = "$(s.label) - $(base.label): shifted $(round(1000 * lag / s.sr, digits=1)) ms, gain $(round(g, digits=1)) dB"
        ax = time_axis!(Axis(fig[1, j], title=title, ylabel="Hz (log)", yticks=log_ticks(30, fhi), xlabel="s"), base.label)
        hm = heatmap!(ax, t, lfb, dp, colormap=Reverse(:RdBu), colorrange=(-o[:range], o[:range]), nan_color=:gray90)
        minn = max(3, round(Int, 0.05 * size(d, 1)))   # median only where enough frames have data
        prof = [(q = filter(!isnan, d[:, k]); length(q) < minn ? NaN : median(q)) for k in 1:nb]
        ax2 = Axis(fig[2, j], xlabel="Hz", ylabel="median dB", xticks=log_ticks(30, fhi),
            limits=(extrema(lfb), (-o[:range], o[:range])))
        hlines!(ax2, [0], color=:black, linewidth=0.8)
        lines!(ax2, lfb, prof, color=:black, linewidth=1.5)
    end
    Colorbar(fig[1, n+1], hm, label="dB (red: louder than $(base.label))")
    rowsize!(fig.layout, 2, Relative(0.28))
    Label(fig[0, :], "difference to $(base.label), $(o[:win]) ms STFT, 1/12 octave; grey: both below -$(o[:floor]) dB", fontsize=16)
    save(out, fig, px_per_unit=1)
end

# f0 for the lifter: --f0, else the cepstral pitch of the file (dipstik.jl).
function f0_or_estimate(s, o, j)
    f = f0_for(o, j)
    f !== nothing && return f, false
    pk = maximum(abs, s.x)
    ai = something(findfirst(v -> abs(v) > 0.01pk, s.x), 1)
    cep = compute_cepstrum(s.x, s.sr, attack_idx=ai)
    p = cepstral_pitch(cep, s.sr)
    return (p === nothing || !isfinite(p)) ? 200.0 : p, true
end

# Long-term spectrum (thin) and true envelope (thick) per file, offset so the envelopes agree
# on average over 200-2000 Hz; below: each envelope minus the first.
function plot_ltas(sigs, out, o)
    fig = Figure(size=(1300, 950), fontsize=14)
    fhi = minimum(s.sr for s in sigs) / 2
    ax = Axis(fig[1, 1], xscale=log10, ylabel="dB (offset)", xticks=(Float64.(filter(v -> v <= fhi, HZ_TICKS)), hz_label.(filter(v -> v <= fhi, HZ_TICKS))),
        title="long-term spectrum (thin) and true envelope (thick, from 0.8 f0 up); offset to agree over 200-2000 Hz")
    ax2 = Axis(fig[2, 1], xscale=log10, xlabel="Hz", ylabel="dB vs $(sigs[1].label)", xticks=ax.xticks[])
    linkxaxes!(ax, ax2)
    envs = []
    top = -Inf
    for (j, s) in enumerate(sigs)
        f, L = ltas_db(s.x, s.sr)
        f0, est = f0_or_estimate(s, o, j)
        E = true_envelope(L, envelope_order(s.sr, f0))
        m = (f .>= 200) .& (f .<= 2000)
        off = -mean(E[m])
        c = FILE_COLORS[mod1(j, length(FILE_COLORS))]
        k = f .>= 30
        ke = f .>= max(30, 0.8 * f0)   # below f0 there are no harmonics: the envelope is extrapolation
        lines!(ax, f[k], L[k] .+ off, color=(c, 0.35), linewidth=0.6)
        lines!(ax, f[ke], E[ke] .+ off, color=c, linewidth=2.2, label="$(s.label) (f0 $(round(f0, digits=1)) Hz$(est ? ", estimated" : ""))")
        push!(envs, (f, ifelse.(ke, E .+ off, NaN)))
        top = max(top, maximum(L[k] .+ off), maximum(E[ke] .+ off))
    end
    f1, E1 = envs[1]
    hlines!(ax2, [0], color=:black, linewidth=0.8)
    lim = 5.0
    for j in 2:length(envs)
        f, E = envs[j]
        length(f) == length(f1) || continue
        k = f .>= 30
        dd = E[k] .- E1[k]
        lines!(ax2, f[k], dd, color=FILE_COLORS[mod1(j, length(FILE_COLORS))], linewidth=2)
        q = filter(isfinite, dd); isempty(q) || (lim = max(lim, min(30.0, maximum(abs, q) * 1.1)))
    end
    axislegend(ax, position=:lb)
    xlims!(ax, 30, fhi)
    ylims!(ax, top - 120, top + 5)   # digital silence would stretch the axis to -150 dB
    ylims!(ax2, -lim, lim)
    rowsize!(fig.layout, 2, Relative(0.32))
    save(out, fig, px_per_unit=1)
end

# Harmonic levels vs time: colour = harmonic, line style = file; decay rates (dB/s) below.
function plot_env(sigs, out, o)
    nh = o[:nh]
    fig = Figure(size=(1400, 800), fontsize=14)
    ax = time_axis!(Axis(fig[1, 1], xlabel="s", ylabel="dB re loudest harmonic", title="harmonic levels, 60 ms window, 10 ms hop, peak within +-40 cents of k f0"), sigs[1].label)
    tracks = [harmonic_tracks(s.x, s.sr, f0_for(o, j); nh=nh) for (j, s) in enumerate(sigs)]
    top = maximum(maximum(L) for (_, L) in tracks)
    hcol = Makie.categorical_colors(:tab10, max(nh, 2))
    for (j, (t, L)) in enumerate(tracks)
        for k in 1:nh
            lines!(ax, t, L[:, k] .- top, color=hcol[k], linestyle=FILE_STYLES[mod1(j, length(FILE_STYLES))], linewidth=1.6)
        end
    end
    ylims!(ax, -o[:floor], 3)
    hl = [LineElement(color=hcol[k], linewidth=3) for k in 1:nh]
    fl = [LineElement(color=:black, linestyle=FILE_STYLES[mod1(j, length(FILE_STYLES))], linewidth=2) for j in eachindex(sigs)]
    Legend(fig[1, 2], [hl, fl], [["h$k" for k in 1:nh], ["$(s.label) (f0 $(f0_for(o, j)))" for (j, s) in enumerate(sigs)]], ["harmonic", "file"])
    rows = ["$(rpad(s.label, 12)) " * join([isnan(r) ? "   -  " : lpad(string(round(Int, r)), 6) for r in decay_rates(tracks[j]...)], "") for (j, s) in enumerate(sigs)]
    Label(fig[2, 1:2], "decay dB/s, single notes only (fit from each peak, within 45 dB)   " * join(["h$k" for k in 1:nh], "    ") * "\n" * join(rows, "\n"),
        font="DejaVu Sans Mono", justification=:left, halign=:left, fontsize=13)
    save(out, fig, px_per_unit=1)
end

# Each file minus the first, sample by sample, after alignment and without gain matching:
# for refactors, bug fixes and optimisations that should not change the sound.
function plot_residual(sigs, out, o)
    base = sigs[1]; others = sigs[2:end]; n = length(others)
    colw = min(700, PLOT_MAX_W ÷ n)
    fig = Figure(size=(colw * n, 850), fontsize=14)
    rfloor = o[:floor] + 55   # residuals live far below the signal
    for (j, s) in enumerate(others)
        s.sr == base.sr || error("residual needs equal sample rates: $(base.label) $(base.sr), $(s.label) $(s.sr)")
        r = residual_stats(base.x, s.x, s.sr)
        t = ((r.a:r.b) .- 1) ./ s.sr
        verdict = r.identical ? "identical" :
            @sprintf("residual %.1f dB RMS, %.1f dB peak re %s", r.rms_db, r.peak_db, base.label)
        warn = r.corr < 0.9 ? @sprintf("  (corr %.3f: not sample-close, use diff)", r.corr) : @sprintf("  (corr %.5f)", r.corr)
        title = "$(s.label) - $(base.label): shift $(r.lag) samples; " * verdict * warn
        ax = time_axis!(Axis(fig[1, j], title=title, titlesize=13, ylabel="residual", xlabel="s"), base.label)
        if r.identical
            text!(ax, 0.5, 0.5, text="bit-identical after the shift", space=:relative, align=(:center, :center), fontsize=18)
            hidedecorations!(ax)
        else
            tb, lo, hi = minmax_band(r.residual, s.sr, 3000)
            band!(ax, tb .+ t[1], lo, hi, color=:firebrick)
            xlims!(ax, t[1], t[end])
            ax2 = time_axis!(Axis(fig[2, j], xlabel="s", ylabel="Hz (log)", title="residual STFT, dB re $(base.label)'s loudest bin"), base.label)
            _, _, dref = stft_db(base.x, base.sr, o[:win]; normalize=false)
            tr, fr, dr = stft_db(r.residual, s.sr, o[:win]; normalize=false)
            dr .-= maximum(dref)
            tr, dr = pool_frames(tr, dr, 1200)
            lf, ld = log_grid(fr, dr, 30.0, s.sr / 2, 320)
            ax2.yticks = log_ticks(30, s.sr / 2)
            hm = heatmap!(ax2, tr .+ t[1], lf, ld, colormap=:magma, colorrange=(-rfloor, 0))
            j == n && Colorbar(fig[2, n+1], hm, label="dB")
        end
    end
    Label(fig[0, :], "sample-by-sample difference to $(base.label) (aligned, no gain matching)", fontsize=16)
    save(out, fig, px_per_unit=1)
end

# Each file against the first, cell by cell on a shared grid (aligned, gain-matched), in the
# categories of nih-faust-jit's comparison view. Shares are of the sounding cells.
function plot_changes(sigs, out, o)
    lo = Dict{Symbol,Any}(:win => o[:win], :floor => o[:floor], :fmin => 40.0, :fmax => 16000.0, :rows => 360, :cols => 1200)
    (; ali, L, sr) = compute_layers(sigs, lo)
    n = length(ali) - 1
    colw = min(1000, PLOT_MAX_W ÷ n)
    fig = Figure(size=(colw * n, 640), fontsize=14)
    tend = size(L.G[1], 1) * L.hop_s
    for j in 2:length(ali)
        a = ali[j]
        img, shares = changes(L.G[1], L.G[j], L.lf, o[:floor], o[:dead]; ov=(a.a, a.b, L.hop_s, sr, o[:win] / 2000))
        title = @sprintf("%s vs %s: shifted %.1f ms, gain %+.1f dB", a.label, ali[1].label, 1000 * a.lag / sr, a.gain_db)
        ax = time_axis!(Axis(fig[1, j-1], title=title, xlabel="s", ylabel="Hz (log)", yticks=log_ticks(40, L.fmax),
            backgroundcolor=:black), ali[1].label)
        image!(ax, (0, tend), (L.lf[1], L.lf[end]), permutedims(img)[:, end:-1:1], interpolate=false)
        xlims!(ax, 0, tend); ylims!(ax, L.lf[1], L.lf[end])
        khz(v) = v >= 1000 ? @sprintf("%.1fk", v / 1000) : string(round(Int, v))
        band(c) = (b = shares[c]["band_hz"]; b === nothing ? "" : ", $(khz(b[1]))-$(khz(b[2])) Hz")
        elems = [PolyElement(color=RGBf(CHANGE_RGB[c]...)) for c in CHANGE_CATS]
        labels = ["$(a.label) $(CHANGE_TEXT[c]): $(round(Int, 100 * shares[c]["share"]))%" * band(c) for c in CHANGE_CATS]
        Legend(fig[2, j-1], elems, labels, orientation=:horizontal, nbanks=2, framevisible=false, labelsize=13)
    end
    Label(fig[0, :], "changes against $(ali[1].label), $(o[:win]) ms STFT; same = within +-$(o[:dead]) dB; adds / lacks = the other file is within 10 dB of the floor (-$(o[:floor]) dB)", fontsize=15)
    save(out, fig, px_per_unit=1)
end

function plot_main(args)
    o = parse_plot_args(args)
    sigs = try
        [load_for_plot(f, o) for f in o[:files]]
    catch e
        println(stderr, "Error: " * (e isa ErrorException ? e.msg : sprint(showerror, e)))
        return 2
    end
    o[:out_dir] !== nothing && mkpath(o[:out_dir])
    o[:out] !== nothing && mkpath(dirname(abspath(o[:out])))
    o[:axes_dir] !== nothing && mkpath(o[:axes_dir])
    for k in o[:kinds]
        name = o[:numbered] ? @sprintf("%02d-%s.png", PLOT_NUMBER[k], k) : "$k.png"
        out = o[:out] !== nothing ? o[:out] : joinpath(o[:out_dir], name)
        try
            k == "stft" && plot_stft(sigs, out, o)
            k == "wave" && plot_wave(sigs, out, o)
            k == "diff" && plot_diff(sigs, out, o)
            k == "ltas" && plot_ltas(sigs, out, o)
            k == "env" && plot_env(sigs, out, o)
            k == "residual" && plot_residual(sigs, out, o)
            k == "changes" && plot_changes(sigs, out, o)
            o[:axes_dir] !== nothing && write_axes_json(joinpath(o[:axes_dir], basename(out) * ".json"), basename(out))
        catch e
            println(stderr, "Error ($k): " * (e isa ErrorException ? e.msg : sprint(showerror, e)))
            return 1
        finally
            empty!(TIME_AXES)
        end
        println(out)
    end
    return 0
end
