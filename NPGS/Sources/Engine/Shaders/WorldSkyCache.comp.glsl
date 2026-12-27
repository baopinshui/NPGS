#version 450
#pragma shader_stage(compute)
#include "WorldSky_nodes.glsl"
#include "WorldSky_cache.glsl"

layout(local_size_x = 128) in;
layout(push_constant) uniform SkyUpdate
{
    uint FirstNode;
    uint NodeCount;
};

void main()
{
    uint offset = gl_GlobalInvocationID.x;
    if (offset >= NodeCount) return;
    uint node = FirstNode + offset;
    uvec4 links = SkyNodes[node].Links;
    // Grid-root chains stay in SkyNodes. Traversal needs both children in
    // the same load as the parent bounds; the left child is always node+1.
    if(links.y==0xffffffffu && links.x>node+1u) links.z=SkyNodes[node+1u].Links.x;
    links.w = floatBitsToUint(SkyNodes[node].First[0].w);
    SkyLight[node] = WorldSkyBounds(SkyNodes[node].Cone, SkyNodes[node].Flux,
        SkyNodes[node].Distance, links);
}
