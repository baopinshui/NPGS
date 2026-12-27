#version 450
#pragma shader_stage(compute)
#define NPGS_CLOUD_SHADOW_STATE_WRITE
float WorldLength(vec3 value) { return length(value); }
#include "Materials/PlanetLighting.glsl"
#include "Materials/PlanetCloudDensity.glsl"
#include "Materials/PlanetCloudShadowStorage.glsl"
layout(local_size_x=64) in;
layout(push_constant) uniform CloudShadowPrepareArgs { uint Count; } ShadowArgs;

void main()
{
    uint map=gl_GlobalInvocationID.x;
    if(map>=ShadowArgs.Count) return;
    PlanetCloudShadowRequest request=CloudShadowRequests[map];
    PlanetCloudShadowState previous=CloudShadowStates[map];
    CloudShadowStates[map].Dispatch=uvec4(0,1,1,request.Storage.w);
    uint index=request.Identity.x,width=request.Storage.y;
    uint base=PlanetAnalyticBase(index);
    uint count=floatBitsToUint(PlanetLightValues[base].x);
    if(width==0u || request.Identity.z>=count)
    {
        CloudShadowStates[map].Identity.w=0u;
        return;
    }
    uint at=base+1u+4u*request.Identity.z;
    vec2 geometry=PlanetLightValues[at+3u].xy;
    PlanetData planet=Planets[index].Surface;
    vec4 direction=PlanetLightValues[at];
    vec4 cloud=PlanetFrames[index].CloudRotation;
    vec4 surface=PlanetFrames[index].SurfaceRotation;
    vec4 rotation=vec4(cloud.xy+cloud.zw,surface.xy+surface.zw);
    uvec4 identity=uvec4(index,request.Identity.w,request.Storage.z,width);
    // Pure light-colour/intensity changes do not enter this dependency key.
    // The sum bounds displacement from direction and surface rotation changes.
    float turn=length(rotation.xy-previous.Rotation.xy)+length(rotation.zw-previous.Rotation.zw);
    float scale=max(length(direction.xyz),1.0);
    float displacement=length(direction.xyz-previous.Direction.xyz)/scale+turn
        +abs(direction.w-previous.Direction.w)/scale;
    bool rebuild=any(notEqual(identity,previous.Identity)) || previous.Dispatch.w!=request.Storage.w
        || displacement>0.25/float(max(width,request.Storage.w));
    if(!rebuild) return;
    CloudShadowStates[map].Direction=direction;
    CloudShadowStates[map].Rotation=rotation;
    CloudShadowStates[map].Identity=identity;
    CloudShadowStates[map].Dispatch=uvec4((6u*width*width*37u+63u)/64u,1,1,request.Storage.w);
}
