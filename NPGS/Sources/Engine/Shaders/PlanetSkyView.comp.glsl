#version 450
#pragma shader_stage(compute)
#ifdef NPGS_OCEAN_COLLECT
#define NPGS_PLANET_FUSED_MEDIUM
#endif
#define NPGS_PLANET_SKY_WRITE
#define NPGS_VERTEX_SOURCE
#define NPGS_REFLECTION_SKY
// RecordPlanetSkyViews selects this entry only when no shared model exists.
// Response and ocean-work variants retain their explicit response slot.
#if !defined(NPGS_RESPONSE_SKY_ONLY) && !defined(NPGS_OCEAN_WORK)
#define NPGS_PLANET_UNCACHED_ATMOSPHERE
#endif
#ifdef NPGS_OCEAN_WORK
struct PlanetOceanRayWork { vec4 Radiance; uvec4 Sources; };
layout(std430,set=0,binding=51) buffer PlanetOceanWorkBuffer
{
    uvec4 OceanDispatch[4];
    vec2 OceanSourceMetrics[128];
    PlanetOceanRayWork OceanRays[];
};
#endif
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_camera.glsl"
#include "WorldScene_catalog.glsl"
#include "WorldScene_volume.glsl"
#include "WorldSky_unresolved.glsl"
#include "Materials/PlanetSkyView.glsl"
#include "Materials/PlanetBrdf.h"
#include "Materials/PlanetResponseQuery.glsl"
#include "Materials/PlanetSkyLinear.glsl"
layout(local_size_x=8, local_size_y=8) in;
layout(push_constant) uniform PlanetSkyArgs { uint PlanetIndex; uint ResponseSlot; uint UpdateMode; } SkyArgs;
#ifdef NPGS_PLANET_UNCACHED_ATMOSPHERE
#define PlanetSkyResponseSlot 4u
#else
#define PlanetSkyResponseSlot SkyArgs.ResponseSlot
#endif
vec3 GroundReflection(uint index, PlanetLocalRay ray, vec3 direction, float distance, out vec3 radial)
{
    PlanetData planet=Planets[index].Surface;
    radial=normalize(ray.Radial+distance/(planet.Shape.x+ray.Altitude)*ray.Direction);
    return reflect(direction,PlanetSurfaceNormal(planet,radial));
}
bool PlanetOceanRay(uint index,PlanetLocalRay cameraRay,vec3 direction,float groundDistance,uint sampleIndex,
    out PlanetLocalRay ray,out vec3 incoming,out vec4 segment,out float weight)
{
    PlanetData planet=Planets[index].Surface;
    uint count=planet.Ocean.w>0.0 ? 8u : 1u;
    weight=0.0;
    if(sampleIndex>=count) return false;
    vec3 radial;
    incoming=GroundReflection(index,cameraRay,direction,groundDistance,radial);
    vec3 normal=PlanetSurfaceNormal(planet,radial);
    mat3 basis=PlanetFieldBasis(normal);
    vec3 outgoing=transpose(basis)*(-direction);
    weight=1.0;
    if(planet.Ocean.w>0.0)
    {
        vec2 uv=vec2((float(sampleIndex)+0.5)/8.0,fract(float(sampleIndex)*0.61803398875));
        vec3 halfVector=PlanetOceanVisibleNormal(outgoing,planet.Ocean.w,uv);
        vec3 local=reflect(-outgoing,halfVector);
        weight=PlanetOceanSampleWeight(outgoing,halfVector,local,planet.Ocean.w,planet.Ocean.z);
        incoming=basis*local;
    }
    weight/=float(count);
    if(weight==0.0) return false;
    ray.Radial=radial;ray.Altitude=PlanetOpaqueHeight(planet);
    vec3 mapped=PlanetDensityPosition(planet,incoming);
    ray.MetricLength=length(mapped);ray.Direction=mapped/ray.MetricLength;
    ray.Mu=dot(radial,ray.Direction);
    segment=PlanetClipSegment(planet.Shape.x,planet.Shape.z,ray.Altitude,ray.Mu,1e30,false);
    return true;
}
vec3 PlanetReflectedSky(uint index,PlanetLocalRay cameraRay,vec3 direction,float groundDistance)
{
    PlanetData planet=Planets[index].Surface;
    // Rough water consumes the shared hemispheric sky flux in its BRDF.
    // Perfect mirrors retain the directional reflected-atmosphere path.
    if (planet.Shape.w>0.0 && planet.Ocean.w>0.0 && PlanetHasDiffuseField(planet)) return vec3(0.0);
    vec3 light=vec3(0);
    uint count=Planets[index].Surface.Ocean.w>0.0 ? 8u : 1u;
    for(uint sampleIndex=0u;sampleIndex<count;++sampleIndex)
    {
        PlanetLocalRay ray;vec3 incoming;vec4 segment;float weight;
        if(!PlanetOceanRay(index,cameraRay,direction,groundDistance,sampleIndex,ray,incoming,segment,weight)) continue;
#ifdef NPGS_RESPONSE_OCEAN
        vec3 atmosphere=PlanetGroundSkyResponse(index,PlanetSkyResponseSlot,ray,incoming,segment);
#else
        vec3 atmosphere=PlanetSkyResponseSlot<4u
            ? PlanetGroundSkyResponse(index,PlanetSkyResponseSlot,ray,incoming,segment)
            : PlanetIntegrateAtmosphere(index,ray,incoming,segment);
#endif
        light+=weight*atmosphere;
    }
    return light;
}


