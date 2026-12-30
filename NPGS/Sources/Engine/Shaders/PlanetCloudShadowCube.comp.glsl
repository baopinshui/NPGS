#version 450
#pragma shader_stage(compute)
#extension GL_KHR_shader_subgroup_basic : require
#extension GL_KHR_shader_subgroup_arithmetic : require
#extension GL_KHR_shader_subgroup_ballot : require
float WorldLength(vec3 value) { return length(value); }
#include "Materials/PlanetLighting.glsl"
#include "Materials/PlanetCloudShadowCube.glsl"
#include "Materials/PlanetCloudShadowStorage.glsl"
layout(local_size_x=64) in;
layout(push_constant) uniform CloudShadowArgs { uint Map; } ShadowArgs;
layout(rgba32f,set=0,binding=69) uniform writeonly image3D PlanetCloudShadowImage;

#include "Materials/PlanetDeepShadow.glsl"

// One workgroup integrates a whole parallel light ray. Subgroups need
// not be 32-wide, and the scan order is independent of the assignment of
// gl_LocalInvocationIndex to hardware lanes.
shared uint DeepCount[64];
shared vec4 DeepOptical[64];

void PlanetBuildDeepColumn(uint map,uvec2 pixel,uint tile)
{
    uvec4 live=subgroupBallot(true);
    if(subgroupElect()) DeepCount[gl_SubgroupID]=subgroupBallotBitCount(live);
    barrier();
    uint node=subgroupBallotExclusiveBitCount(live);
    for(uint i=0u;i<gl_SubgroupID;++i) node+=DeepCount[i];

    PlanetCloudShadowState owner=CloudShadowStates[map];
    PlanetDeepFrame frame=PlanetReadDeepFrame(map);
    uint index=owner.Identity.x;
    PlanetData planet=Planets[index].Surface;
    uvec2 tiles=PlanetDeepTiles(owner.Dispatch.w);
    uvec2 pageUV=uvec2(tile%tiles.x,tile/tiles.x);
    vec2 extent=PlanetDeepLattice(tiles);
    vec2 q=2.0*vec2(pixel+pageUV*(PlanetDeepSize-1u))/extent-1.0;
    vec3 pitch=PlanetDeepPitch(frame,q,extent);
    vec2 st=q*((1.0-PlanetDeepBend)/(1.0-PlanetDeepBend*abs(q)));
    const uint forwardNodes=PlanetDeepShoulder;
    vec3 offset=vec3(st*frame.HalfSize.xy,(float(node)+0.5-float(forwardNodes))*pitch.z-frame.HalfSize.z);
    float radius=planet.Shape.x+frame.Height;
    vec3 transverse=frame.Across*offset.x+frame.Rise*offset.y;
    float step=pitch.z;
    vec2 gap=vec2(0.0);
    // Average over a subcell along the light as well as its transverse footprint.
    float footprint=max(0.30*min(pitch.x,pitch.y),0.80/8.0*step);

    // A shallow beam can enter the grid inside the deck. The first
    // eight lanes cover its remaining spherical shell towards the star.
    if(node<forwardNodes)
    {
        vec3 front=transverse+frame.Toward*frame.HalfSize.z;
        float d=2.0*dot(frame.Radial,front)+dot(front,front)/radius;
        PlanetLocalRay ray;
        ray.Altitude=frame.Height+d/(sqrt(1.0+d/radius)+1.0);
        ray.Radial=normalize(frame.Radial+front/radius);
        ray.Mu=dot(ray.Radial,frame.Toward);
        ray.MetricLength=1.0;
        uint parent=CloudShadowStates[map+1u].Identity.w;
        uint child=CloudShadowStates[map+1u].Dispatch.w;
        vec2 shell=PlanetClouds[4u*index+parent].Shape.xy;
        if(child<4u) shell.y=max(shell.y,PlanetClouds[4u*index+child].Shape.y);
        PlanetRingSegments outer=PlanetCloudIntervals(planet,ray,shell,1e30);
        float first=outer.Near.y-outer.Near.x;
        float limit=first+outer.Far.y-outer.Far.x;
        step=limit/float(forwardNodes);
        float sampleDistance=(float(forwardNodes-node)-0.5)*step;
        float along=sampleDistance<first ? sampleDistance+outer.Near.x
            : sampleDistance-first+outer.Far.x;
        offset.z=-frame.HalfSize.z-along;
        if(outer.Count==2) gap=vec2(sampleDistance-first,outer.Far.x-outer.Near.y);
        footprint=max(footprint,0.35*step);
    }
    vec4 slab=vec4(0.0),frontHalf=vec4(0.0);
    [[dont_unroll]] for(uint part=0u;part<4u;++part)
    {
        float dz=((float(part)+0.5)/4.0-0.5)*step;
        float z=offset.z+dz;
        // Each subcell crosses the clear interval at its own distance.
        if(gap.y>0.0) z+=(float(gap.x>=0.0)-float(gap.x>=dz))*gap.y;
        vec3 delta=transverse-frame.Toward*z;
        float diff=2.0*dot(frame.Radial,delta)+dot(delta,delta)/radius;
        float altitude=frame.Height+diff/(sqrt(1.0+diff/radius)+1.0);
        vec3 radial=normalize(frame.Radial+delta/radius);
        vec4 amount=step>0.0 ? PlanetCloudDensities(index,radial,altitude,footprint,15u,true) : vec4(0.0);
        vec3 depth=vec3(0.0);
        for(uint layer=0u;layer<4u;++layer)
            if(amount[layer]>0.0) depth+=amount[layer]*PlanetClouds[4u*index+layer].Extinction.rgb;
        depth*=step*(frame.InverseMetric/4.0);
        slab+=vec4(depth,depth.y*z);
        if(part==1u) frontHalf=slab;
    }
    vec4 prefix=subgroupExclusiveAdd(slab);
    vec4 total=subgroupAdd(slab);
    if(subgroupElect()) DeepOptical[gl_SubgroupID]=total;
    barrier();
    for(uint i=0u;i<gl_SubgroupID;++i) prefix+=DeepOptical[i];
    prefix+=frontHalf;
    prefix.w=max(0.0,prefix.y*offset.z-prefix.w);
    uint columns=uint(imageSize(PlanetCloudShadowImage).x)/PlanetDeepSize.x;
    uint page=node/16u;
    uint layer=node%16u;
    uint plane=PlanetDeepPage(owner.Dispatch.w+(tile<<PlanetDeepRankShift),page)+layer;
    ivec3 address=ivec3(PlanetShadowTile(owner.Identity.z,columns,0u)+pixel,plane);
    vec4 texel=prefix;
    imageStore(PlanetCloudShadowImage,address,texel);
    if(layer==0u && page>0u)
        imageStore(PlanetCloudShadowImage,address-ivec3(0,0,21),texel);
    if(layer==15u && page<3u)
        imageStore(PlanetCloudShadowImage,address+ivec3(0,0,21),texel);
}

