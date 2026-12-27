#ifndef NPGS_PLANET_SKY_LINEAR
#define NPGS_PLANET_SKY_LINEAR
#include "PlanetSkyDelta.glsl"
layout(std430,set=0,binding=48) buffer PlanetSkyLinearBuffer { vec4 SkyLinearValues[]; };
void PlanetEvaluateLinearSky(uint index,uint responseSlot,uvec2 pixel,PlanetLocalRay ray,
    vec3 direction,vec4 segment,bool incremental,bool residualOnly,out vec3 light,out vec3 groundLight)
{
    PlanetData planet=Planets[index].Surface;
    uint slot=PlanetFrames[index].State.w/(PlanetLightCellStride * PlanetLightCells);
    uint state=6u*(slot*PlanetSkyPixels+pixel.y*PlanetSkyWidth+pixel.x);
    vec3 high=vec3(0),low=vec3(0),groundHigh=vec3(0),groundLow=vec3(0);
    if(incremental)
    {
        high=SkyLinearValues[state].rgb;low=SkyLinearValues[state+1u].rgb;
        groundHigh=SkyLinearValues[state+3u].rgb;groundLow=SkyLinearValues[state+4u].rgb;
        PlanetAddSky(high,low,-SkyLinearValues[state+2u].rgb);
        PlanetAddSky(groundHigh,groundLow,-SkyLinearValues[state+5u].rgb);
    }
    uint base=PlanetAnalyticBase(index);
    uint count=residualOnly ? 0u : (incremental ? SkyChangeWords[PlanetSkyChangeBase(index)] : floatBitsToUint(PlanetLightValues[base].x));
    bool surface=segment.z>=0.0 && pixel.y<64u;
    vec3 radial=surface ? PlanetSkyGroundRadial(planet,ray,pixel,segment.z) : vec3(0);
    vec3 normal=surface ? PlanetSurfaceNormal(planet,radial) : vec3(0);
    PlanetResponseView view;
    if(responseSlot<4u)view=PlanetMakeResponseView(index,responseSlot,pixel,ray,direction,segment);
    for(uint source=0u;source<count;++source)
    {
        vec4 position,energy,angle,geometry;
        if(incremental)
        {
            position=PlanetSkyChangedValue(index,source,0u);energy=PlanetSkyChangedValue(index,source,1u);
            angle=PlanetSkyChangedValue(index,source,2u);geometry=PlanetSkyChangedValue(index,source,3u);
        }
        else
        {
            uint at=base+1u+4u*source;
            position=PlanetLightValues[at];energy=PlanetLightValues[at+1u];
            angle=PlanetLightValues[at+2u];geometry=PlanetLightValues[at+3u];
        }
        if(responseSlot<4u)
        {
            precise vec3 contribution=PlanetResponseSource(view,energy,angle,geometry);
            PlanetAddSky(high,low,contribution);
        }
        if(surface)
        {
            vec3 incoming;
            precise vec3 incident=PlanetAnalyticEnergyData(planet,PlanetLight(position,energy,angle),geometry.xy,radial,PlanetOpaqueHeight(planet),incoming);
            precise vec3 contribution=incident*max(0.0,dot(normal,incoming));
            PlanetAddSky(groundHigh,groundLow,contribution);
        }
    }
    vec3 residual=responseSlot<4u ? PlanetResponseResidual(pixel,direction,planet.Chemistry.y) : vec3(0);
    vec3 groundResidual=vec3(0);
    if(surface)
    {
        PlanetIncidentMoments unused;
        PlanetIncidentFieldInternal(index,radial,PlanetOpaqueHeight(planet),false,unused,groundResidual);
        if(PlanetHasDiffuseField(planet)) groundResidual+=PlanetCloudFluxSample(index,radial,0u,false);
    }
    PlanetAddSky(high,low,residual);PlanetAddSky(groundHigh,groundLow,groundResidual);
    SkyLinearValues[state]=vec4(high,0);SkyLinearValues[state+1u]=vec4(low,0);
    SkyLinearValues[state+2u]=vec4(residual,0);
    SkyLinearValues[state+3u]=vec4(groundHigh,0);SkyLinearValues[state+4u]=vec4(groundLow,0);
    SkyLinearValues[state+5u]=vec4(groundResidual,0);
    light=high+low;groundLight=groundHigh+groundLow;
}
#endif
