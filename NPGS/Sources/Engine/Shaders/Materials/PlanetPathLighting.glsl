#ifndef NPGS_PLANET_PATH_LIGHTING
#define NPGS_PLANET_PATH_LIGHTING
#include "PlanetPathQuery.glsl"

// A renderer-owned lookup by the existing near-light residency slot. This is
// derived cache state, not an object identity or an editable planet property.
layout(std430,set=0,binding=59) readonly buffer PlanetResponseMappingBuffer
{
    uvec2 PlanetResponseMappings[];
};

uint PlanetFiniteResponseSlot(uint index)
{
    uint receiver=PlanetFrames[index].State.w/(PlanetLightCellStride*PlanetLightCells);
    if(receiver>=PlanetResponseMappings.length()) return PlanetPathSlots;
    uvec2 entry=PlanetResponseMappings[receiver];
    return entry.x==index ? entry.y : PlanetPathSlots;
}

struct PlanetResponseView
{
    uint Index;
    uint Slot;
    vec3 Direction;
    vec3 DensityDirection;
    float MetricLength;
    vec3 Radial;
    float Altitude;
    float Distance;
    float CenterScale;
    float OutgoingRatio;
};

PlanetResponseView PlanetMakeResponseView(uint index,uint slot,uvec2 pixel,
    PlanetLocalRay ray,vec3 direction,vec4 segment)
{
    PlanetData planet=Planets[index].Surface;
    float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,segment.x);
    vec3 radial=normalize(ray.Radial+segment.x/(planet.Shape.x+ray.Altitude)*ray.Direction);
    float centerScale=0.5*(1.0+planet.Shape.y);
    float outgoingRatio=planet.Shape.y<1.0 ? 1.0/(ray.MetricLength*centerScale) : 1.0;
    return PlanetResponseView(index,slot,direction,ray.Direction,ray.MetricLength,radial,
        altitude-PlanetOpaqueHeight(planet),segment.y-segment.x,centerScale,outgoingRatio);
}

PlanetResponseView PlanetMakeGroundResponseView(uint index,uint slot,
    PlanetLocalRay ray,vec3 direction,vec4 segment)
{
    return PlanetMakeResponseView(index,slot,uvec2(0),ray,direction,segment);
}

vec3 PlanetPathDirectionalSource(PlanetResponseView view,vec3 incoming)
{
    PlanetData planet=Planets[view.Index].Surface;
    vec3 mapped=PlanetDensityPosition(planet,incoming);
    float metric=length(mapped);
    float incomingRatio=planet.Shape.y<1.0 ? 1.0/(metric*view.CenterScale) : 1.0;
    return PlanetPathSegment(PlanetMakePathMedium(planet),view.Slot,view.Radial,view.Altitude,
        view.DensityDirection,view.Distance,mapped/metric,vec2(view.OutgoingRatio,incomingRatio))
        *PlanetRayleighDisk(incoming,1.0,-view.Direction,planet.Chemistry.y);
}

bool PlanetResponseNeedsIntegration(PlanetResponseView view,vec4 geometry)
{
    PlanetData planet=Planets[view.Index].Surface;
    bool parallel=geometry.x*(1.0+planet.Shape.z/planet.Shape.x)<1e-4;
    return !parallel || geometry.y>0.02 || planet.RingShape.w>0.0;
}

void PlanetResponseIntegration(PlanetResponseView view,vec4 energy,vec4 direction,vec4 geometry,
    out PlanetLocalRay local,out PlanetLight source,out int panels,out bool normalizeTransmission)
{
    PlanetData planet=Planets[view.Index].Surface;
    source=PlanetLight(vec4(direction.xyz/geometry.x,geometry.y/geometry.x),energy,direction);
    float depth=2.0*max(planet.Rayleigh.r,max(planet.Rayleigh.g,planet.Rayleigh.b))
        *PlanetOutwardLookup(planet.Shape.x,planet.Rayleigh.w,0.0)/min(1.0,planet.Shape.y);
    local=PlanetLocalRay(view.Radial,view.Altitude+PlanetOpaqueHeight(planet),
        view.DensityDirection,view.MetricLength,dot(view.Radial,view.DensityDirection),vec3(0),vec3(0),vec2(0));
    panels=max(1,int(ceil(sqrt(depth))));
    normalizeTransmission=depth>1.0;
}

vec3 PlanetResponseCachedSource(PlanetResponseView view,vec4 energy,vec4 direction,vec4 geometry)
{
    if(!(view.Distance>0.0)) return vec3(0);
    vec3 center=direction.xyz;
    bool finite=geometry.y>0.0;
    mat3 disk=PlanetFieldBasis(center);
    float gap=(2.0/3.0)*geometry.y*geometry.y/(1.0+direction.w);
    vec3 result=vec3(0);
    for(uint node=0u;node<(finite ? 7u : 1u);++node)
    {
        vec3 incoming=center;
        float weight=finite ? 0.25 : 1.0;
        if(node>0u)
        {
            float phi=6.283185307179586*float(node-1u)/6.0;
            incoming=(1.0-gap)*center+sqrt(gap*(2.0-gap))
                *(cos(phi)*disk[0]+sin(phi)*disk[1]);
            weight=0.125;
        }
        result+=weight*PlanetPathDirectionalSource(view,incoming);
    }
    return result*energy.rgb;
}

vec3 PlanetResponseSource(PlanetResponseView view,vec4 energy,vec4 direction,vec4 geometry)
{
    if(!(view.Distance>0.0)) return vec3(0);
    // Nearby sources retain the original finite-source integration.
    if(PlanetResponseNeedsIntegration(view,geometry))
    {
        PlanetLocalRay local;
        PlanetLight source;
        int panels;
        bool normalizeTransmission;
        PlanetResponseIntegration(view,energy,direction,geometry,local,source,panels,normalizeTransmission);
        return PlanetIntegrateSolidSourceData(view.Index,local,view.Direction,vec4(0,view.Distance,-1,1),
            source,geometry.xy,true,panels,normalizeTransmission);
    }
    return PlanetResponseCachedSource(view,energy,direction,geometry);
}

#endif
