#ifndef NPGS_PLANET_CLOUD_SHADOW_STORAGE
#define NPGS_PLANET_CLOUD_SHADOW_STORAGE
#include "PlanetCloudShadowLayout.h"
#include "PlanetCloudColumn.h"
#include "PlanetCloudShadowGeometry.h"
layout(std430,set=0,binding=60) readonly buffer PlanetCloudShadowRequestBuffer
{
    PlanetCloudShadowRequest CloudShadowRequests[];
};
#ifdef NPGS_CLOUD_SHADOW_STATE_WRITE
layout(std430,set=0,binding=61) buffer PlanetCloudShadowStateBuffer
#else
layout(std430,set=0,binding=61) readonly buffer PlanetCloudShadowStateBuffer
#endif
{
    PlanetCloudShadowState CloudShadowStates[];
};
#ifdef NPGS_CLOUD_SHADOW_WRITE
layout(std430,set=0,binding=62) buffer PlanetCloudShadowSampleBuffer
#else
layout(std430,set=0,binding=62) readonly buffer PlanetCloudShadowSampleBuffer
#endif
{
    uvec2 CloudShadowSamples[];
};

vec4 PlanetReadCloudShadowSample(uint address)
{
    uvec2 value=CloudShadowSamples[address];
    return vec4(unpackHalf2x16(value.x),unpackHalf2x16(value.y));
}

// The two half-shells share one closest point and one short span. Store a
// near-side tail and far-side prefix, so neither query subtracts two totals.
float PlanetCloudShadowMass(uint address,vec3 column,float altitude,float radius,bool nearSide)
{
    float coordinate=PlanetCloudColumnCoordinate(radius,column,altitude-column.z)*float(PlanetShadowCells);
    uint first=min(uint(coordinate),PlanetShadowCells-1u);
    float fraction=coordinate-float(first);
    vec4 a=PlanetReadCloudShadowSample(address+first);
    vec4 b=PlanetReadCloudShadowSample(address+first+1u);
    float width=1.0/float(PlanetShadowCells);
    if(nearSide)
        return PlanetCloudColumnCubic(b.x,a.x,width*vec2(b.y,a.y),1.0-fraction);
    float nearTotal=PlanetReadCloudShadowSample(address).x;
    return nearTotal+PlanetCloudColumnCubic(a.z,b.z,width*vec2(a.w,b.w),fraction);
}
#endif
