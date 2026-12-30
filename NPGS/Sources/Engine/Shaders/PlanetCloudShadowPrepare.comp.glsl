#version 450
#pragma shader_stage(compute)
#define NPGS_CLOUD_SHADOW_STATE_WRITE
float WorldLength(vec3 value) { return length(value); }
#include "Materials/PlanetLighting.glsl"
#include "Materials/PlanetCloudDensity.glsl"
#include "Materials/PlanetCloudShadowStorage.glsl"
layout(local_size_x=64) in;
layout(push_constant) uniform CloudShadowPrepareArgs { uint Count; } ShadowArgs;

#include "Materials/PlanetDeepShadow.glsl"

// Only a nearby liquid column benefits from a resolved solar projection.
// A near star whose parallax exceeds one projected texel keeps its exact
// position-dependent shadow rays. The global chart remains available.
uint PlanetPrepareDeepFrame(uint map,uint index,uint source,uint count,vec4 light,
    vec4 rotation,uvec4 identity,uint oldFlags)
{
    if((ShadowArgs.Count&0x80000000u)!=0u) return 0u;
    PlanetData planet=Planets[index].Surface;
    if(!(planet.Shape.w>0.0) || !PlanetWeatherQuadrants(index)) return 0u;
    uint families=PlanetCloudFamilies(index,15u);
    if(bitCount(families&15u)!=1) return 0u;
    uint parent=uint(findLSB(families&15u));
    PlanetCloudLayer liquid=PlanetClouds[4u*index+parent];
    if(liquid.State.w!=0u || !(liquid.Shape.z>0.0)) return 0u;
    uint child=bitfieldExtract(families,int(4u+3u*parent),3)-1u;
    float top=child<4u ? PlanetClouds[4u*index+child].Shape.y : liquid.Shape.y;
    float floorHeight=min(PlanetOpaqueHeight(planet),liquid.Shape.x);
    float thickness=top-floorHeight;
    if(!(thickness>0.0)) return 0u;
    PlanetLocalRay camera=PlanetCameraRay(index,vec3(1,0,0));
    float elevation=max(0.0,camera.Altitude-top);
    if(elevation>20.0*thickness || camera.Altitude<floorHeight-thickness) return 0u;
    float height=0.5*(top+floorHeight);
    vec3 point=PlanetPhysicalPosition(planet,camera.Radial*(1.0+height/planet.Shape.x));
    vec3 delta=light.xyz-point;
    float range=length(delta);
    if(!(range>light.w)) return 0u;
    vec3 toward=PlanetDensityPosition(planet,delta/range);
    float inverseMetric=1.0/length(toward);
    toward*=inverseMetric;
    float mu=dot(toward,camera.Radial);
    float sine=min(1.0,light.w/range);
    float reach=2.35*thickness+0.75*elevation;
    if(reach>0.12*planet.Shape.x || reach>0.0018*range*planet.Shape.x || mu < -0.12-sine) return 0u;
    vec3 across=cross(camera.Radial,toward);
    float side=length(across);
    across=side>0.0001 ? across/side : PlanetFieldBasis(toward)[0];
    vec3 rise=cross(toward,across);
    float depth=0.62*thickness+reach*reach/(2.0*planet.Shape.x);
    vec3 halfSize=vec3(reach,side*depth+abs(mu)*reach,abs(mu)*depth+side*reach);
    // Selection in PlanetLighting is in angular order, not intensity order.
    // Only occupancy of atlas pages depends on this rank. Every emitter
    // retains the global map, disk geometry and physical contribution.
    uint used=0u;
    for(uint i=0u;i<4u;++i)
        if(PlanetClouds[4u*index+i].Shape.z>0.0) used|=1u<<i;
    int freePair=findLSB(~(used|(used>>1u))&7u);
    if(freePair<0) return 0u;
    uint start=2u+9u*uint(freePair);
    uint base=PlanetAnalyticBase(index);
    vec3 flux=PlanetLightValues[base+2u+4u*source].rgb;
    float score=max(flux.x,max(flux.y,flux.z));
    // Three order statistics determine how many full tiles fit per light.
    vec3 leaders=vec3(0.0);
    uint rank=0u;
    for(uint other=0u;other<count;++other)
    {
        vec3 energy=PlanetLightValues[base+2u+4u*other].rgb;
        float power=max(energy.x,max(energy.y,energy.z));
        leaders.z=max(leaders.z,min(leaders.y,power));
        leaders.y=max(leaders.y,min(leaders.x,power));
        leaders.x=max(leaders.x,power);
        if(power>score || (power==score && other<source)) ++rank;
    }
    float threshold=0.0001*leaders.x;
    if(rank>=4u || !(score>threshold)) return 0u;
    uint scale=uint(leaders.y<=threshold)+uint(leaders.z<=threshold);
    uint resident=PlanetDeepActive|((rank<<scale)<<PlanetDeepRankShift)
        |(start<<20u)|(scale<<PlanetDeepScaleShift);
    PlanetCloudShadowState old=CloudShadowStates[map+2u];
    if((oldFlags&~(0xffffu|PlanetDeepRefresh))==resident && all(equal(old.Identity,identity)))
    {
        PlanetDeepFrame previous=PlanetReadDeepFrame(map);
        vec3 pitch=PlanetDeepPitch(previous,vec2(0.0),PlanetDeepLattice(PlanetDeepTiles(resident)));
        float pixel=0.5*min(pitch.x,pitch.y);
        float displacement=planet.Shape.x*(length(camera.Radial-previous.Radial)
            +length(rotation.xy-old.Rotation.xy)+length(rotation.zw-old.Rotation.zw))
            +length(halfSize-previous.HalfSize)
            +reach*(length(toward-previous.Toward)+abs(sine-previous.Disc));
        if(displacement<0.5*pixel) return resident;
    }
    CloudShadowStates[map+1u]=PlanetCloudShadowState(vec4(camera.Radial,height),
        vec4(toward,inverseMetric),uvec4(floatBitsToUint(across),parent),
        uvec4(floatBitsToUint(rise),child));
    CloudShadowStates[map+2u]=PlanetCloudShadowState(vec4(halfSize,sine),rotation,identity,uvec4(0u));
    return resident|PlanetDeepRefresh;
}

