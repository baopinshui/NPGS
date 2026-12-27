#version 450
#pragma shader_stage(vertex)
#include "WorldCatalog_buffers.glsl"
#include "WorldScene_parameters.glsl"
layout(push_constant) uniform DepthTile
{
    uvec2 TileOrigin;
    uint TileWidth;
    uint Sampling;
    uvec2 CoarseOrigin;
    uint CoarseWidth;
    uint Domain;
} Tile;
layout(location = 0) flat out uint CatalogIndex;
layout(location = 1) flat out uint DepthSampling;
void main()
{
    const vec2 corners[6] = vec2[6](vec2(0,0),vec2(1,0),vec2(0,1),vec2(0,1),vec2(1,0),vec2(1,1));
    CatalogIndex = CatalogWork[uint(gl_InstanceIndex) % CatalogDimensions.z].Indices[uint(gl_InstanceIndex) / CatalogDimensions.z];
    DepthSampling = Tile.Sampling;
    int kind = int(CatalogObjects[CatalogIndex].Properties.x);
    if (kind != 0 && kind != 3 && kind != 5)
    {
        gl_Position = vec4(2.0, 2.0, 0.0, 1.0);
        return;
    }
    vec4 bounds = CatalogWork[CatalogIndex].Bounds;
    vec2 pixel = mix(bounds.xy, bounds.zw, corners[gl_VertexIndex]);
    if (Tile.Sampling == 1u) pixel = 0.5 * pixel + 0.25;
    gl_Position = vec4(2.0 * pixel.x / Scene.Resolution.x - 1.0,
        1.0 - 2.0 * pixel.y / Scene.Resolution.y, 0.0, 1.0);
}
