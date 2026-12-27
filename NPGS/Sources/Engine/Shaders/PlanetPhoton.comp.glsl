#version 450
#extension GL_KHR_shader_subgroup_basic : require
#extension GL_KHR_shader_subgroup_shuffle : require
#pragma shader_stage(compute)
#define NPGS_PLANET_PHOTON_WRITE
#define NPGS_PLANET_FRAME_WRITE
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_camera.glsl"
#include "WorldSky_data.glsl"
#include "WorldScene_disk.glsl"
#include "Common/Spheroid.h"
#include "Materials/PlanetLighting.glsl"
#include "Materials/PlanetAngularBuild.glsl"
layout(local_size_x=256) in;
layout(push_constant) uniform PlanetLightingArgs { uint PlanetIndex; uint Phase; uint SourceCount; uint Incremental; } Lighting;
struct PlanetEmissionUpdate { uvec4 Source; vec4 Previous; };
layout(std430,set=0,binding=28) readonly buffer PlanetEmissionUpdates { PlanetEmissionUpdate EmissionUpdates[]; };
#include "PlanetFarEstimate.glsl"
#include "WorldSourcePhoton.glsl"
#include "PlanetFarShared.glsl"
void ProjectPhoton()
{
    uint index = gl_GlobalInvocationID.x;
    if (index >= Lighting.SourceCount) return;
    if((Lighting.Incremental&8u)!=0u && AngularWords[AngularFlags()+index]==0u)
    {
        uint slot=PlanetFrames[Lighting.PlanetIndex].State.w/(PlanetLightCellStride * PlanetLightCells);
        uint old=(4u+4u*slot)*PlanetSourceCount+4u*index;
        for(uint k=0u;k<3u;++k) PlanetPhotonValues[4u*index+k]=PlanetPhotonValues[old+k];
        uint bin=0u,offset=0u;
        {
            bin=AngularBin(PlanetPhotonValues[old+2u].xyz);
            offset=atomicAdd(AngularWords[AngularCounts()+bin],1u);
        }
        PlanetPhotonValues[4u*index+3u]=vec4(uintBitsToFloat(bin),uintBitsToFloat(offset),0,0);
        return;
    }
    uint source = (Lighting.Incremental & 1u) != 0u ? EmissionUpdates[index].Source.x : index;
    PlanetData planet = Planets[Lighting.PlanetIndex].Surface;
    PlanetFrame frame = PlanetFrames[Lighting.PlanetIndex];
    float unit = frame.PositionHigh.w;
    vec3 origin = frame.PositionHigh.xyz / unit;
    vec3 low = (frame.PositionLow.xyz - origin * frame.PositionLow.w) / unit;
    float referenceTime = 0.0; // 外部源采用共享观测年代，不扣相机到接收区域的光行时。
    WorldSourcePhoton photon = WorldSampleSourcePhoton(source, origin, low,
        referenceTime, frame.Velocity.xyz, planet.Shape.x / unit, frame.State.z,
        planet.Ocean.y>0.0 && planet.Ocean.w==0.0 ? 0.0 : 2e-6);
    PlanetPhotonValues[4u*index] = photon.PositionRadius;
    PlanetPhotonValues[4u*index+1u] = photon.Energy;
    PlanetPhotonValues[4u*index+2u] = photon.Direction;
    vec3 restDirection = photon.Direction.xyz;
    uint bin=0u,offset=0u;
    {
        bin=AngularBin(restDirection);
        offset=atomicAdd(AngularWords[AngularCounts()+bin],1u);
        if ((Lighting.Incremental & 4u) != 0u)
        {
            uint slot=frame.State.w/(PlanetLightCellStride*PlanetLightCells);
            uint history=(4u+4u*slot)*PlanetSourceCount+4u*source;
            bool changed=(Lighting.Incremental&8u)!=0u
                || any(notEqual(photon.PositionRadius,PlanetPhotonValues[history]))
                || any(notEqual(photon.Energy.rgb,PlanetPhotonValues[history+1u].rgb))
                || any(notEqual(photon.Direction,PlanetPhotonValues[history+2u]));
            if(changed)
            {
                atomicMin(AngularWords[AngularDirty()+bin],index);
                uint oldBin=AngularBin(PlanetPhotonValues[history+2u].xyz);
                atomicMin(AngularWords[AngularDirty()+oldBin],index);
            }
        }
    }
    PlanetPhotonValues[4u*index+3u]=vec4(uintBitsToFloat(bin),uintBitsToFloat(offset),0,0);
}
void main()
{
    if (Lighting.Phase == 11u) { ProjectSystemPhotons(); return; }
    if (Lighting.Phase == 12u) { IntegratePlanetFarSources(); return; }
    if (Lighting.Phase == 13u) { CommitPlanetFarSources(); return; }
    if(Lighting.Phase==9u)
    {
        uint index=gl_GlobalInvocationID.x;
        if (index < Lighting.SourceCount && EmissionUpdates[index].Source.y == 0u)
            AngularWords[AngularFlags()+EmissionUpdates[index].Source.x] = 1u;
        return;
    }
    ProjectPhoton();
}
