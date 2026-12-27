#ifndef NPGS_PLANET_SKY_DELTA
#define NPGS_PLANET_SKY_DELTA
#include "PlanetLightLayout.h"
layout(std430,set=0,binding=47) buffer PlanetSkyChanges { uint SkyChangeWords[]; };
uint PlanetSkyChangeBase(uint index)
{
    return (PlanetFrames[index].State.w/(PlanetLightCellStride * PlanetLightCells))*PlanetSkyChangeStride;
}
vec4 PlanetSkyChangedValue(uint index,uint source,uint field)
{
    uint at=PlanetSkyChangeBase(index)+4u+16u*source+4u*field;
    return uintBitsToFloat(uvec4(SkyChangeWords[at],SkyChangeWords[at+1u],SkyChangeWords[at+2u],SkyChangeWords[at+3u]));
}
// Renormalized two-float accumulation keeps weak illumination across bright-source removal.
void PlanetAddSky(inout vec3 high,inout vec3 low,vec3 value)
{
    precise vec3 sum=high+value;
    precise vec3 virtualValue=sum-high;
    precise vec3 error=(high-(sum-virtualValue))+(value-virtualValue);
    precise vec3 remainder=low+error;
    precise vec3 total=sum+remainder;
    precise vec3 tail=remainder-(total-sum);
    high=total;low=tail;
}
#endif
