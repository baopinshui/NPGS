#ifndef NPGS_PLANET_RESPONSE_QUERY
#define NPGS_PLANET_RESPONSE_QUERY
#include "PlanetPathLighting.glsl"
layout(std430,set=0,binding=44) readonly buffer PlanetResidualBuffer { vec4 ResidualMoments[]; };
uint PlanetPopSource(inout uvec4 mask)
{
    uint word=mask.x!=0u ? 0u : mask.y!=0u ? 1u : mask.z!=0u ? 2u : 3u;
    uint result=32u*word+uint(findLSB(mask[word]));
    mask[word]&=mask[word]-1u;
    return result;
}
vec3 PlanetPrepareGroundBatch(PlanetResponseView view,uint block,uint count,vec3 preceding,out uvec4 selected)
{
    uint base=PlanetAnalyticBase(view.Index);
    selected=uvec4(0u);
    vec3 light=vec3(0);
    for(uint entry=0u;entry<min(128u,count-block);++entry)
    {
        uint at=base+1u+4u*(block+entry);
        light+=PlanetResponseSource(view,PlanetLightValues[at+1u],PlanetLightValues[at+2u],PlanetLightValues[at+3u]);
    }
    return light;
}
float PlanetGroundTangentDepth(PlanetData planet)
{
    vec3 depth=2.0*PlanetOpticalDepth(planet,PlanetColumnLookup(planet,0.0,0.0))
        /min(1.0,1.0/planet.Shape.y);
    return max(depth.r,max(depth.g,depth.b));
}
vec3 PlanetGroundSkyPrepare(uint index,uint slot,PlanetLocalRay ray,vec3 direction,vec4 segment,out uvec4 selected)
{
    float depth=PlanetGroundTangentDepth(Planets[index].Surface);
    vec3 residual=PlanetIntegrateSolidSource(index,ray,direction,segment,0u,false,
        max(1,int(ceil(sqrt(depth)))),depth>1.0);
    PlanetResponseView view=PlanetMakeGroundResponseView(index,slot,ray,direction,segment);
    uint count=floatBitsToUint(PlanetLightValues[PlanetAnalyticBase(index)].x);
    return residual+PlanetPrepareGroundBatch(view,0u,count,residual,selected);
}
vec3 PlanetGroundSkyIntegrate(uint index,PlanetLocalRay ray,vec3 direction,vec4 segment,uvec4 selected,uint block)
{
    int panels=max(8,int(ceil(sqrt(PlanetGroundTangentDepth(Planets[index].Surface)))));
    vec3 light=vec3(0);
    while(any(notEqual(selected,uvec4(0u))))
        light+=PlanetIntegrateSolidSource(index,ray,direction,segment,block+PlanetPopSource(selected),true,panels,false);
    return light;
}
vec3 PlanetGroundSkyResponse(uint index,uint slot,PlanetLocalRay ray,vec3 direction,vec4 segment)
{
    float depth=PlanetGroundTangentDepth(Planets[index].Surface);
    vec3 light=PlanetIntegrateSolidSource(index,ray,direction,segment,0u,false,
        max(1,int(ceil(sqrt(depth)))),depth>1.0);
    PlanetResponseView view=PlanetMakeGroundResponseView(index,slot,ray,direction,segment);
    uint count=floatBitsToUint(PlanetLightValues[PlanetAnalyticBase(index)].x);
    for(uint block=0u;block<count;block+=128u)
    {
        uvec4 selected;
        light+=PlanetPrepareGroundBatch(view,block,count,light,selected);
        light+=PlanetGroundSkyIntegrate(index,ray,direction,segment,selected,block);
    }
    return light;
}
vec3 PlanetResponseResidual(uvec2 pixel,vec3 direction,float depolarization)
{
    uint a=(pixel.x/8u), b=(a+1u)%64u;
    uint first=6u*(pixel.y*64u+a), second=6u*(pixel.y*64u+b);
    float f=float(pixel.x%8u)/8.0;
    PlanetIncidentMoments residual;
    residual.XX=mix(ResidualMoments[first].rgb,ResidualMoments[second].rgb,f);
    residual.YY=mix(ResidualMoments[first+1u].rgb,ResidualMoments[second+1u].rgb,f);
    residual.ZZ=mix(ResidualMoments[first+2u].rgb,ResidualMoments[second+2u].rgb,f);
    residual.XY=mix(ResidualMoments[first+3u].rgb,ResidualMoments[second+3u].rgb,f);
    residual.XZ=mix(ResidualMoments[first+4u].rgb,ResidualMoments[second+4u].rgb,f);
    residual.YZ=mix(ResidualMoments[first+5u].rgb,ResidualMoments[second+5u].rgb,f);
    return PlanetRayleighIncident(residual,-direction,depolarization);
}
vec3 PlanetResponseSky(uint index,uint slot,uvec2 pixel,PlanetLocalRay ray,vec3 direction,vec4 segment)
{
    PlanetResponseView view=PlanetMakeResponseView(index,slot,pixel,ray,direction,segment);
    uint base=PlanetAnalyticBase(index),count=floatBitsToUint(PlanetLightValues[base].x);
    vec3 result=vec3(0.0);
    for(uint source=0u;source<count;++source)
    {
        uint at=base+1u+4u*source;
        result+=PlanetResponseSource(view,PlanetLightValues[at+1u],PlanetLightValues[at+2u],PlanetLightValues[at+3u]);
    }
    return result+PlanetResponseResidual(pixel,direction,Planets[index].Surface.Chemistry.y);
}
#endif
