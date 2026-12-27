#version 450
#pragma shader_stage(fragment)
#define NPGS_PLANET_VIEW_CAPABILITY
#define NPGS_CLOUD_LIGHT_GRID_BUILD
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_camera.glsl"
#include "WorldScene_catalog_data.glsl"
#include "WorldCatalog_buffers.glsl"
#include "WorldScene_proxy.glsl"
#include "WorldScene_footprint.glsl"
#include "Materials/PlanetMaterial.glsl"
#include "Materials/PlanetCloudLightGrid.glsl"
#include "Materials/PlanetCloudIncidentCoefficients.glsl"
layout(location=0) flat in uint CatalogIndex;

void main()
{
    uvec2 pixel=uvec2(gl_FragCoord.xy);
    uint address=PlanetCloudLightGridAddress(pixel);
    MaterialPixels[address]=uvec4(0u);
    uint index=CatalogObjects[CatalogIndex].SurfaceIndex-1u;
    PlanetData planet=Planets[index].Surface;
    vec2 coord=(vec2(pixel)+0.5)*Scene.Resolution/vec2(PlanetCloudLightGridSize());
    WorldRay world=WorldFlatCameraRay(coord);
    if(world.Status!=1) return;
    vec3 worldDirection=normalize(-world.Momentum.xyz);
    vec4 photon=PlanetCameraPhoton(index,worldDirection);
    vec3 direction=photon.xyz/abs(photon.w);
    PlanetLocalRay ray=PlanetCameraRay(index,direction);
    vec4 gas=PlanetAtmosphereBoundSegment(planet,ray,1e30);
    if(gas.w==0.0) return;
    vec2 span=vec2(1e30,0.0);
    uint layers=0u;
    float visible=PlanetGasVisibleEnd(planet,ray,gas.xy)/ray.MetricLength;
    float step=planet.Shape.z/48.0;
    for(uint layer=0u;layer<4u;++layer)
    {
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        if(!(cloud.Shape.z>0.0)) continue;
        layers|=1u<<layer;
        step=min(step,(cloud.Shape.y-cloud.Shape.x)/48.0);
        PlanetRingSegments segments=PlanetCloudIntervals(planet,ray,cloud.Shape.xy,visible);
        for(int side=0;side<segments.Count;++side)
        {
            vec2 interval=side==0 ? segments.Near : segments.Far;
            span.x=min(span.x,interval.x); span.y=max(span.y,interval.y);
        }
    }
    // Bilinear consumers use this column up to one grid cell away. Include
    // their shell spans; a centre-only span unnecessarily rejects horizon rays.
    vec2 cell=Scene.Resolution/vec2(PlanetCloudLightGridSize());
    for(uint corner=0u;corner<4u;++corner)
    {
        vec2 offset=2.0*vec2(corner&1u,corner>>1u)-1.0;
        WorldRay neighbour=WorldFlatCameraRay(clamp(coord+offset*cell,vec2(0.5),Scene.Resolution-0.5));
        if(neighbour.Status!=1) continue;
        vec4 neighbourPhoton=PlanetCameraPhoton(index,normalize(-neighbour.Momentum.xyz));
        PlanetLocalRay neighbourRay=PlanetCameraRay(index,neighbourPhoton.xyz/abs(neighbourPhoton.w));
        vec4 neighbourGas=PlanetAtmosphereBoundSegment(planet,neighbourRay,1e30);
        if(neighbourGas.w==0.0) continue;
        float neighbourEnd=PlanetGasVisibleEnd(planet,neighbourRay,neighbourGas.xy)/neighbourRay.MetricLength;
        for(uint layer=0u;layer<4u;++layer)
        {
            if((layers&(1u<<layer))==0u) continue;
            PlanetRingSegments segments=PlanetCloudIntervals(planet,neighbourRay,
                PlanetClouds[4u*index+layer].Shape.xy,neighbourEnd);
            for(int side=0;side<segments.Count;++side)
            {
                vec2 interval=side==0 ? segments.Near : segments.Far;
                span.x=min(span.x,interval.x); span.y=max(span.y,interval.y);
            }
        }
    }
    if(!(span.y>span.x)) return;
    // Include a margin around the envelope for bilinear neighbour rays.
    span.x=max(0.0,span.x-step*2.0); span.y+=step*2.0;
    vec4 metadata=vec4(span,step,1.0);
    MaterialPixels[address]=floatBitsToUint(metadata);
    PlanetPrepareCloudRay(index,ray,-direction,span);
    float angular=32.0*tan(0.5*Scene.FovRadians)/Scene.Resolution.y/abs(photon.w);
    for(uint node=0u;node<CloudLightGridNodes;++node)
    {
        float distance=PlanetCloudLightGridDistance(metadata,float(node)/float(CloudLightGridNodes-1u));
        PlanetCloudIncidentCoefficients light=PlanetCloudIncidentCoefficientsAt(index,layers,ray,-direction,
            distance,angular*distance,1.0);
        uint at=address+1u+6u*node;
        MaterialPixels[at]=floatBitsToUint(vec4(light.Gas,light.HemisphericDifference.r));
        for(uint layer=0u;layer<4u;++layer)
            MaterialPixels[at+1u+layer]=floatBitsToUint(vec4(light.Clouds[layer],light.HemisphericDifference.b));
        MaterialPixels[at+5u]=floatBitsToUint(vec4(light.Diffuse,light.HemisphericDifference.g));
    }
}
