#ifndef NPGS_WORLD_SYSTEM_PHOTOMETRY
#define NPGS_WORLD_SYSTEM_PHOTOMETRY

struct WorldSystemPhotometry
{
    vec4 CenterHighRadius;
    vec4 CenterLow;
    uvec4 Identity;
    vec4 Coefficients[25];
};

#ifndef NPGS_SYSTEM_PHOTOMETRY_BINDING
#define NPGS_SYSTEM_PHOTOMETRY_BINDING 33
#endif
layout(std430, set=0, binding=NPGS_SYSTEM_PHOTOMETRY_BINDING) readonly buffer SystemPhotometryBuffer
{
    WorldSystemPhotometry SystemPhotometries[];
};

vec3 DirectionalPhotometryCoefficient(uint index)
{
    return SystemPhotometries[index / 25u].Coefficients[index % 25u].rgb;
}
#include "DirectionalPhotometry.glsl"

// Shared by direct point sources and terminal sky. Distance and radius have
// the same scene units; coefficients hold directional intensity / radius^2.
vec3 WorldSystemPhotometryFlux(uint index, vec3 outgoing, float distance)
{
    float ratio = SystemPhotometries[index].CenterHighRadius.w / distance;
    return DirectionalPhotometryIntensity(25u * index, outgoing) * (ratio * ratio);
}
float WorldSystemMergeWeight(uint index, float distance, float pixelAngle)
{
    if ((SystemPhotometries[index].Identity.z & 2u) != 0u || !(distance > 0.0)) return 0.0;
    float radius = SystemPhotometries[index].CenterHighRadius.w;
    return 1.0 - smoothstep(0.05, 0.1, (radius / distance) / pixelAngle);
}

vec3 WorldSystemCenter(uint index)
{
    return SystemPhotometries[index].CenterHighRadius.xyz + SystemPhotometries[index].CenterLow.xyz;
}

#endif
