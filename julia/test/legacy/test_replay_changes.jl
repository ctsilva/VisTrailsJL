"""
Test that action replay keeps changed values, and groups
"""

using Test
using EzXML
include(joinpath(@__DIR__, "..", "..", "src", "VisTrailsJL.jl"))
using .VisTrailsJL
const VT = VisTrailsJL

example(name) = VT.load_vt_xml(joinpath(@__DIR__, "..", "..", "..", "examples", name))

function replayed(root, version)
    builder = VT.PipelineBuilder()
    for action in VT.build_action_chain(findall("//action", root), version)
        VT.replay_action!(builder, action)
    end
    return builder
end

values_of(builder, function_id) = [builder.parameters[id]["val"]
    for id in builder.functions[function_id]["parameters"] if haskey(builder.parameters, id)]

@testset "Replay of changes" begin
    module_xml(id, name) = """<add what="module" objectId="$id" parentObjId=""><module id="$id" name="$name" package="p"/></add>"""
    parameter(id, pos, val) = """<parameter id="$id" pos="$pos" val="$val"/>"""
    root = parsexml("""<vistrail>
      <action id="1" prevId="0">$(module_xml(1, "Scale"))
        <add what="function" objectId="1" parentObjId="1"><function id="1" name="factors" pos="0"/></add>
        $(join(["""<add what="parameter" objectId="$i" parentObjId="1">$(parameter(i, i - 1, "$i"))</add>""" for i in 1:3]))
      </action>
      <action id="2" prevId="1">
        <change what="parameter" oldObjId="1" newObjId="4" parentObjId="1">$(parameter(4, 0, "10"))</change>
      </action>
      <action id="3" prevId="2">
        <change what="parameter" oldObjId="4" newObjId="5" parentObjId="1">$(parameter(5, 0, "100"))</change>
      </action>
      <action id="4" prevId="1">
        <change what="function" oldObjId="1" newObjId="2" parentObjId="1"><function id="2" name="size" pos="0"/></change>
        <add what="parameter" objectId="6" parentObjId="2">$(parameter(6, 0, "7"))</add>
      </action>
    </vistrail>""").root

    @testset "A changed value stays in its position" begin
        @test values_of(replayed(root, 1), 1) == ["1", "2", "3"]
        @test values_of(replayed(root, 2), 1) == ["10", "2", "3"]
        @test values_of(replayed(root, 3), 1) == ["100", "2", "3"]
    end

    @testset "A changed function belongs to the module" begin
        pipeline = VT.build_pipeline_from_state_lightweight(replayed(root, 4))
        @test only(values(pipeline.modules)).parameters == Dict("size" => "7")
    end

    @testset "A changed parameter in an example" begin
        # Version 19 of mta.vt replaces the name of a file by an address
        found = [p["val"] for p in values(replayed(example("mta.vt"), 19).parameters)]
        @test found == ["http://www.vistrails.org/download/download.php?type=DATA&id=stationlocations_dict.json"]
    end
end

@testset "Groups" begin
    builder = replayed(example("gcd.vt"), 134)
    for build in (VT.build_pipeline_from_state, VT.build_pipeline_from_state_lightweight)
        pipeline = build(builder)
        ids = Dict(mod.descriptor.name => id for (id, mod) in pipeline.modules)
        @test Set(keys(ids)) == Set(["While", "Group", "StandardOutput"])
        # The loop needs the group, which was lost with this connection
        @test any(c -> c.source_module_id == ids["Group"] && c.dest_module_id == ids["While"], pipeline.connections)
        @test length(pipeline.connections) == 2
        @test_throws "not supported yet" VT.compute_module(pipeline.modules[ids["Group"]])
    end
    # Subworkflows
    kinds = [mod["kind"] for mod in values(replayed(example("triangle_area.vt"), 34).modules)]
    @test "abstraction" in kinds
end

@testset "A version that is one group shows what is inside" begin
    # Version 122 of gcd.vt puts the whole workflow into a group
    @test [mod["kind"] for mod in values(replayed(example("gcd.vt"), 122).modules)] == ["group"]
    pipeline = VT.reconstruct_pipeline(example("gcd.vt"), 122)
    @test length(pipeline.modules) == 22
    @test all(mod -> mod.descriptor.module_type != VT.WorkflowGroup, values(pipeline.modules))

    # It is the workflow of this group, and not another one in the file
    group_xml(id, inside) = """<add what="group" objectId="$id" parentObjId=""><group id="$id" name="Group" package="p">
      <workflow>$(join(["""<module id="$i" name="$name" package="org.vistrails.vistrails.basic"/>"""
                        for (i, name) in enumerate(inside)]))</workflow></group></add>"""
    root = parsexml("""<vistrail>
      <action id="1" prevId="0">$(group_xml(1, ["String"]))</action>
      <action id="2" prevId="0">$(group_xml(2, ["Integer", "Float"]))</action>
      <action id="3" prevId="0">$(group_xml(3, ["Integer", "Unknown"]))</action>
    </vistrail>""").root
    names(version) = sort([mod.descriptor.name for mod in values(VT.reconstruct_pipeline(root, version).modules)])
    @test names(1) == ["String"]
    @test names(2) == ["Float", "Integer"]
    # Not everything in it is available, so it stays a group
    @test names(3) == ["Group"]
end

@testset "A group does not hide modules of packages that are missing" begin
    root = parsexml("""<vistrail><action id="1" prevId="0">
      <add what="module" objectId="1" parentObjId=""><module id="1" name="Plot" package="not.installed"/></add>
      <add what="group" objectId="2" parentObjId=""><group id="2" name="Group" package="org.vistrails.vistrails.basic"/></add>
    </action></vistrail>""").root
    pipeline = VT.reconstruct_pipeline(root, 1)
    @test Set(mod.descriptor.name for mod in values(pipeline.modules)) == Set(["Plot", "Group"])
end
