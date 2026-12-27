#ifndef NPGS_PLANET_SEGMENT
#define NPGS_PLANET_SEGMENT

#include "PlanetOptics.h"

#ifdef __cplusplus
namespace Npgs::PlanetOptics
{
using glm::vec2;
using glm::vec4;
#define PLANET_SEGMENT_INLINE inline
#else
#define PLANET_SEGMENT_INLINE
#endif

// 密度坐标中的大气顶面弦。实际弦长须除以 |S d|。
PLANET_SEGMENT_INLINE vec2 PlanetShellInterval(float radius, float top, float altitude, float mu)
{
    float rmu = (radius + altitude) * mu;
    float delta = (top - altitude) * (2.0f * radius + top + altitude);
    float discriminant = rmu * rmu + delta;
    if (discriminant < 0.0f) return vec2(0.0f, -1.0f);
    float root = sqrt(discriminant);
    float enter = 0.0f;
    if (altitude > top)
    {
        if (rmu >= 0.0f) return vec2(0.0f, -1.0f);
        enter = -delta / (-rmu + root);
    }
    float exit = rmu >= 0.0f ? delta / max(root + rmu, 1e-30f) : root - rmu;
    return vec2(enter, exit);
}

PLANET_SEGMENT_INLINE vec4 PlanetLimitSegment(vec2 interval, float maximum, float ground)
{
    if (!(maximum > 0.0f)) return vec4(0.0f, 0.0f, -1.0f, 0.0f);
    float enter = interval.x;
    float exit = min(interval.y, maximum);
    if (ground >= 0.0f && ground <= maximum) exit = min(exit, ground);
    else ground = -1.0f;
    if (exit < enter) return vec4(0.0f, 0.0f, -1.0f, 0.0f);
    return vec4(enter, exit, ground, exit > enter || ground >= 0.0f ? 1.0f : 0.0f);
}

PLANET_SEGMENT_INLINE vec4 PlanetClipSegment(float radius, float top, float altitude,
    float mu, float maximum, bool hardSurface)
{
    if (!(maximum > 0.0f)) return vec4(0.0f, 0.0f, -1.0f, 0.0f);
    vec2 interval = PlanetShellInterval(radius, top, altitude, mu);
    float ground = hardSurface ? PlanetGroundDistance(radius, altitude, mu) : -1.0f;
    return PlanetLimitSegment(interval, maximum, ground);
}

#ifdef __cplusplus
}
#endif
#undef PLANET_SEGMENT_INLINE
#endif
