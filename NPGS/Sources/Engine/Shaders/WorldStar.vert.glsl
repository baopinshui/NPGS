#version 450
#pragma shader_stage(vertex)
#define NPGS_VERTEX_SOURCE
#include "WorldCatalog_buffers.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_footprint.glsl"
#include "Common/Spheroid.h"
layout(push_constant) uniform StarTile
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
    CatalogIndex = CatalogWork[uint(gl_InstanceIndex) % CatalogDimensions.z].Indices[uint(gl_InstanceIndex) / CatalogDimensions.z];
    DepthSampling = Tile.Sampling;
    CatalogStar star = CatalogObjects[CatalogIndex];
    const int divisions = 32;
    const vec2 corners[6] = vec2[6](vec2(0,0), vec2(1,0), vec2(0,1),
        vec2(0,1), vec2(1,0), vec2(1,1));
    int cell = gl_VertexIndex / 6;
    int face = cell / (divisions * divisions);
    int corner = gl_VertexIndex % 6;
    if (face == 0 || face == 3 || face == 4)
        corner = corner / 3 * 3 + (corner % 3 == 1 ? 2 : corner % 3 == 2 ? 1 : 0);
    vec2 uv = (vec2(cell % divisions, (cell / divisions) % divisions)
        + corners[corner]) * (2.0 / float(divisions)) - 1.0;
    vec3 vertex = face < 2 ? vec3(face == 0 ? -1.0 : 1.0, uv)
        : face < 4 ? vec3(uv.x, face == 2 ? -1.0 : 1.0, uv.y)
        : vec3(uv, face == 4 ? -1.0 : 1.0);

    // 真正的世界球面顶点；相机标架完成方向像差，颜色使用相同网格的深度预通道。
    vec3 surface = normalize(vertex);
    if (int(star.Properties.x) == 0) surface = SpheroidInverse(surface, star.SpinAxis);
    vec3 relative = star.PositionRadius.xyz + surface * star.PositionRadius.w;
    float distance = WorldLength(relative);
    vec3 camera = WorldCameraVector(vec4(relative, -distance));
    float tangent = tan(0.5 * Scene.FovRadians);
    float w = -camera.z;
    gl_Position = vec4(camera.xy / vec2(tangent * Scene.Resolution.x / Scene.Resolution.y, tangent),
        WorldDepthEncode(distance) * w, w);
    if (Tile.Sampling == 1u)
        gl_Position.xy = 0.5 * gl_Position.xy + vec2(-0.5, 0.5) * w
            + vec2(0.5, -0.5) * w / Scene.Resolution;
}
