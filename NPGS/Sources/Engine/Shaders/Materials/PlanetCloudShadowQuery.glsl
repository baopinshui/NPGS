#ifndef NPGS_PLANET_CLOUD_SHADOW_QUERY
#define NPGS_PLANET_CLOUD_SHADOW_QUERY
#include "PlanetCloudShadowStorage.glsl"
#include "PlanetCloudShadowCube.glsl"

vec3 PlanetCloudCachedTransmission(uint index,uint source,vec3 radial,float altitude,
    vec3 position,vec3 incoming,float footprintMeters)
{
    if(Planets[index].Surface.State.w==0u) return vec3(1.0);
    uint receiver=PlanetFrames[index].State.w/(PlanetLightCellStride*PlanetLightCells);
    uint map=(receiver*PlanetAnalyticCapacity+source)*4u;
#ifndef NPGS_PLANET_VIEW_CAPABILITY
    if(map>=CloudShadowStates.length() || CloudShadowStates[map].Identity.x!=index
        || CloudShadowStates[map].Identity.w==0u)
        return PlanetCloudTransmission(index,position,incoming,footprintMeters);
#endif
    // ViewSource admits only resident candidates. RecordWorldScene builds
    // every active source's map and barriers it before these material draws.
    // Other consumers retain the unprepared finite-chord fallback above.
    return PlanetCloudCubeTransmission(index,source,CloudShadowStates[map].Identity.z,radial,altitude);
}
vec3 PlanetCloudLocalShadow(uint index,uint source,vec3 radial,float altitude,
    vec3 position,vec3 incoming,float footprint,float referenceDistance,float maximumDistance,
    float sineRadius,float weight,float opaqueDepth)
{
    PlanetData planet=Planets[index].Surface;
    vec3 densityDirection=PlanetDensityPosition(planet,incoming);
    float metric=length(densityDirection);
    densityDirection/=metric;
    float mu=dot(radial,densityDirection);
    float top=altitude,bottom=altitude;
    for(uint layer=0u;layer<4u;++layer)
        if(PlanetClouds[4u*index+layer].Shape.z>0.0)
        {
            top=max(top,PlanetClouds[4u*index+layer].Shape.y);
            bottom=min(bottom,PlanetClouds[4u*index+layer].Shape.x);
        }
    float outerDistance=PlanetClipSegment(planet.Shape.x,top,altitude,mu,
        maximumDistance*metric,false).y/metric;
    if(!(outerDistance>0.0)) return vec3(1.0);
    // A downward ray can leave the shell toward the interior. Do not spread
    // twelve local samples across a planetary diameter and skip the near cloud.
    vec4 inner=PlanetClipSegment(planet.Shape.x,bottom,altitude,mu,
        outerDistance*metric,false);
    float distance=inner.w!=0.0 ? min(outerDistance,inner.x/metric) : outerDistance;
    bool coarseOnly=!(distance>0.0);
    vec3 depth=vec3(0.0);
    float first=0.0;
    if(!coarseOnly)
    {
#ifdef NPGS_CLOUD_LIGHT_GRID_BUILD
    distance=min(distance,referenceDistance);
    float firstStep=max(footprint,referenceDistance/63.0);
    uint samples=uint(clamp(ceil(log2(1.0+distance/firstStep)),2.0,6.0));
#else
    float firstStep=max(footprint,referenceDistance/255.0);
    uint samples=uint(clamp(ceil(log2(1.0+distance/firstStep)),2.0,12.0));
#endif
    float normalization=1.0/(exp2(float(samples))-1.0);
    // Fine near the receiver, wider cells farther away. The stellar cone and
    // cell width filter density together, rather than jittering a sparse ray.
    for(uint cell=0u;cell<samples;++cell)
    {
        float last=cell+1u==samples ? distance
            : distance*(exp2(float(cell+1u))-1.0)*normalization;
        float step=last-first;
        float along=0.5*(first+last);
        float mapped=along*metric;
        float height=PlanetAltitude(planet.Shape.x,altitude,mu,mapped);
        vec3 normal=normalize(radial+mapped/(planet.Shape.x+altitude)*densityDirection);
        float width=max(max(footprint,along*sineRadius),0.5*step);
        vec4 amounts=PlanetCloudDensities(index,normal,height,width,15u,true);
        for(uint layer=0u;layer<4u;++layer)
        {
            float amount=amounts[layer];
            if(amount>0.0) depth+=step*amount*PlanetLocalCloudOptics(index,layer,normal).Extinction.rgb;
        }
        first=last;
        // Only actual accumulated RGB depth can hide the unresolved suffix.
        // Nominal extinction cannot declare a thin billow or a gap opaque.
        if(all(greaterThan(depth,vec3(opaqueDepth)))) break;
    }
    }
    // The cached suffix starts at the end of the detailed prefix. Never
    // multiply detailed attenuation by a cache that already contains it.
    vec3 result=exp(-depth);
    vec3 coarse=vec3(1.0);
    // Prefix suffix and coarse blend use one cached/fallback query body.
    [[dont_unroll]] for(uint query=0u;query<(coarseOnly || weight==1.0 ? 1u : 2u);++query)
    {
        bool suffix=!coarseOnly && query==0u;
        if(suffix && first>=outerDistance) continue;
        vec3 queryRadial=radial,queryPosition=position;
        float queryAltitude=altitude,queryFootprint=footprint;
        if(suffix)
        {
            float mapped=first*metric;
            queryAltitude=PlanetAltitude(planet.Shape.x,altitude,mu,mapped);
            queryRadial=normalize(radial+mapped/(planet.Shape.x+altitude)*densityDirection);
            queryPosition=position+first*incoming;
            queryFootprint=footprint+first*sineRadius;
        }
        vec3 value=PlanetCloudCachedTransmission(index,source,queryRadial,queryAltitude,
            queryPosition,incoming,queryFootprint);
        if(suffix) result*=value;
        else coarse=value;
    }
    if(coarseOnly) return coarse;
    if(weight==1.0) return result;
    return mix(coarse,result,weight);
}
#endif
