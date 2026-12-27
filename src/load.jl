# Shared by `plot` and `layers`: file[@t0] specs to mono signals. Uses load_channels /
# select_channel from dipstik.jl.

include(joinpath(@__DIR__, "analysis.jl"))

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
    return (label=splitext(basename(path))[1], x=x[a:b], sr=Float64(sr), t0=t0)
end