void main()
{
#ifdef NPGS_OCEAN_PREPARE
    uint index=SkyArgs.PlanetIndex,base=PlanetAnalyticBase(index);
    uint count=floatBitsToUint(PlanetLightValues[base].x);
    bool parallel=count<=128u;
    uint lane=gl_LocalInvocationIndex;
    if(lane==0u)
    {
        OceanDispatch[0]=uvec4(parallel ? 64u : 0u,8u,8u,0u);
        OceanDispatch[1]=OceanDispatch[0];
        OceanDispatch[2]=uvec4(parallel ? 64u : 0u,8u,1u,0u);
        OceanDispatch[3]=uvec4(parallel ? 0u : 64u,16u,1u,0u);
    }
    if(parallel)
        for(uint source=lane;source<count;source+=64u)
        {
            vec3 direction=PlanetLightValues[base+3u+4u*source].xyz;
            float metric=length(PlanetDensityPosition(Planets[index].Surface,direction));
            OceanSourceMetrics[source]=vec2(1.0/metric,1.0/(metric*0.5*(1.0+Planets[index].Surface.Shape.y)));
        }
#else
    uvec2 pixel=gl_GlobalInvocationID.xy;
#ifndef NPGS_OCEAN_WORK
    PlanetBuildViewSource(SkyArgs.PlanetIndex,pixel);
    // The local material consumes the finite source cache, physical ground
    // lighting and shared diffuse ocean flux for this capability combination.
    if (SkyArgs.UpdateMode == 8u) return;
#endif
#ifdef NPGS_OCEAN_INTEGRATE
    if(all(equal(OceanRays[(gl_GlobalInvocationID.z*64u+pixel.y)*512u+pixel.x].Sources,uvec4(0u)))) return;
#endif
#ifdef NPGS_OCEAN_RESOLVE
    uint slot=PlanetFrames[SkyArgs.PlanetIndex].State.w/(PlanetLightCellStride * PlanetLightCells);
    uint at=3u*(slot*PlanetSkyPixels+pixel.y*PlanetSkyWidth+pixel.x)+2u;
    vec3 reflection=vec3(0);
    for(uint sampleIndex=0u;sampleIndex<8u;++sampleIndex)
        reflection+=OceanRays[(sampleIndex*64u+pixel.y)*512u+pixel.x].Radiance.rgb;
    PlanetSkyValues[at]=vec4(reflection,0);
#else
    if(pixel.x>=PlanetSkyWidth || pixel.y>=PlanetSkyHeight)return;
    uint index=SkyArgs.PlanetIndex;
    PlanetData planet=Planets[index].Surface;
    if (planet.Shape.w==0.0 && planet.Rayleigh.w>0.0 && (pixel.y>=128u || pixel.x>=256u)) return;
    PlanetLocalRay ray=PlanetCameraRay(index,vec3(1,0,0));
    vec2 limits=PlanetSkyLimits(planet,ray.Altitude);
    vec3 densityDirection=PlanetSkyDirection(planet,ray,limits,pixel);
    vec3 physicalDirection=normalize(PlanetPhysicalPosition(planet,densityDirection));
    ray.Direction=densityDirection;
    ray.MetricLength=length(PlanetDensityPosition(planet,physicalDirection));
    ray.Mu=dot(ray.Radial,ray.Direction);
    vec4 segment=PlanetClipSegment(planet.Shape.x,planet.Shape.z,ray.Altitude,ray.Mu,1e30,
        planet.Shape.w>0.0 && pixel.y<PlanetSkyHeight/2u);
    if (planet.Shape.w > 0.0 && ray.Altitude >= PlanetOpaqueHeight(planet) && pixel.y < PlanetSkyHeight/2u)
    {
        float ground = PlanetSkyGroundDistance(planet, ray, pixel.y);
        segment.y = ground;
        segment.z = ground;
        segment.w = 1.0;
        if (planet.Shape.z == 0.0) segment.x = ground;
    }
#if defined(NPGS_OCEAN_COLLECT) || defined(NPGS_OCEAN_INTEGRATE)
    uint work=(gl_GlobalInvocationID.z*64u+pixel.y)*512u+pixel.x;
#ifdef NPGS_OCEAN_COLLECT
    OceanRays[work].Radiance=vec4(0);
    OceanRays[work].Sources=uvec4(0u);
#endif
    PlanetLocalRay reflectedRay;vec3 incoming;vec4 reflectedSegment;float weight;
    if(segment.z<0.0 || !PlanetOceanRay(index,ray,physicalDirection,segment.z,gl_GlobalInvocationID.z,
        reflectedRay,incoming,reflectedSegment,weight)) return;
#ifdef NPGS_OCEAN_COLLECT
    // The same shared source integral supplies the rough-water quadrature.
    // No separately integrated direct-source remainder is left for this ray.
    uvec4 selected=uvec4(0u);
    vec3 reflected=PlanetIntegrateAtmosphere(index,reflectedRay,incoming,reflectedSegment);
    OceanRays[work].Radiance=vec4(weight*reflected,weight);
    OceanRays[work].Sources=selected;
#else
    OceanRays[work].Radiance.rgb+=weight*PlanetGroundSkyIntegrate(index,reflectedRay,incoming,
        reflectedSegment,OceanRays[work].Sources,0u);
#endif
#else
    vec3 light=vec3(0),groundLight=vec3(0);
    if((SkyArgs.UpdateMode&2u)!=0u)
        PlanetEvaluateLinearSky(index,PlanetSkyResponseSlot,pixel,ray,physicalDirection,segment,
            (SkyArgs.UpdateMode&1u)!=0u,(SkyArgs.UpdateMode&4u)!=0u,light,groundLight);
    else
    {
#ifdef NPGS_RESPONSE_SKY_ONLY
    light=PlanetResponseSky(index,PlanetSkyResponseSlot,pixel,ray,physicalDirection,segment);
#else
    light=PlanetSkyResponseSlot<4u
        ? PlanetResponseSky(index,PlanetSkyResponseSlot,pixel,ray,physicalDirection,segment)
        : PlanetIntegrateAtmosphere(index,ray,physicalDirection,segment);
#endif

    if (segment.z>=0.0 && planet.Shape.w>0.0 && pixel.y<PlanetSkyHeight/2u)
    {
        vec3 radial=PlanetSkyGroundRadial(planet,ray,pixel,segment.z);
        PlanetIncidentMoments unused;
        PlanetIncidentField(index,radial,PlanetOpaqueHeight(planet),unused,groundLight);
        if(PlanetHasDiffuseField(planet)) groundLight+=PlanetCloudFluxSample(index,radial,0u,false);
    }
    }
    vec3 reflection=vec3(0.0);
#if !defined(NPGS_RESPONSE_SKY_ONLY) || defined(NPGS_RESPONSE_OCEAN)
    if (PlanetHasWaterReflection(planet) && segment.z>=0.0)
        reflection=PlanetReflectedSky(index,ray,physicalDirection,segment.z);
#endif
    uint slot=PlanetFrames[index].State.w/(PlanetLightCellStride * PlanetLightCells);
    uint at=3u*(slot*PlanetSkyPixels+pixel.y*PlanetSkyWidth+pixel.x);
    PlanetSkyValues[at]=PlanetEncodeSkyLight(light);
    PlanetSkyValues[at+1u]=PlanetEncodeSkyLight(groundLight);
    PlanetSkyValues[at+2u]=vec4(reflection,0.0);
#endif
#endif
#endif
}
