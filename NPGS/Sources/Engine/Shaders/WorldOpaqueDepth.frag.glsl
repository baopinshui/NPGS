#version 450
#pragma shader_stage(fragment)
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_camera.glsl"
#include "WorldCatalog_buffers.glsl"
#include "Common/Spheroid.h"
#include "Materials/PlanetFrame.glsl"
layout(location = 0) flat in uint CatalogIndex;
layout(location = 1) flat in uint DepthSampling;
layout(location = 0) out vec4 FragColor;
void main()
{
    CatalogStar star = CatalogObjects[CatalogIndex];
    int kind = int(star.Properties.x);
    // 只有解析不透明表面可以写遮挡深度，体积外焰和未分辨点源不作遮挡物。
    if (kind != 0 && kind != 3 && kind != 5) discard;
    if (kind == 5 && star.SurfaceIndex == 0u) discard;
    vec3 relative = star.PositionRadius.xyz;
    float radius = star.PositionRadius.w;
    bool coarse = DepthSampling == 1u;
    vec2 pixel = coarse ? 2.0 * floor(gl_FragCoord.xy) + 0.5 : gl_FragCoord.xy;
    float farthest = 0.0;
    // 一个粗点最多支持相邻 3x3 完整像素；全部被同一表面挡住才剔除该粗点。
    for (int sampleIndex = 0; sampleIndex < (coarse ? 9 : 1); ++sampleIndex)
    {
        vec2 offset = coarse ? vec2(sampleIndex % 3 - 1, sampleIndex / 3 - 1) : vec2(0.0);
        WorldRay ray = WorldFlatCameraRay(pixel + offset);
        if (ray.Status != 1) discard;
        vec3 direction = normalize(-ray.Momentum.xyz);
        if (kind == 5)
        {
            uint planetIndex = star.SurfaceIndex - 1u;
            vec4 photon = PlanetCameraPhoton(planetIndex, direction);
            float localEnergy = abs(photon.w);
            PlanetLocalRay local = PlanetCameraRay(planetIndex, photon.xyz / localEnergy);
            float entry = PlanetSurfaceDistance(planetIndex, local, localEnergy);
            if (entry < 0.0) discard;
            farthest = max(farthest, entry);
            continue;
        }
        float along = dot(relative, direction);
        vec3 impact = cross(direction, cross(relative, direction));
        float impactRadius = length(impact);
        if (impactRadius > radius || (along <= 0.0 && WorldLength(relative) > radius)) discard;
        float halfChord = sqrt(max(0.0, (radius - impactRadius) * (radius + impactRadius)));
        float entry = max(0.0, along - halfChord);
        if (kind == 0 && star.SpinAxis.w != 0.0)
        {
            vec3 roots = SpheroidInterval(-relative, direction, radius, star.SpinAxis);
            if (roots.z == 0.0 || roots.y < 0.0) discard;
            entry = roots.x < 0.0 ? roots.y : roots.x;
        }
        farthest = max(farthest, entry);
    }
    gl_FragDepth = WorldDepthEncode(farthest);
}
