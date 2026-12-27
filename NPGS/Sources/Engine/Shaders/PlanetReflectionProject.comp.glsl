#version 450
#pragma shader_stage(compute)
#define NPGS_VERTEX_SOURCE
#define NPGS_CATALOG_VERTEX_SOURCE
#include "WorldCatalog_buffers.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_footprint.glsl"
#include "WorldSky_data.glsl"
#include "Materials/PlanetLighting.glsl"
#include "Materials/PlanetReflectionProjection.glsl"
#include "Materials/PlanetReflectionQueue.glsl"
layout(local_size_x = 64) in;
layout(push_constant) uniform ReflectionProjectionArgs { uint CatalogIndex; uint SourceCount; } Projection;
void main()
{
    uint source = gl_GlobalInvocationID.x;
    if (source >= Projection.SourceCount) return;
    vec4 bounds = PlanetReflectionBounds(source, Projection.CatalogIndex);
    if (any(lessThanEqual(bounds.zw, bounds.xy))) return;
    vec3 high,low;
    WorldSkyRootPosition(source,high,low);
    uint slot = atomicAdd(ReflectionDraw.y, 1u);
    ReflectionWork[4u * slot + 2u]=floatBitsToUint(vec4(high,0.0));
    ReflectionWork[4u * slot + 3u]=floatBitsToUint(vec4(low,0.0));
    ReflectionWork[4u * slot] = floatBitsToUint(bounds);
    ReflectionWork[4u * slot + 1u] = uvec4(source, 0, 0, 0);
}
