#version 450
#pragma shader_stage(compute)
float WorldLength(vec3 value) { return length(value); }
#include "Materials/PlanetLighting.glsl"
#include "Materials/PlanetCloudDensity.glsl"
#include "Materials/PlanetCloudShadowQuery.glsl"
struct PlanetShadowQuery { vec4 Point;vec4 Reference;vec4 Previous;vec4 Cached; };
layout(std430,set=0,binding=63) buffer PlanetShadowQueryBuffer { PlanetShadowQuery ShadowQueries[]; };
layout(local_size_x=64) in;
layout(push_constant) uniform ShadowQueryArgs { uint Index;uint Count;uint Nodes; } ShadowArgs;

vec3 PlanetReferenceCloudTransmission(uint index,PlanetLocalRay ray)
{
    PlanetData planet=Planets[index].Surface;
    vec3 depth=vec3(0);
    for(uint layer=0u;layer<4u;++layer)
    {
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        if(!(cloud.Shape.z>0.0)) continue;
        PlanetRingSegments intervals=PlanetCloudIntervals(planet,ray,cloud.Shape.xy,1e30);
        for(int side=0;side<intervals.Count;++side)
        {
            vec2 interval=side==0 ? intervals.Near : intervals.Far;
            float step=(interval.y-interval.x)/float(ShadowArgs.Nodes);
            vec3 sum=vec3(0.0);
            for(uint node=0u;node<ShadowArgs.Nodes;++node)
            {
                float distance=(interval.x+(float(node)+0.5)*step)*ray.MetricLength;
                float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,distance);
                vec3 radial=normalize(ray.Radial+distance/(planet.Shape.x+ray.Altitude)*ray.Direction);
                sum+=PlanetCloudDensity(index,layer,radial,altitude,0.0)
                    *PlanetLocalCloudOptics(index,layer,radial).Extinction.rgb;
            }
            depth+=step*sum;
        }
    }
    return exp(-depth);
}

void main()
{
    uint query=gl_GlobalInvocationID.x;
    if(query>=ShadowArgs.Count) return;
    uint index=ShadowArgs.Index,source=floatBitsToUint(ShadowQueries[query].Cached.w);
    vec4 point=ShadowQueries[query].Point;
    PlanetData planet=Planets[index].Surface;
    vec3 position=planet.Shape.x*PlanetPhysicalPosition(planet,point.xyz*(1.0+point.w/planet.Shape.x));
    uint at=PlanetAnalyticBase(index)+1u+4u*source;
    vec3 incoming=ShadowQueries[query].Reference.w>0.0 ? PlanetLightValues[at+2u].xyz
        : normalize(PlanetLightValues[at].xyz-position/planet.Shape.x);
    vec3 mapped=PlanetDensityPosition(planet,incoming);
    float metric=length(mapped);
    vec3 direction=mapped/metric;
    PlanetLocalRay ray=PlanetLocalRay(point.xyz,point.w,direction,metric,
        dot(point.xyz,direction),position,vec3(0),vec2(0));
    ShadowQueries[query].Reference.rgb=PlanetReferenceCloudTransmission(index,ray);
    ShadowQueries[query].Previous.rgb=PlanetCloudSegmentTransmission(index,ray,0.0,1e30,0.0);
    ShadowQueries[query].Cached.rgb=PlanetCloudCachedTransmission(index,source,point.xyz,point.w,position,incoming,0.0);
}
