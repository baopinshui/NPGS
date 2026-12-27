#version 450
#pragma shader_stage(compute)
#define NPGS_CLOUD_SHADOW_WRITE
float WorldLength(vec3 value) { return length(value); }
#include "Materials/PlanetLighting.glsl"
#include "Materials/PlanetCloudDensity.glsl"
#include "Materials/PlanetCloudShadowStorage.glsl"
layout(local_size_x=16,local_size_y=4) in;
layout(push_constant) uniform CloudShadowArgs { uint Map; } ShadowArgs;
shared vec2 ShadowMass[64];

void main()
{
    PlanetCloudShadowRequest request=CloudShadowRequests[ShadowArgs.Map];
    PlanetCloudShadowState state=CloudShadowStates[ShadowArgs.Map];
    uint node=gl_LocalInvocationID.x,line=gl_WorkGroupID.x*4u+gl_LocalInvocationID.y;
    uint lane=gl_LocalInvocationIndex,width=state.Identity.w;
    uint index=request.Identity.x,layer=request.Identity.y;
    PlanetData planet=Planets[index].Surface;
    PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
    vec2 heights=vec2(1e30,-1e30);
    for(uint other=0u;other<4u;++other)
        if(PlanetClouds[4u*index+other].Shape.z>0.0)
        {
            heights.x=min(heights.x,PlanetClouds[4u*index+other].Shape.x);
            heights.y=max(heights.y,PlanetClouds[4u*index+other].Shape.y);
        }
    uint rows=request.Storage.w;
    vec2 geometry=PlanetShadowImpact(planet.Shape.x,heights,float(line/width),int(rows));
    float phi=6.283185307179586*float(line%width)/float(width);
    mat3 basis=PlanetFieldBasis(state.Direction.xyz);
    vec3 transverse=geometry.y*(cos(phi)*basis[0]+sin(phi)*basis[1]);
    float impact=geometry.x;
    vec3 column=PlanetCloudColumnGeometry(planet.Shape.x,impact,cloud.Shape.x,cloud.Shape.y);
    const vec4 nodes=vec4(0.06943184420297371,0.33000947820757187,0.6699905217924281,0.9305681557970262);
    const vec4 weights=vec4(0.17392742256872693,0.32607257743127307,0.32607257743127307,0.17392742256872693);
    vec2 mass=vec2(0),density=vec2(0);
    if(column.y>0.0)
    {
        for(uint sampleIndex=0u;sampleIndex<4u;++sampleIndex)
        {
            float u=(float(node)+nodes[sampleIndex])/float(PlanetShadowCells);
            float altitude=column.z+PlanetCloudColumnHeightOffset(planet.Shape.x,column,u);
            float z=column.x+u*column.y;
            for(uint side=0u;side<2u;++side)
            {
                vec3 radial=normalize(transverse+(side==0u ? z : -z)*state.Direction.xyz);
                mass[side]+=weights[sampleIndex]*PlanetCloudDensity(index,layer,radial,altitude,0.0)/float(PlanetShadowCells);
            }
        }
        float u=float(node)/float(PlanetShadowCells);
        float altitude=column.z+PlanetCloudColumnHeightOffset(planet.Shape.x,column,u);
        float z=column.x+u*column.y;
        for(uint side=0u;side<2u;++side)
        {
            vec3 radial=normalize(transverse+(side==0u ? z : -z)*state.Direction.xyz);
            density[side]=PlanetCloudDensity(index,layer,radial,altitude,0.0);
        }
    }
    ShadowMass[lane]=mass;
    barrier();
    // Near tail / far prefix, inclusive at the cell level.
    for(uint offset=1u;offset<PlanetShadowCells;offset*=2u)
    {
        vec2 value=ShadowMass[lane];
        if(node+offset<PlanetShadowCells) value.x+=ShadowMass[lane+offset].x;
        if(node>=offset) value.y+=ShadowMass[lane-offset].y;
        barrier();
        ShadowMass[lane]=value;
        barrier();
    }
    float farPrefix=node>0u ? ShadowMass[lane-1u].y : 0.0;
    uint address=request.Storage.x+line*PlanetShadowNodes+node;
    CloudShadowSamples[address]=uvec2(packHalf2x16(vec2(ShadowMass[lane].x,density.x)),
        packHalf2x16(vec2(farPrefix,density.y)));
    if(node==PlanetShadowCells-1u)
        CloudShadowSamples[address+1u]=uvec2(packHalf2x16(vec2(0)),
            packHalf2x16(vec2(ShadowMass[lane].y,0)));
}
