#version 450
#pragma shader_stage(vertex)
#define NPGS_VERTEX_SOURCE
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_footprint.glsl"
#include "WorldSky_data.glsl"
#include "WorldScene_disk.glsl"
layout(push_constant) uniform SkyFace { uint Face; };
layout(location = 0) flat out vec3 Flux;
layout(location = 1) flat out vec2 Center;

void main()
{
    CatalogStar star = SkySources[gl_InstanceIndex].Star;
    if (star.Motion != 0u && CatalogMotions[star.Motion].Kind == 1u)
    {
        // 该缓存位置仍相对天空锚点、以米计；仅物理尺度按公共表示转换后恢复。
        star.PositionRadius.w *= SkyAnchorHigh.w;
        star.Properties.z *= SkyAnchorHigh.w;
        star = CatalogRepresentCompact(star);
        star.PositionRadius.w /= SkyAnchorHigh.w;
        star.Properties.z /= SkyAnchorHigh.w;
    }
    vec3 position = star.PositionRadius.xyz;
    vec3 absolute = abs(position);
    uint face = absolute.x >= absolute.y && absolute.x >= absolute.z ? (position.x >= 0.0 ? 0u : 1u)
        : absolute.y >= absolute.z ? (position.y >= 0.0 ? 2u : 3u) : (position.z >= 0.0 ? 4u : 5u);
    gl_Position = vec4(2.0, 2.0, 0.0, 1.0);
    Flux = vec3(0.0);
    Center = vec2(0.0);
    if (face != Face || WorldCatalogOwner(star) == WorldSkyOwner() || int(star.Properties.x) == 5) return;
    vec2 uv;
    if (face == 0u) uv = vec2(-position.z, -position.y) / absolute.x;
    else if (face == 1u) uv = vec2(position.z, -position.y) / absolute.x;
    else if (face == 2u) uv = vec2(position.x, position.z) / absolute.y;
    else if (face == 3u) uv = vec2(position.x, -position.z) / absolute.y;
    else if (face == 4u) uv = vec2(position.x, -position.y) / absolute.z;
    else uv = vec2(-position.x, -position.y) / absolute.z;
    float scale = max(absolute.x, max(absolute.y, absolute.z));
    float distance = scale * length(position / scale);
    float radius = star.PositionRadius.w;
    vec3 emission = star.RadianceTemperature.rgb;
    if (WorldHasCompactSpacetime(int(star.Properties.x)))
    {
        if ((WorldCatalogContent(star) & 1) == 0 && int(star.Properties.x) != 3) return;
        radius = star.Properties.z * WorldCatalogCompactRadius(star);
        emission = WorldCatalogDiskRadiance(star, position / distance, 1.0);
    }
    float ratio = radius / distance;
    Flux = emission * (3.14159265359 * ratio * ratio);
    Center = (uv * 0.5 + 0.5) * 2048.0;
    const vec2 corners[6] = vec2[](vec2(-1,-1), vec2(1,-1), vec2(1,1), vec2(-1,-1), vec2(1,1), vec2(-1,1));
    vec2 pixel = Center + corners[gl_VertexIndex];
    gl_Position = vec4(pixel / 1024.0 - 1.0, 0.0, 1.0);
}
