#version 450
#pragma shader_stage(fragment)
layout(early_fragment_tests) in;
#define NPGS_WORLD_LOCAL_KIND 0
#include "WorldScene_transport.glsl"
#include "WorldScene_camera.glsl"
#include "WorldScene_state.glsl"
#include "WorldScene_single_work.glsl"
void main()
{
    if (gl_HelperInvocation) return;
    uint index = WorldRayIndex();
    if (ReadSingleRoute(index).x != 1) return;
    SingleWork work = ReadSingleWork(index);
    ResetPhotonFilter();
    SetWorldMaterial(work.Route.y);
    SingleAnimationTime = work.Observer.w;
    WorldPathTurn = vec4(0.0);
    BlackHoleRay inputRay = MakeBlackHoleRay(work.Event, work.Covector, work.Observer.x, work.Observer.y, work.Observer.z == 0.0);
    ReadSingleOptics(work, inputRay);
    inputRay.DiskPhase = work.Phase.x;
    inputRay.JetPhase = work.Phase.y;
    inputRay.BoundaryRadius = work.Parameters.w;
    inputRay.FadeRadius = work.Phase.z;
    inputRay.Grid = iGrid;
    inputRay.Extension = (work.Route.z & 2) != 0 ? 1 : 0;
    inputRay.Materials = (work.Route.z & 1) != 0;
    BlackHoleResult result = TraceSingleBlackHole(inputRay, work.Parameters.x, work.Parameters.y,
        work.Parameters.z, Scene.Quality, -work.Route.w);
    work.Event = result.Event;
    work.Covector = result.Covector;
    work.Radiance = vec4(result.AccumColor.rgb, result.Side);
    work.Transmission = vec4(vec3(MaterialTransmission), 0.0);
    work.End = ivec4(result.End, result.Outgoing ? 1 : 0, result.UniverseOffset, result.EnergySign);
    work.Turn = WorldPathTurn;
    StoreSingleOutput(index, work);
}
