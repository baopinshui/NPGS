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
    if (ReadSingleRoute(index).x == 0) return;
    SingleWork work = ReadSingleWork(index);
    WorldSourcePixelStride = SingleCoarse() ? 2.0 : 1.0;
    WorldRay ray = SingleIncoming(index);
    int domain = work.Route.y;
    if (domain != 0)
    {
        SingleToLocal(domain, ray);
        SetWorldMaterial(domain);
        WorldCompactSourceSample compact;
        bool hasCompact = PrepareWorldCompactSource(domain, ray, compact);
        if (work.Route.x == 3) ray.Status = BH_UNSUPPORTED;
        if (work.Route.x == 1 || work.Route.x == 5)
        {
            ray.Radiance += ray.Transmittance * work.Radiance.rgb;
            ray.Transmittance *= SingleHoleOptics ? WorldSingleTransmission(work.Transmission.x) : work.Transmission.rgb;
            ray.Status = work.End.x;
            ray.UniverseOffset += work.End.z;
            ray.SpaceSide = int(work.Radiance.w);
            if (SingleHoleOptics) ray.EnergySign = work.End.w;
            if (ray.Status != BH_EXITED && ray.Status != BH_BACKGROUND) ray.Transmittance = vec3(0.0);
            else
            {
                mat3 orientation = SingleRayOrientation(TransportSpin);
                vec4 event = work.Event;
                vec4 covector = work.Covector;
                SingleFadeRadius = WorldFadeRadiusRs();
                if (work.End.y == 0)
                    transformKerrSchild_YSpin(event, work.Radiance.w, covector, 0.5,
                        0.5 * work.Parameters.x, 0.25 * work.Parameters.y, false);
                ray.Event = 2.0 * TransportMass * vec4(orientation * event.xyz, event.w);
                ray.Momentum = vec4(orientation * covector.xyz, -covector.w);
                ray.PathTurn += vec4(mat3(TransportToWorld) * (orientation * work.Turn.xyz), work.Turn.w);
                ray.FlatLine.Origin = ray.Event;
                ray.FlatLine.Momentum = ray.Momentum;
                ray.FlatLine.Valid = true;
            }
        }
        if (hasCompact)
        {
            ray.Radiance = mix(ray.Radiance, compact.Radiance, compact.Blend);
            ray.Transmittance = mix(ray.Transmittance, compact.Transmittance, compact.Blend);
            ray.Event = compact.Event;
            ray.Momentum = compact.Momentum;
            ray.Status = 1;
            ray.FlatLine = compact.FlatLine;
        }
        SingleToWorld(ray);
    }
    WorldOpticalState optical = WorldOpticalState(ray.Event, ray.EventLow, ray.Momentum,
        ray.Radiance, ray.Transmittance, ray.ObserverEnergy, ray.Status, ray.Crossings,
        ray.FirstObject, ray.ObservationSystem, ray.PathTurn, ivec4(ray.UniverseOffset, ray.SpaceSide,
        ray.EnergySign, floatBitsToInt(ray.SourceAngularWidth)));
    if (SingleExisting())
    {
        StoreWorldOptical(index, optical);
        Continuation[index].Kind = -1;
    }
    else if (SingleCoarse())
        Coarse[index] = WorldCoarseSample(optical,
            ivec4(domain, ray.FirstObject, ray.Crossings, WorldDomainKind(domain)));
    else
    {
        StoreWorldOptical(index, optical);
        // 无效平直状态由读取端生成，不写入未使用的三个四维向量。
        Continuation[index] = WorldContinuationState(false, domain, 0, -1);
    }
}
