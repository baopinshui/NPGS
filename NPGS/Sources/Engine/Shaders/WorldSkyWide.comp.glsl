#version 450
#pragma shader_stage(compute)
#extension GL_KHR_shader_subgroup_arithmetic : require
#define NPGS_VERTEX_SOURCE
#define NPGS_SKY_COMPUTE
#ifndef NPGS_SKY_INDEPENDENT
#define NPGS_SKY_PARALLEL
#endif
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_footprint.glsl"
#include "WorldSky_unresolved.glsl"
#include "WorldScene_state.glsl"
#include "WorldSkyQueue.glsl"

layout(local_size_x = 32) in;
shared vec3 SkyPartial[32];

void main()
{
    uint workIndex = gl_WorkGroupID.y * gl_NumWorkGroups.x + gl_WorkGroupID.x;
    uint lane=gl_LocalInvocationID.x;
#ifdef NPGS_SKY_INDEPENDENT
    uint independent=workIndex*32u+lane;
    if(independent>=SkyIndependentCount) return;
    uint slot=uint(SkyWork.length())-1u-independent;
#else
    if(workIndex>=SkyWorkCount) return;
    uint slot=workIndex;
#endif
    WorldSkyWork work = SkyWork[slot];
    uint index = floatBitsToUint(work.DxIndex.w);
    uint flags = floatBitsToUint(work.DyFlags.w);
    WorldRay ray = ReadWorldSkyRay(index);
    WorldSkyArcWidth = LoadOpticalSkyArcWidth(index);
    vec3 light=WorldSkyPointLight(ray, work.DxIndex.xyz, work.DyFlags.xyz,
        (flags & 1u) != 0u, (flags & 2u) != 0u, work.Turn.xy);
#ifdef NPGS_SKY_INDEPENDENT
    StoreOpticalRadiance(index,ray.Radiance + ray.Transmittance * WorldSkyBackgroundLight(light, ray.EnergySign));
#else
    vec3 sum=subgroupAdd(light);
    if(gl_NumSubgroups!=1u)
    {
        if(subgroupElect()) SkyPartial[gl_SubgroupID]=sum;
        barrier();
        if(lane==0u)
        {
            sum=SkyPartial[0];
            for(uint i=1u;i<gl_NumSubgroups;++i) sum+=SkyPartial[i];
        }
    }
    if (lane == 0u) StoreOpticalRadiance(index,
        ray.Radiance + ray.Transmittance * WorldSkyBackgroundLight(sum, ray.EnergySign));
#endif
}