void main()
{
    uint map=gl_GlobalInvocationID.x;
    if(map>=(ShadowArgs.Count&0x7fffffffu)) return;
    PlanetCloudShadowRequest request=CloudShadowRequests[map];
    if(request.Identity.y!=0u) return;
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
    uint flags=PlanetPrepareDeepFrame(map,index,request.Identity.z,count,direction,rotation,identity,previous.Dispatch.w);
    uint extra=(flags&PlanetDeepRefresh)!=0u ? PlanetDeepColumns<<(flags>>PlanetDeepScaleShift) : 0u;
    CloudShadowStates[map].Dispatch=uvec4(extra,1u,1u,request.Storage.w|flags);
    bool rebuild=any(notEqual(identity,previous.Identity)) || (previous.Dispatch.w&0xffffu)!=request.Storage.w
        || displacement>0.25/float(max(width,request.Storage.w));
    // The global chart changes its footprint when the disk switches
    // between one and four samples. Compare the mode over the entire shell.
    if(!rebuild && any(notEqual(direction,previous.Direction)))
    {
        float highest=0.0;
        for(uint i=0u;i<4u;++i)
        {
            vec3 shape=PlanetClouds[4u*index+i].Shape.xyz;
            if(shape.z>0.0) highest=max(highest,shape.y);
        }
        float extent=max(1.0,planet.Shape.y)*(1.0+highest/planet.Shape.x);
        float cutoff=sin(0.001);
        float before=previous.Direction.w-cutoff*length(previous.Direction.xyz);
        float after=direction.w-cutoff*length(direction.xyz);
        rebuild=max(before,after)>-cutoff*extent && min(before,after)<=cutoff*extent;
    }
    if(!rebuild) return;
    CloudShadowStates[map].Direction=direction;
    CloudShadowStates[map].Rotation=rotation;
    CloudShadowStates[map].Identity=identity;
    CloudShadowStates[map].Dispatch.x+=((6u*width*width*37u+63u)/64u);
}
