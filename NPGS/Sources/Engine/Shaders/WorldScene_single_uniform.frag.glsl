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
    if (ReadSingleRoute(index).x != 5) return;
    SingleWork work = ReadSingleWork(index);
    ResetPhotonFilter();
    // 同一入口相机域的共享参数仍为运行时 UBO；不经逐像素记录复制。
    int domain = Scene.CameraDomain;
    TransportDomain = domain;
    WorldDomain object = WorldReadDomain(domain);
    SetWorldMaterial(domain);
    mat3 orientation = mat3(1.0);
    vec4 q = object.Orientation;
    for (int axis = 0; axis < 3; ++axis)
        orientation[axis] += 2.0 * cross(q.xyz, cross(q.xyz, orientation[axis]) + q.w * orientation[axis]);
    float unit = 2.0 * object.Mass;
    vec3 localSpin = transpose(orientation) * object.Spin.xyz;
    float spin = dot(localSpin, SingleRayOrientation(localSpin)[1]) / (0.5 * unit);
    float chargeSquared = 4.0 * object.ChargeSquared / (unit * unit);
    float massSol = iBlackHoleMassSol * unit;
    int content = WorldSingleContent(domain);
    SingleAnimationTime = work.Observer.w;
    WorldPathTurn = vec4(0.0);
    BlackHoleRay inputRay = MakeBlackHoleRay(work.Event, work.Covector, work.Observer.x, work.Observer.y, work.Observer.z == 0.0);
    ReadSingleOptics(work, inputRay);
    inputRay.DiskPhase = work.Phase.x;
    inputRay.JetPhase = work.Phase.y;
    inputRay.BoundaryRadius = WorldSingleBoundary(object.Mass, object.Spin.xyz, domain) / unit;
    inputRay.FadeRadius = WorldFadeRadiusRs();
    inputRay.Grid = iGrid;
    inputRay.Extension = (content & 2) != 0 ? 1 : 0;
    inputRay.Materials = (content & 1) != 0;
    BlackHoleResult result = TraceSingleBlackHole(inputRay, spin, chargeSquared, massSol, Scene.Quality, -work.Route.w);
    work.Event = result.Event;
    work.Covector = result.Covector;
    work.Radiance = vec4(result.AccumColor.rgb, result.Side);
    work.Transmission = vec4(vec3(MaterialTransmission), 0.0);
    work.End = ivec4(result.End, result.Outgoing ? 1 : 0, result.UniverseOffset, result.EnergySign);
    work.Turn = WorldPathTurn;
    StoreSingleOutput(index, work);
}
