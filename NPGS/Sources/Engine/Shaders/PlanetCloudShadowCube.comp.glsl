#version 450
#pragma shader_stage(compute)
float WorldLength(vec3 value) { return length(value); }
#include "Materials/PlanetLighting.glsl"
#include "Materials/PlanetCloudShadowCube.glsl"
#include "Materials/PlanetCloudShadowStorage.glsl"
layout(local_size_x=64) in;
layout(push_constant) uniform CloudShadowArgs { uint Map; } ShadowArgs;
layout(rgba32f,set=0,binding=69) uniform writeonly image3D PlanetCloudShadowImage;

void main()
{
    uint addressIndex=gl_GlobalInvocationID.x;
    uint plane=CloudShadowFace*CloudShadowFace;
    if(addressIndex>=6u*plane*CloudShadowHeights) return;
    uint node=addressIndex/(6u*plane),face=(addressIndex/plane)%6u;
    uvec2 pixel=uvec2(addressIndex%CloudShadowFace,(addressIndex/CloudShadowFace)%CloudShadowFace);
    PlanetCloudShadowRequest request=CloudShadowRequests[ShadowArgs.Map];
    uint index=request.Identity.x,source=request.Identity.z;
    if(node>0u && !(PlanetClouds[4u*index+(node-1u)/9u].Shape.z>0.0)) return;
    PlanetData planet=Planets[index].Surface;
    // Adjacent faces share boundary directions; a private gutter alone does
    // not make independently interpolated, optically thick shadows continuous.
    vec3 radial=PlanetCubeDirection(face,
        (2.0*vec2(pixel)-float(CloudShadowSide+1u))/float(CloudShadowSide-1u));
    float altitude=PlanetCloudShadowHeight(index,node);
    vec3 position=planet.Shape.x*PlanetPhysicalPosition(planet,radial*(1.0+altitude/planet.Shape.x));
    vec4 light=PlanetLightValues[PlanetAnalyticBase(index)+1u+4u*source];
    vec3 delta=light.xyz-position/planet.Shape.x;
    float distance=length(delta);
    vec3 incoming=delta/distance;
    float radius=asin(min(1.0,light.w/distance));
    vec3 transmission=vec3(0.0);
    // Four positive disk samples retain soft shadows in transmission space.
    // Point sources need only the central direction.
    uint samples=radius>0.001 ? 4u : 1u;
    mat3 basis=PlanetFieldBasis(incoming);
    for(uint sampleIndex=0u;sampleIndex<samples;++sampleIndex)
    {
        float angle=6.28318530718*(float(sampleIndex)+0.125)/float(samples);
        vec3 direction=samples==1u ? incoming : normalize(incoming
            +tan(0.70710678118*radius)*(cos(angle)*basis[0]+sin(angle)*basis[1]));
        transmission+=PlanetCloudTransmission(index,position,direction,
            (planet.Shape.x+altitude)/float(CloudShadowSide))/float(samples);
    }
    ivec3 size=imageSize(PlanetCloudShadowImage);
    uint columns=uint(size.x)/(3u*CloudShadowFace);
    ivec3 address=ivec3(PlanetShadowTile(request.Storage.z,columns,face)+pixel,
        source*CloudShadowHeights+node);
    imageStore(PlanetCloudShadowImage,address,vec4(transmission,1.0));
}
