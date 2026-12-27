#ifndef NPGS_WORLD_BACKGROUND
#define NPGS_WORLD_BACKGROUND

#include "WorldScene_catalog.glsl"
#include "WorldScene_lens.glsl"
#include "BlackHole_sky.glsl"
#include "BlackHole_background_shift.glsl"
#include "Common/Radiometry.h"
#include "Common/ColorPipeline.glsl"

layout(set = 1, binding = 1) uniform samplerCube WorldSky;
layout(set = 1, binding = 2) uniform samplerCube WorldAntiSky;
layout(set = 1, binding = 3) uniform samplerCube WorldSky1;
layout(set = 1, binding = 4) uniform samplerCube WorldAntiSky1;
layout(set = 1, binding = 5) uniform samplerCube WorldSky2;
layout(set = 1, binding = 6) uniform samplerCube WorldAntiSky2;

vec3 WorldDemoSkyColor(vec3 sky, float shift)
{
    // 九月天空盒以 UNORM 颜色创作，三条代表波长和亮度权重也在这个空间定义。
    vec3 original = LinearToSrgb(sky);
    vec3 shifted = original.r * WavelengthToRgb(max(453.0, 645.0 / shift))
        + 1.5 * original.g * WavelengthToRgb(max(416.0, 510.0 / shift))
        + 0.6 * original.b * WavelengthToRgb(max(380.0, 440.0 / shift));
    const vec3 weights = vec3(0.3, 0.6, 0.1);
    shifted *= dot(original, weights) / max(dot(shifted, weights), 0.001);

    return shifted;
}

vec3 WorldSkyTransmission(WorldRay ray)
{
    vec3 transmission = ray.Transmittance;
    if (Scene.Debug == 6 && ray.EnergySign != 0)
    {
        vec3 view = WorldLensDirection(gl_FragCoord.xy, Scene.Resolution, Scene.FovRadians, Scene.CausalSign);
        vec3 sky = normalize(-ray.Momentum.xyz);
        float screenArea = length(cross(dFdx(view), dFdy(view)));
        float skyArea = length(cross(dFdx(sky), dFdy(sky)));
        if (gl_FragCoord.y > 0.5 * Scene.Resolution.y)
            transmission *= screenArea / max(skyArea, 1e-12);
    }
    return transmission;
}

vec3 WorldRayColor(WorldRay ray, vec3 transmission)
{
    vec3 color = ray.Radiance;
    vec3 outgoing = normalize(-ray.Momentum.xyz);
    vec3 dx = dFdx(outgoing), dy = dFdy(outgoing);
    if (ray.EnergySign != 0 && Scene.Debug == 4 && (ray.Status == 1 || ray.Status == 2))
    {
        float shift = WorldSkyShift(ray.ObserverEnergy, ray.Momentum.w, ray.EnergySign);
        float limit = Scene.BackgroundShiftMax;
        float heat = limit == 1.0 ? 0.5 : 0.5 + 0.5 * log(shift) / log(limit);
        return WorldSingleOverlayScale() * vec3(heat, 0.0, 1.0 - heat);
    }
    // 负侧和非光栅背景按宇宙编号选择天空盒。
    bool extendedSky = WorldExtendedSky(ray.SpaceSide, ray.UniverseOffset);
    if ((extendedSky || CatalogHeader.x == 0u || CatalogHeader.z == 1u)
        && (ray.Status == 1 || ray.Status == 2) && ray.ObserverEnergy > 0.0)
    {
        vec3 direction = outgoing;
        float shift = WorldSkyShift(ray.ObserverEnergy, ray.Momentum.w, ray.EnergySign);
        int universe = WorldSkyUniverse(ray.UniverseOffset);
        vec3 sky;
        if (ray.SpaceSide < 0)
            sky = universe == 0 ? textureGrad(WorldAntiSky, direction, dx, dy).rgb
                : universe == 1 ? textureGrad(WorldAntiSky1, direction, dx, dy).rgb
                                : textureGrad(WorldAntiSky2, direction, dx, dy).rgb;
        else
            sky = universe == 0 ? textureGrad(WorldSky, direction, dx, dy).rgb
                : universe == 1 ? textureGrad(WorldSky1, direction, dx, dy).rgb
                                : textureGrad(WorldSky2, direction, dx, dy).rgb;
        bool demo = CatalogHeader.z != 0u;
        vec3 mapped = ray.EnergySign != 0 ? WorldDemoSkyColor(sky, shift) : BackgroundShift(sky, shift);
        // 固定星空与旧天空盒的曝光滑条起点不同，延拓出口使用同一套天空盒亮度。
        float reference = CatalogHeader.z == 2u ? 40.0 : 46.0;
        // 游戏把起始宇宙的天空盒亮度设为零以免与星表重叠，其他出口没有星表。
        float brightness = demo ? exp2(26.58 - reference) * Scene.BackgroundBrightness
            : kSkyRadianceScale * (extendedSky ? 1.0 : Scene.BackgroundBrightness);
        color += transmission * brightness * WorldSkyEnergyColor(mapped, ray.EnergySign) * pow(shift, 4.0);
    }
    if (Scene.Debug == 7)
    {
        color = ray.Status < 0 ? vec3(0.0) : vec3(float(ray.Crossings) * 0.5);
        if (ray.Status == 2)
        {
            color = vec3(1.0, 0.5, 0.0);
        }
    }
    return color;
}

vec3 WorldRayColor(WorldRay ray)
{
#ifndef NPGS_CATALOG_RASTER_BACKGROUND
    if (ray.Status == 1 || ray.Status == 2)
        TraceCatalogSegment(ray.Event, ray.EventLow, 1e30, WorldCatalogSurfaceHit(-1, 1e30, false), ray);
#endif
    return WorldRayColor(ray, WorldSkyTransmission(ray));
}

#endif
