#version 450
#pragma shader_stage(compute)
#include "Common/ScaledVector.glsl"
#include "Materials/PlanetLighting.glsl"
layout(local_size_x=256) in;
layout(push_constant) uniform GasSourceArgs { uint PlanetIndex; } Args;
layout(rgba32f,set=0,binding=58) uniform writeonly image3D GasSourceImage;
shared float Peak[256];
shared vec3 Sum[256];
shared uint SourceCount;

void StoreGasSource(uint source,uint component,vec4 value)
{
    uint slot=PlanetFrames[Args.PlanetIndex].State.w/(PlanetLightCellStride*PlanetLightCells);
    uint columns=uint(imageSize(GasSourceImage).x)/65u;
    ivec3 at=ivec3(65u*(slot%columns)+source%65u,
        33u*(slot/columns)+source/65u,2u*PlanetCloudFluxNodes+3u+component);
    imageStore(GasSourceImage,at,value);
}

void main()
{
    uint lane=gl_LocalInvocationIndex;
    uint slot=PlanetFrames[Args.PlanetIndex].State.w/(PlanetLightCellStride*PlanetLightCells);
    uint history=(4u+4u*slot)*PlanetSourceCount;
    float peak=0.0;
    for(uint source=lane;source<PlanetSourceCount;source+=256u)
    {
        vec3 energy=PlanetPhotonValues[history+4u*source+1u].rgb;
        peak=max(peak,max(energy.r,max(energy.g,energy.b)));
    }
    Peak[lane]=peak;
    if(lane==0u) SourceCount=0u;
    barrier();
    for(uint offset=128u;offset>0u;offset>>=1u)
    {
        if(lane<offset) Peak[lane]=max(Peak[lane],Peak[lane+offset]);
        barrier();
    }
    vec3 weak[6];
    for(uint k=0u;k<6u;++k) weak[k]=vec3(0.0);
    for(uint source=lane;source<PlanetSourceCount;source+=256u)
    {
        uint at=history+4u*source;
        vec4 energy=PlanetPhotonValues[at+1u];
        if(!any(greaterThan(energy.rgb,vec3(0.0)))) continue;
        vec4 direction=PlanetPhotonValues[at+2u];
        bool bright=max(energy.r,max(energy.g,energy.b))>1e-4*Peak[0];
        if(bright)
        {
            uint target=atomicAdd(SourceCount,1u);
            if(target<2048u)
            {
                vec4 position=PlanetPhotonValues[at];
                StoreGasSource(target,0u,position);
                StoreGasSource(target,1u,energy);
                StoreGasSource(target,2u,vec4(direction.xyz,1.0/WorldLength(position.xyz)));
                continue;
            }
        }
        // Overflow is retained in the positive remainder, never discarded.
        // K(d)=3(1+n.d)^2/(16pi), integrated by the six Cartesian directions.
        float parallel=(1.0+direction.w+direction.w*direction.w)/3.0;
        float perpendicular=0.5*(1.0-parallel);
        float first=0.5*(1.0+direction.w);
        for(uint k=0u;k<6u;++k)
        {
            float cosine=direction[k/2u]*((k&1u)==0u ? 1.0 : -1.0);
            float second=perpendicular+(parallel-perpendicular)*cosine*cosine;
            weak[k]+=energy.rgb*(0.125*(1.0+2.0*first*cosine+second));
        }
    }
    barrier();
    if(lane==0u) StoreGasSource(0u,3u,vec4(uintBitsToFloat(min(SourceCount,2048u)),0,0,0));
    for(uint k=0u;k<6u;++k)
    {
        Sum[lane]=weak[k];
        barrier();
        for(uint offset=128u;offset>0u;offset>>=1u)
        {
            if(lane<offset) Sum[lane]+=Sum[lane+offset];
            barrier();
        }
        if(lane==0u) StoreGasSource(k+1u,3u,vec4(Sum[0],0));
        barrier();
    }
}
