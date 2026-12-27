# Unit tests for the changes categories in src/layers.jl: julia --project=. test/layers_test.jl
using Test
const CHANNELS = ("left", "right", "mid", "side")
include(joinpath(@__DIR__, "..", "src", "layers.jl"))

@testset "change categories" begin
    F, dz = 65.0, 3.0
    cat(b, y) = CHANGE_CATS[change_category(b, y, F, dz)]
    @test change_category(-70.0, -68.0, F, dz) == 0          # both below the floor: not sounding
    @test cat(-20.0, -21.5) == "same"                          # within +-3 dB
    @test cat(-20.0, -12.0) == "louder"
    @test cat(-20.0, -28.0) == "quieter"
    @test cat(-60.0, -30.0) == "adds"                          # first file within 10 dB of the floor
    @test cat(-30.0, -60.0) == "lacks"                         # this file within 10 dB of the floor
end

@testset "json" begin
    @test json_string(Dict("a" => Any[1, 2.5, nothing], "b" => "x\"y")) == "{\"a\": [1, 2.5, null], \"b\": \"x\\\"y\"}"
    @test json_string(NaN) == "null"
end