void main()
{
    uint addressIndex=gl_GlobalInvocationID.x;
    if((CloudShadowStates[ShadowArgs.Map].Dispatch.w&PlanetDeepRefresh)!=0u)
    {
        uint count=PlanetDeepColumns<<(CloudShadowStates[ShadowArgs.Map].Dispatch.w>>PlanetDeepScaleShift);
        if(gl_WorkGroupID.x<count)
        {
            uint column=gl_WorkGroupID.x%PlanetDeepColumns;
            PlanetBuildDeepColumn(ShadowArgs.Map,uvec2(column%PlanetDeepSize.x,column/PlanetDeepSize.x),
                gl_WorkGroupID.x/PlanetDeepColumns);
            return;
        }
        addressIndex-=64u*count;
    }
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
        2.0*vec2(pixel)-float(CloudShadowSide+1u),float(CloudShadowSide-1u));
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
    // The four stellar-disk directions are nearly coincident inside a
    // shallow cloud. Cover the receiver footprint as well. Offsets have
    // the same second moment as a square of side R/CloudShadowSide.
    float footprint=(planet.Shape.x+altitude)/float(CloudShadowSide);
    bool distributed=planet.Shape.w>0.0 && samples==4u;
    mat3 terrain=PlanetFieldBasis(radial);
    for(uint sampleIndex=0u;sampleIndex<samples;++sampleIndex)
    {
        float angle=6.28318530718*(float(sampleIndex)+0.125)/float(samples);
        vec2 tap=vec2(cos(angle),sin(angle));
        vec3 origin=position;
        vec3 center=incoming;
        if(distributed)
        {
            vec3 tangent=tap.x*terrain[1]-tap.y*terrain[0];
            vec3 column=normalize(radial+(0.40824829046/float(CloudShadowSide))*tangent);
            origin=planet.Shape.x*PlanetPhysicalPosition(planet,column*(1.0+altitude/planet.Shape.x));
            center=normalize(light.xyz-origin/planet.Shape.x);
        }
        vec3 direction=samples==1u ? incoming : normalize(center
            +tan(0.70710678118*radius)*(tap.x*basis[0]+tap.y*basis[1]));
        transmission+=PlanetCloudTransmission(index,origin,direction,footprint)/float(samples);
    }
    ivec3 size=imageSize(PlanetCloudShadowImage);
    uint columns=uint(size.x)/(3u*CloudShadowFace);
    ivec3 address=ivec3(PlanetShadowTile(request.Storage.z,columns,face)+pixel,
        source*CloudShadowHeights+node);
    imageStore(PlanetCloudShadowImage,address,vec4(transmission,1.0));
}
