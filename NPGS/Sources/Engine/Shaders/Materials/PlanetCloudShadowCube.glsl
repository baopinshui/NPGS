#ifndef NPGS_PLANET_CLOUD_SHADOW_CUBE
#define NPGS_PLANET_CLOUD_SHADOW_CUBE
#include "PlanetCloudDensity.glsl"
#include "PlanetCloudShadowLayout.h"
const uint CloudShadowSide=32u;
const uint CloudShadowFace=CloudShadowSide+2u;
const uint CloudShadowHeights=37u;
layout(set=0,binding=68) uniform sampler3D PlanetCloudShadowTexture;

float PlanetCloudShadowHeight(uint index,uint node)
{
    if(node>0u)
    {
        PlanetCloudLayer cloud=PlanetClouds[4u*index+(node-1u)/9u];
        return mix(cloud.Shape.x,cloud.Shape.y,float((node-1u)%9u)/8.0);
    }
    PlanetData planet=Planets[index].Surface;
    float bottom=1e30;
    for(uint layer=0u;layer<4u;++layer)
        if(PlanetClouds[4u*index+layer].Shape.z>0.0)
            bottom=min(bottom,PlanetClouds[4u*index+layer].Shape.x);
    return planet.Shape.w>0.0 ? min(bottom,PlanetOpaqueHeight(planet)) : bottom;
}

uvec2 PlanetShadowTile(uint slot,uint columns,uint face)
{
    return CloudShadowFace*(uvec2(3u*(slot%columns),2u*(slot/columns))
        +uvec2(face%3u,face/3u));
}

vec3 PlanetCloudShadowNode(uint index,uint source,uint slot,vec3 radial,uint node)
{
    ivec3 size=textureSize(PlanetCloudShadowTexture,0);
    uint columns=uint(size.x)/(3u*CloudShadowFace);
    vec3 cube=PlanetCubeCoordinate(radial);
    vec2 p=vec2(PlanetShadowTile(slot,columns,uint(cube.z)))+1.5+cube.xy*float(CloudShadowSide-1u);
    return textureLod(PlanetCloudShadowTexture,
        vec3(p,float(source*CloudShadowHeights+node)+0.5)/vec3(size),0.0).rgb;
}

vec3 PlanetCloudCubeTransmission(uint index,uint source,uint slot,vec3 radial,float altitude)
{
    float low=PlanetCloudShadowHeight(index,0u),high=1e30;
    uint lower=0u,upper=0u;
    if(altitude<=low) return PlanetCloudShadowNode(index,source,slot,radial,0u);
    for(uint layer=0u;layer<4u;++layer)
    {
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        if(!(cloud.Shape.z>0.0)) continue;
        float coordinate=clamp((altitude-cloud.Shape.x)/(cloud.Shape.y-cloud.Shape.x),0.0,1.0)*8.0;
        uint cell=min(uint(coordinate),7u);
        float a=mix(cloud.Shape.x,cloud.Shape.y,float(cell)/8.0);
        float b=mix(cloud.Shape.x,cloud.Shape.y,float(cell+1u)/8.0);
        if(a<=altitude && a>=low) { low=a; lower=1u+9u*layer+cell; }
        if(b>=altitude && b<high) { high=b; upper=2u+9u*layer+cell; }
        if(cloud.Shape.x>altitude && cloud.Shape.x<high)
        { high=cloud.Shape.x; upper=1u+9u*layer; }
        if(cloud.Shape.y<altitude && cloud.Shape.y>low)
        { low=cloud.Shape.y; lower=9u+9u*layer; }
    }
    vec3 a=PlanetCloudShadowNode(index,source,slot,radial,lower);
    // Adjacent layers can contribute the same physical height as both ends.
    // At that node the lower sample is already the interpolated value.
    if(altitude==low || high==1e30) return a;
    vec3 b=PlanetCloudShadowNode(index,source,slot,radial,upper);
    return mix(a,b,(altitude-low)/(high-low));
}
#endif
